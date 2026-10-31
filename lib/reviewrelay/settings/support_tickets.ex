defmodule ReviewRelay.Settings.SupportTickets do
  @moduledoc """
  Support-ticket integrations (port of `src/lib/support-tickets.ts`).

  Endpoint, status URL template and bearer token are stored encrypted (`v2t.`) and never echoed back
  (SecretField semantics): on update a blank value keeps the stored one, `clear_*` removes it. An integration that
  is linked to tickets cannot be deleted (that would remove the ticket links on the reviews), only disabled.
  """

  require Ash.Query
  alias ReviewRelay.{Audit, Crypto, ExternalHTTP, Tenancy, UserError}
  alias ReviewRelay.Reviews.{App, Review, ReviewExternalTicket}
  alias ReviewRelay.Settings.SupportIntegration

  @doc "Integrations with `has_token`, `has_status_url` and `ticket_count`, sorted by name."
  def list(tenant_id) do
    opts = Tenancy.system_opts(tenant_id)
    counts = ticket_counts(tenant_id)

    SupportIntegration
    |> Ash.Query.sort(name: :asc)
    |> Ash.read!(opts)
    |> Enum.map(fn i ->
      %{
        id: i.id,
        app_id: i.app_id,
        name: i.name,
        enabled: i.enabled,
        created_at: i.created_at,
        updated_at: i.updated_at,
        has_token: not is_nil(i.token_encrypted),
        has_status_url: not is_nil(i.status_url_template_encrypted),
        ticket_count: Map.get(counts, i.id, 0)
      }
    end)
  end

  defp ticket_counts(tenant_id) do
    ReviewExternalTicket
    |> Ash.Query.select([:integration_id])
    |> Ash.read!(Tenancy.system_opts(tenant_id))
    |> Enum.frequencies_by(& &1.integration_id)
  end

  @doc "Number of tickets linked to an integration."
  def ticket_count(tenant_id, id) do
    ReviewExternalTicket
    |> Ash.Query.filter(integration_id == ^id)
    |> Ash.count!(Tenancy.system_opts(tenant_id))
  end

  @doc """
  Creates or updates an integration. `input`: `id`, `app_id`, `name`, `endpoint`, `token`, `clear_token`,
  `status_url_template`, `clear_status_url_template`, `enabled`. Returns `{:ok, id}` or `{:error, %UserError{}}`.
  """
  def save(tenant_id, actor, input) do
    name = input |> str(:name) |> String.trim() |> String.slice(0, 100)
    endpoint = input |> str(:endpoint) |> String.trim()
    status_url = input |> str(:status_url_template) |> String.trim()
    token = input |> str(:token) |> String.trim()
    app_id = str(input, :app_id)
    id = blank(input[:id])
    opts = Tenancy.opts(actor)
    existing = if id, do: get(tenant_id, id)

    with :ok <- if(id && is_nil(existing), do: not_found(), else: :ok),
         :ok <- required(name, app_id, existing, endpoint),
         :ok <- app_exists(tenant_id, app_id),
         :ok <- validate_url(endpoint, "Support-Endpoint"),
         :ok <- validate_url(String.replace(status_url, "{id}", "example"), "Support-Status-URL", status_url) do
      enc = &Crypto.encrypt_secret(tenant_id, &1)
      enabled = input[:enabled] != false

      result =
        if existing do
          attrs = %{
            app_id: app_id,
            name: name,
            endpoint_encrypted: if(endpoint != "", do: enc.(endpoint), else: existing.endpoint_encrypted),
            token_encrypted:
              cond do
                token != "" -> enc.(token)
                input[:clear_token] == true -> nil
                true -> existing.token_encrypted
              end,
            status_url_template_encrypted:
              cond do
                status_url != "" -> enc.(status_url)
                input[:clear_status_url_template] == true -> nil
                true -> existing.status_url_template_encrypted
              end,
            enabled: enabled
          }

          existing |> Ash.Changeset.for_update(:update, attrs) |> Ash.update(opts)
        else
          SupportIntegration
          |> Ash.Changeset.for_create(:create, %{
            app_id: app_id,
            name: name,
            endpoint_encrypted: enc.(endpoint),
            token_encrypted: if(token != "", do: enc.(token)),
            status_url_template_encrypted: if(status_url != "", do: enc.(status_url)),
            enabled: enabled
          })
          |> Ash.create(opts)
        end

      with {:ok, row} <- result do
        Audit.log(tenant_id, if(existing, do: "support_integration.updated", else: "support_integration.created"),
          entity_type: "support_integration",
          entity_id: row.id,
          actor: actor,
          detail: %{
            appId: app_id,
            name: name,
            enabled: enabled,
            endpointChanged: endpoint != "",
            tokenChanged:
              token != "" or (existing != nil and input[:clear_token] == true and existing.token_encrypted != nil),
            statusUrlChanged:
              status_url != "" or
                (existing != nil and input[:clear_status_url_template] == true and
                   existing.status_url_template_encrypted != nil)
          }
        )

        {:ok, row.id}
      end
    end
  end

  @doc "Deletes an integration without tickets. Returns `{:ok, name}` or `{:error, %UserError{}}`."
  def delete(tenant_id, actor, id) do
    with %SupportIntegration{} = row <- get(tenant_id, id) || not_found() do
      case ticket_count(tenant_id, id) do
        0 ->
          with :ok <- Ash.destroy(row, Tenancy.opts(actor)) do
            Audit.log(tenant_id, "support_integration.deleted",
              entity_type: "support_integration",
              entity_id: id,
              actor: actor,
              detail: %{name: row.name}
            )

            {:ok, row.name}
          end

        tickets ->
          {:error,
           %UserError{
             de:
               "„#{row.name}“ ist mit #{tickets} Ticket(s) verknüpft und kann nicht gelöscht werden. Deaktiviere die Integration stattdessen – die Ticket-Verknüpfungen an den Reviews bleiben so erhalten.",
             en:
               "“#{row.name}” is linked to #{tickets} ticket(s) and cannot be deleted. Disable the integration instead – this keeps the ticket links on the reviews."
           }}
      end
    end
  end

  defp get(tenant_id, id) do
    case Ash.get(SupportIntegration, id, Tenancy.system_opts(tenant_id, not_found_error?: false)) do
      {:ok, row} -> row
      _ -> nil
    end
  end

  @doc """
  Creates a ticket for a review (contract `ReviewRelay.Settings.Integrations.create_support_ticket/4`).
  Returns `{:ok, %{id, external_id, url, state}}` or `{:error, %UserError{}}`.
  """
  def create_ticket(tenant_id, actor, review_or_id, integration_id) do
    opts = Tenancy.system_opts(tenant_id)

    with %SupportIntegration{enabled: true} = row <- get(tenant_id, to_string(integration_id)) || :not_found,
         %Review{} = review <- load_review(tenant_id, review_or_id),
         true <- review.app_id == row.app_id,
         :ok <- can_access(actor, review.app_id),
         {:ok, %{status: status} = response} <- post_ticket(tenant_id, row, review) do
      if status in 200..299 do
        store_ticket(tenant_id, actor, row, review, response, opts)
      else
        body = ExternalHTTP.sanitize_upstream_text(response.body, 300)

        {:error,
         %UserError{
           de: "Das Support-System hat die Ticket-Erstellung abgelehnt (HTTP #{status})." <> detail_suffix(body),
           en: "The support system rejected the ticket creation (HTTP #{status})." <> detail_suffix(body)
         }}
      end
    else
      :not_found ->
        not_found_or_disabled()

      %SupportIntegration{} ->
        not_found_or_disabled()

      {:error, %UserError{}} = error ->
        error

      _ ->
        {:error,
         UserError.new(
           "Review gehört nicht zur konfigurierten App.",
           "The review does not belong to the configured app."
         )}
    end
  end

  defp detail_suffix(""), do: ""
  defp detail_suffix(body), do: " " <> body

  defp store_ticket(tenant_id, actor, row, review, response, opts) do
    with {:ok, result} <- ExternalHTTP.json(response, "Support API response") do
      result = if is_map(result), do: result, else: %{}
      external_id = (result["id"] || result["ticketId"] || result["key"] || "") |> to_string() |> String.trim()

      if external_id == "" do
        {:error,
         UserError.new(
           "Die Antwort des Support-Systems enthält keine Ticket-ID (id/ticketId/key).",
           "The support system response contains no ticket ID (id/ticketId/key)."
         )}
      else
        url = http_url(result["url"] || result["html_url"])
        state = result["state"] || result["status"]
        now = DateTime.utc_now()

        ticket =
          ReviewExternalTicket
          |> Ash.Changeset.for_create(:create, %{
            review_id: review.id,
            integration_id: row.id,
            external_id: external_id,
            external_url: url,
            state: state && to_string(state),
            last_synced_at: now
          })
          |> Ash.create!(opts)

        Audit.log(tenant_id, "review.support_ticket_created",
          entity_type: "review",
          entity_id: review.id,
          actor: actor,
          detail: %{integrationId: row.id, externalId: external_id}
        )

        {:ok, %{id: ticket.id, external_id: external_id, url: url, state: ticket.state}}
      end
    end
  end

  defp post_ticket(tenant_id, row, review) do
    app = Ash.get!(App, review.app_id, Tenancy.system_opts(tenant_id))

    payload = %{
      source: "ReviewRelay",
      review: %{
        id: review.id,
        source: review.source || "app_store",
        externalId: review.external_review_id || review.apple_review_id,
        rating: review.rating,
        title: review.title,
        body: review.body,
        reviewer: review.reviewer_nickname,
        territory: review.territory,
        appVersion: review.app_version
      },
      app: %{id: review.app_id, name: app.name},
      links: %{review: "/reviews/#{review.id}"}
    }

    with {:ok, endpoint} <- Crypto.decrypt_secret(tenant_id, row.endpoint_encrypted) |> secret_result() do
      ExternalHTTP.request(:post, endpoint,
        headers: auth_headers(tenant_id, row),
        json: payload,
        label: "Support-Endpoint"
      )
    end
  end

  defp secret_result({:ok, value}), do: {:ok, value}

  defp secret_result(_),
    do: {:error, UserError.new("Gespeicherte Zugangsdaten sind nicht lesbar.", "Stored credentials cannot be read.")}

  defp auth_headers(tenant_id, row) do
    case Crypto.decrypt_secret_or_nil(tenant_id, row.token_encrypted) do
      nil -> []
      token -> [{"authorization", "Bearer " <> token}]
    end
  end

  @doc "Status sync of tickets not synced for 15 min (max `limit`, 1..100). Failures still bump `last_synced_at`."
  def sync(tenant_id, limit \\ 20) do
    opts = Tenancy.system_opts(tenant_id)
    cutoff = DateTime.add(DateTime.utc_now(), -15 * 60, :second)

    integrations =
      SupportIntegration
      |> Ash.Query.filter(enabled == true and not is_nil(status_url_template_encrypted))
      |> Ash.read!(opts)
      |> Map.new(&{&1.id, &1})

    ids = Map.keys(integrations)

    tickets =
      ReviewExternalTicket
      |> Ash.Query.filter(integration_id in ^ids and (is_nil(last_synced_at) or last_synced_at <= ^cutoff))
      |> Ash.Query.sort(updated_at: :asc)
      |> Ash.Query.limit(limit |> max(1) |> min(100))
      |> Ash.read!(opts)

    Enum.reduce(tickets, %{checked: 0, changed: 0, failed: 0}, fn ticket, acc ->
      case sync_one(tenant_id, Map.fetch!(integrations, ticket.integration_id), ticket) do
        {:ok, state, url} ->
          now = DateTime.utc_now()

          ticket
          |> Ash.Changeset.for_update(:update, %{
            state: state,
            external_url: url || ticket.external_url,
            last_synced_at: now
          })
          |> Ash.update!(opts)

          %{acc | checked: acc.checked + 1, changed: acc.changed + if(state != ticket.state, do: 1, else: 0)}

        {:error, _} ->
          ticket |> Ash.Changeset.for_update(:update, %{last_synced_at: DateTime.utc_now()}) |> Ash.update!(opts)
          %{acc | failed: acc.failed + 1}
      end
    end)
  end

  defp sync_one(tenant_id, integration, ticket) do
    with {:ok, template} <- Crypto.decrypt_secret(tenant_id, integration.status_url_template_encrypted),
         url = String.replace(template, "{id}", URI.encode_www_form(ticket.external_id)),
         {:ok, %{status: status} = response} when status in 200..299 <-
           ExternalHTTP.request(:get, url, headers: auth_headers(tenant_id, integration), label: "Support-Status-URL"),
         {:ok, result} when is_map(result) <- ExternalHTTP.json(response, "Support status response") do
      state = result["state"] || result["status"] || ticket.state
      state = if state in [nil, ""], do: nil, else: to_string(state)
      {:ok, state, http_url(result["url"] || result["html_url"])}
    else
      other -> {:error, other}
    end
  end

  @doc "Tickets of a review with the integration name."
  def for_review(tenant_id, review_id) do
    opts = Tenancy.system_opts(tenant_id)
    names = SupportIntegration |> Ash.read!(opts) |> Map.new(&{&1.id, &1.name})

    ReviewExternalTicket
    |> Ash.Query.filter(review_id == ^review_id)
    |> Ash.Query.sort(created_at: :desc)
    |> Ash.read!(opts)
    |> Enum.map(&Map.put(Map.from_struct(&1), :integration_name, Map.get(names, &1.integration_id)))
  end

  # Ticket URLs come from the external API and are rendered as links: keep only http(s) URLs.
  defp http_url(value) when is_binary(value) do
    url = String.trim(value)
    if Regex.match?(~r/^https?:\/\//i, url), do: String.slice(url, 0, 2048)
  end

  defp http_url(_), do: nil

  defp load_review(tenant_id, %Review{id: id}), do: load_review(tenant_id, id)

  defp load_review(tenant_id, id) when is_binary(id) do
    case Ash.get(Review, id, Tenancy.system_opts(tenant_id, not_found_error?: false)) do
      {:ok, %Review{} = review} -> review
      _ -> nil
    end
  end

  defp load_review(_, _), do: nil

  defp can_access(%ReviewRelay.Actor{kind: :system}, _), do: :ok
  defp can_access(nil, _), do: :ok

  defp can_access(actor, app_id) do
    if ReviewRelay.Actor.can_access_app?(actor, app_id),
      do: :ok,
      else: {:error, UserError.new("Kein Zugriff auf diese App.", "No access to this app.")}
  end

  defp required(name, app_id, existing, endpoint) do
    if name == "" or app_id in [nil, ""] or (is_nil(existing) and endpoint == ""),
      do: {:error, UserError.new("App, Name und Endpunkt sind erforderlich.", "App, name and endpoint are required.")},
      else: :ok
  end

  defp app_exists(tenant_id, app_id) do
    case Ash.get(App, app_id, Tenancy.system_opts(tenant_id, not_found_error?: false)) do
      {:ok, %App{}} ->
        :ok

      _ ->
        {:error, UserError.new("Die ausgewählte App existiert nicht mehr.", "The selected app no longer exists.")}
    end
  end

  defp validate_url(value, label, original \\ nil)
  defp validate_url("", _label, _), do: :ok
  defp validate_url(_value, _label, ""), do: :ok

  defp validate_url(value, label, _) do
    case ExternalHTTP.validate_external_http_url(value, label) do
      {:ok, _} -> :ok
      error -> error
    end
  end

  defp not_found,
    do:
      {:error, UserError.new("Die Support-Integration wurde nicht gefunden.", "The support integration was not found.")}

  defp not_found_or_disabled,
    do:
      {:error,
       UserError.new(
         "Support-Integration nicht gefunden oder deaktiviert.",
         "Support integration not found or disabled."
       )}

  defp str(input, key), do: to_string(input[key] || "")
  defp blank(value) when value in [nil, ""], do: nil
  defp blank(value), do: to_string(value)
end
