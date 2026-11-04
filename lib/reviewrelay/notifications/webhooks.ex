defmodule ReviewRelay.Notifications.Webhooks do
  @moduledoc """
  Outgoing webhooks (port of src/lib/webhooks.ts).

  * Endpoints are managed with the Ash actions `WebhookEndpoint` `:save`/`:edit`/`:remove` (admin; URL guard,
    encrypted URL and secret, audit `webhook.created|updated|deleted`); `save_endpoint/2` wraps them for forms.
  * `emit/4` queues an event for every enabled endpoint that accepts it (app filter, event list or `*`).
  * The bridge (`process_bridge/1`) turns recent domain changes into events once per (endpoint, event, entity).
  * Delivery (`process_deliveries/2`): POST `{"event","occurredAt","data"}` with `X-ReviewRelay-Event`,
    `X-ReviewRelay-Signature: sha256=<hex HMAC-SHA256(secret, body)>` and `X-ReviewRelay-Delivery`. Non-2xx fails; after 5
    attempts the delivery is `dead`, otherwise it is retried after `min(6 h, 2^attempts min)`.
  * `sales.insight.created` is emitted by `ReviewRelay.Sales.Alerts` when a sales insight was announced; the payload has
    ids, kind, severity, confidence, dates and a `financial` flag, never figures.
  * Replay protection (security review finding 13, new compared to the Node.js version): every delivery also carries
    `X-ReviewRelay-Timestamp: <unix seconds>` and `X-ReviewRelay-Timestamp-Signature: sha256=<hex HMAC-SHA256(secret,
    "<timestamp>.<body>")>`. Receivers should verify the timestamped signature and reject timestamps older than a few
    minutes (and remember `X-ReviewRelay-Delivery` ids); `X-ReviewRelay-Signature` stays for existing receivers.
  """

  import Ecto.Query, only: [from: 2]
  require Ash.Query

  alias ReviewRelay.{Actor, Tenancy}
  alias ReviewRelay.Notifications.{Data, InvalidInput, WebhookDelivery, WebhookEndpoint}

  @events ~w(review.created review.rating_changed incident.created known_issue.fixed feature_request.threshold_reached quality_gate.blocked sales.insight.created)
  @max_attempts 5

  def events, do: @events

  # ------------------------------------------------------------------------------------------- endpoints

  @doc """
  Creates or updates an endpoint for an admin (`params`: id, app_id, name, url, events, enabled, secret).
  Returns `{:ok, %{id, secret}}` – `secret` is the generated or newly given secret (show it once), else nil.
  """
  def save_endpoint(%Actor{tenant_id: tenant_id} = actor, params) do
    params = Map.new(params, fn {k, v} -> {to_string(k), v} end)
    id = blank_nil(params["id"])

    input = %{
      app_id: blank_nil(params["app_id"]),
      name: to_string(params["name"] || ""),
      enabled: params["enabled"] != false,
      url: to_string(params["url"] || ""),
      events: List.wrap(params["events"]),
      secret: params["secret"]
    }

    existing = id && Data.get(WebhookEndpoint, tenant_id, id)

    changeset =
      if existing,
        do: Ash.Changeset.for_update(existing, :edit, input, Tenancy.opts(actor)),
        else: Ash.Changeset.for_create(WebhookEndpoint, :save, input, Tenancy.opts(actor))

    case if(existing, do: Ash.update(changeset), else: Ash.create(changeset)) do
      {:ok, endpoint} ->
        given = input.secret |> to_string() |> String.trim()
        secret = if given != "", do: given, else: endpoint.__metadata__[:generated_secret]
        {:ok, %{id: endpoint.id, secret: secret}}

      {:error, error} ->
        {:error, InvalidInput.to_user_error(error)}
    end
  end

  @doc "Deletes an endpoint (admin; audit `webhook.deleted`)."
  def delete_endpoint(%Actor{tenant_id: tenant_id} = actor, id) do
    case Data.get(WebhookEndpoint, tenant_id, id) do
      nil -> :ok
      endpoint -> Ash.destroy(endpoint, Tenancy.opts(actor, action: :remove))
    end
  end

  @doc "Endpoints without secrets for the admin list."
  def list_endpoints(%Actor{} = actor) do
    WebhookEndpoint |> Ash.Query.sort(name: :asc) |> Ash.read!(Tenancy.opts(actor))
  end

  defp accepts?(endpoint, event, app_id) do
    events =
      case Jason.decode(endpoint.events_json || "[]") do
        {:ok, list} when is_list(list) -> list
        _ -> []
      end

    (is_nil(endpoint.app_id) or endpoint.app_id == app_id) and ("*" in events or event in events)
  end

  defp enabled_endpoints(tenant_id) do
    WebhookEndpoint |> Ash.Query.filter(enabled == true) |> Ash.read!(Data.opts(tenant_id))
  end

  defp queue(tenant_id, endpoint_id, event, payload, entity_type, entity_id) do
    now = Data.now()

    Data.create!(tenant_id, WebhookDelivery, %{
      endpoint_id: endpoint_id,
      event: event,
      entity_type: entity_type,
      entity_id: entity_id,
      payload_json: Jason.encode!(%{event: event, occurredAt: DateTime.to_iso8601(now), data: payload}),
      status: "pending",
      attempts: 0,
      next_attempt_at: now
    })
  end

  @doc "Queues an event for every accepting endpoint. Options: `:app_id`, `:entity_type`, `:entity_id`. Returns the count."
  def emit(tenant_id, event, payload, opts \\ []) do
    tenant_id
    |> enabled_endpoints()
    |> Enum.filter(&accepts?(&1, event, opts[:app_id]))
    |> Enum.map(&queue(tenant_id, &1.id, event, payload, opts[:entity_type], opts[:entity_id]))
    |> length()
  end

  # ------------------------------------------------------------------------------------------- bridge

  @doc "Queues bridge events of the last 30 days once per endpoint/event/entity. Returns `%{queued: n}`."
  def process_bridge(tenant_id) do
    case enabled_endpoints(tenant_id) do
      [] ->
        %{queued: 0}

      endpoints ->
        prefix = Tenancy.prefix(tenant_id)
        since = NaiveDateTime.add(NaiveDateTime.utc_now(), -30 * 86_400, :second)

        queued =
          bridge_rows(prefix, since)
          |> Enum.reduce(0, fn {event, entity_type, entity_id, app_id, payload}, acc ->
            acc +
              Enum.count(endpoints, fn endpoint ->
                accepts?(endpoint, event, app_id) and
                  not delivered?(tenant_id, endpoint.id, event, entity_id) and
                  is_struct(queue(tenant_id, endpoint.id, event, payload, entity_type, entity_id))
              end)
          end)

        %{queued: queued}
    end
  end

  defp delivered?(tenant_id, endpoint_id, event, entity_id) do
    WebhookDelivery
    |> Ash.Query.filter(endpoint_id == ^endpoint_id and event == ^event and entity_id == ^entity_id)
    |> Ash.Query.limit(1)
    |> Ash.read!(Data.opts(tenant_id))
    |> Kernel.!=([])
  end

  defp bridge_rows(prefix, since) do
    repo = ReviewRelay.Repo

    reviews =
      repo.all(
        from(r in "reviews",
          where: r.created_at >= ^since and r.status != "imported",
          select: %{id: r.id, app_id: r.app_id, source: r.source, rating: r.rating, title: r.title, body: r.body}
        ),
        prefix: prefix
      )
      |> Enum.map(fn r ->
        {"review.created", "review", r.id, r.app_id,
         %{id: r.id, appId: r.app_id, source: r.source, rating: r.rating, title: r.title, body: r.body}}
      end)

    revisions =
      repo.all(
        from(rr in "review_revisions",
          join: r in "reviews",
          on: r.id == rr.review_id,
          where: rr.detected_at >= ^since and rr.previous_rating != rr.new_rating,
          select: %{
            id: rr.id,
            review_id: rr.review_id,
            app_id: r.app_id,
            previous_rating: rr.previous_rating,
            new_rating: rr.new_rating,
            changed_fields: rr.changed_fields,
            detected_at: rr.detected_at
          }
        ),
        prefix: prefix
      )
      |> Enum.map(fn r ->
        {"review.rating_changed", "review_revision", r.id, r.app_id,
         %{
           reviewId: r.review_id,
           previousRating: r.previous_rating,
           newRating: r.new_rating,
           changedFields: decode_list(r.changed_fields),
           detectedAt: iso(r.detected_at)
         }}
      end)

    incidents =
      repo.all(
        from(i in "incidents",
          where: i.created_at >= ^since,
          select: %{id: i.id, app_id: i.app_id, title: i.title, severity: i.severity, review_count: i.review_count}
        ),
        prefix: prefix
      )
      |> Enum.map(fn i ->
        {"incident.created", "incident", i.id, i.app_id,
         %{id: i.id, appId: i.app_id, title: i.title, severity: i.severity, reviewCount: i.review_count}}
      end)

    fixed =
      repo.all(
        from(k in "known_issues",
          where: k.status == "fixed" and not is_nil(k.resolved_at) and k.resolved_at >= ^since,
          select: %{
            id: k.id,
            app_id: k.app_id,
            title: k.title,
            fixed_version: k.fixed_version,
            resolved_at: k.resolved_at
          }
        ),
        prefix: prefix
      )
      |> Enum.map(fn k ->
        {"known_issue.fixed", "known_issue", "#{k.id}:#{iso(k.resolved_at)}", k.app_id,
         %{id: k.id, appId: k.app_id, title: k.title, fixedVersion: k.fixed_version, resolvedAt: iso(k.resolved_at)}}
      end)

    gates =
      repo.all(
        from(q in "quality_gate_results",
          join: r in "reviews",
          on: r.id == q.review_id,
          where: q.status == "block" and q.checked_at >= ^since,
          select: %{
            id: q.id,
            review_id: q.review_id,
            app_id: r.app_id,
            issues_json: q.issues_json,
            checked_at: q.checked_at
          }
        ),
        prefix: prefix
      )
      |> Enum.map(fn q ->
        {"quality_gate.blocked", "quality_gate", q.id, q.app_id,
         %{resultId: q.id, reviewId: q.review_id, issues: decode_list(q.issues_json), checkedAt: iso(q.checked_at)}}
      end)

    features =
      repo.all(
        from(f in "feature_requests",
          where: f.demand_score >= 70 and f.last_scored_at >= ^since,
          select: %{
            id: f.id,
            app_id: f.app_id,
            title: f.title,
            demand_score: f.demand_score,
            review_count: f.review_count,
            growth_score: f.growth_score
          }
        ),
        prefix: prefix
      )
      |> Enum.map(fn f ->
        {"feature_request.threshold_reached", "feature_request", "#{f.id}:70", f.app_id,
         %{
           id: f.id,
           appId: f.app_id,
           title: f.title,
           demandScore: f.demand_score,
           reviewCount: f.review_count,
           growthScore: f.growth_score,
           threshold: 70
         }}
      end)

    reviews ++ revisions ++ incidents ++ fixed ++ gates ++ features
  end

  defp decode_list(nil), do: []

  defp decode_list(json) do
    case Jason.decode(json) do
      {:ok, value} -> value
      _ -> []
    end
  end

  defp iso(%NaiveDateTime{} = n), do: n |> DateTime.from_naive!("Etc/UTC") |> DateTime.to_iso8601()
  defp iso(%DateTime{} = d), do: DateTime.to_iso8601(d)
  defp iso(other), do: other

  # ------------------------------------------------------------------------------------------- delivery

  @doc "Delivers due webhook deliveries (oldest first). Returns `%{sent, failed, dead}`."
  def process_deliveries(tenant_id, limit \\ 20) do
    limit = limit |> max(1) |> min(100)
    now = DateTime.utc_now()
    endpoints = tenant_id |> enabled_endpoints() |> Map.new(&{&1.id, &1})
    endpoint_ids = Map.keys(endpoints)

    WebhookDelivery
    |> Ash.Query.filter(
      endpoint_id in ^endpoint_ids and status in ["pending", "error"] and
        (is_nil(next_attempt_at) or next_attempt_at <= ^now)
    )
    |> Ash.Query.sort(created_at: :asc)
    |> Ash.Query.limit(limit)
    |> Ash.read!(Data.opts(tenant_id))
    |> Enum.reduce(%{sent: 0, failed: 0, dead: 0}, fn delivery, acc ->
      deliver(tenant_id, delivery, Map.fetch!(endpoints, delivery.endpoint_id), acc)
    end)
  end

  @doc "HMAC signature header value for a body."
  def signature(secret, body),
    do: "sha256=" <> (:crypto.mac(:hmac, :sha256, secret, body) |> Base.encode16(case: :lower))

  @doc """
  Replay-resistant signature (security review finding 13): HMAC-SHA256 over `"<timestamp>.<body>"`, sent as
  `X-ReviewRelay-Timestamp-Signature` next to `X-ReviewRelay-Timestamp` (unix seconds).
  """
  def timestamp_signature(secret, timestamp, body), do: signature(secret, "#{timestamp}.#{body}")

  defp deliver(tenant_id, delivery, endpoint, acc) do
    case post(tenant_id, delivery, endpoint) do
      :ok ->
        now = Data.now()
        Data.update!(tenant_id, delivery, %{status: "sent", attempts: delivery.attempts + 1, error: nil, sent_at: now})
        Data.update!(tenant_id, endpoint, %{failure_count: 0, last_error: nil, last_delivery_at: now})
        %{acc | sent: acc.sent + 1}

      {:error, message} ->
        attempts = delivery.attempts + 1
        dead = attempts >= @max_attempts
        delay_ms = min(6 * 3_600_000, Integer.pow(2, attempts) * 60_000)
        message = String.slice(message, 0, 1000)

        Data.update!(tenant_id, delivery, %{
          status: if(dead, do: "dead", else: "error"),
          attempts: attempts,
          next_attempt_at: if(dead, do: nil, else: DateTime.add(DateTime.utc_now(), delay_ms, :millisecond)),
          error: message
        })

        endpoint = Data.reload(tenant_id, endpoint)
        Data.update!(tenant_id, endpoint, %{failure_count: endpoint.failure_count + 1, last_error: message})
        if dead, do: %{acc | dead: acc.dead + 1}, else: %{acc | failed: acc.failed + 1}
    end
  end

  defp post(tenant_id, delivery, endpoint) do
    with {:ok, secret} <- ReviewRelay.Crypto.decrypt_secret(tenant_id, endpoint.secret_encrypted),
         {:ok, url} <- ReviewRelay.Crypto.decrypt_secret(tenant_id, endpoint.url_encrypted) do
      body = delivery.payload_json
      signature = signature(secret, body)
      timestamp = Integer.to_string(System.system_time(:second))

      headers = [
        {"content-type", "application/json"},
        {"user-agent", "ReviewRelay-Webhooks/1"},
        {"x-reviewrelay-event", delivery.event},
        {"x-reviewrelay-signature", signature},
        {"x-reviewrelay-timestamp", timestamp},
        {"x-reviewrelay-timestamp-signature", timestamp_signature(secret, timestamp, body)},
        {"x-reviewrelay-delivery", delivery.id}
      ]

      case ReviewRelay.ExternalHTTP.request(:post, url,
             headers: headers,
             body: body,
             label: "Webhook-URL",
             max_body: 1_048_576
           ) do
        {:ok, %{status: status}} when status in 200..299 ->
          :ok

        {:ok, %{status: status, body: response}} ->
          {:error, "HTTP #{status}: " <> ReviewRelay.ExternalHTTP.sanitize_upstream_text(response, 500)}

        {:error, error} ->
          {:error, ReviewRelay.UserError.localized(error, "de")}
      end
    else
      _ -> {:error, "Webhook-Secret oder URL kann nicht entschlüsselt werden."}
    end
  end

  defp blank_nil(value) when value in [nil, ""], do: nil
  defp blank_nil(value), do: to_string(value)
end
