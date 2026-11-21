defmodule ReviewRelay.Public.Telemetry do
  @moduledoc """
  Crash/issue telemetry (port of `src/lib/telemetry.ts`):

  * integrations per app: `sentry` and `crashlytics` are pulled every 15 minutes (`sync/1`), `generic` receives
    pushes at `POST /api/telemetry/ingest/<tenant>/<integrationId>` with a shared secret (`ingest/4`)
  * the ingest secret is 32 random bytes base64url, shown once; only its sha256 hex is stored and compared in
    constant time
  * after each sync/ingest, reviews of the last 14 days are correlated with signals of the same app (word overlap
    and same app version, score ≥ 0.25)
  """

  require Ash.Query
  alias ReviewRelay.Actor
  alias ReviewRelay.ExternalHTTP
  alias ReviewRelay.Public.{ReviewTelemetryCorrelation, TelemetryIntegration, TelemetrySignal}
  alias ReviewRelay.Reviews.{App, Review}
  alias ReviewRelay.Tenancy
  alias ReviewRelay.UserError

  @providers ~w(sentry crashlytics generic)
  @max_signals 500
  @stopwords MapSet.new(~w(nicht funktioniert app application problem please with that this eine einer aber))

  def providers, do: @providers

  # ------------------------------------------------------------------------------------------------- integrations

  @doc "Integrations visible to `actor` (admins), optionally of one app, ordered by name. Secrets are not returned."
  def list_integrations(%Actor{} = actor, app_id \\ nil) do
    TelemetryIntegration
    |> then(fn query -> if app_id, do: Ash.Query.filter(query, app_id == ^app_id), else: query end)
    |> Ash.Query.sort(name: :asc)
    |> Ash.read!(Tenancy.opts(actor))
  end

  @doc """
  Creates or updates an integration (admins only, enforced by the policy) and writes `operations.telemetry_saved`.
  Attributes: `:id` (update), `:app_id`, `:provider`, `:name`, `:base_url`, `:project_key`, `:app_key`, `:auth`
  (token, encrypted; blank keeps the stored one), `:clear_auth` (removes the stored token), `:rotate_ingest_secret`
  (generic integrations: issues a new ingest secret, the old one stops working), `:enabled` (default true).
  The provider of an existing integration is fixed; an `:id` that no longer exists is an error, not a new one.
  Returns `{:ok, %{id, ingest_secret}}` (`ingest_secret` only when a generic integration got a new secret).
  """
  def save_integration(%Actor{} = actor, attrs) do
    attrs = Map.new(attrs, fn {k, v} -> {to_string(k), v} end)
    opts = Tenancy.opts(actor)
    app_id = to_string(attrs["app_id"] || "")
    name = attrs["name"] |> to_string() |> String.trim()
    base_url = blank_to_nil(attrs["base_url"])
    id = blank_to_nil(attrs["id"])

    with {:ok, existing} <- existing_integration(id, opts),
         :ok <-
           check(
             is_nil(id) or existing != nil,
             "Die Telemetrie-Quelle wurde nicht gefunden.",
             "The telemetry source was not found."
           ),
         provider = if(existing, do: existing.provider, else: to_string(attrs["provider"] || "")),
         :ok <- check(provider in @providers, "Ungültiger Telemetrie-Anbieter.", "Invalid telemetry provider."),
         :ok <- check(app_exists?(actor.tenant_id, app_id), "App nicht gefunden.", "App not found."),
         :ok <- check(name != "", "Bitte einen Namen eingeben.", "Please enter a name."),
         :ok <- validate_base_url(base_url) do
      rotate = attrs["rotate_ingest_secret"] in [true, "true", "1", 1]

      {ingest_secret, ingest_hash} =
        cond do
          provider == "generic" and (rotate or is_nil(existing) or is_nil(existing.ingest_secret_hash)) -> new_secret()
          existing -> {nil, existing.ingest_secret_hash}
          true -> {nil, nil}
        end

      auth = blank_to_nil(attrs["auth"])

      values = %{
        app_id: app_id,
        provider: provider,
        name: name,
        base_url: base_url,
        project_key: blank_to_nil(attrs["project_key"]),
        app_key: blank_to_nil(attrs["app_key"]),
        ingest_secret_hash: ingest_hash,
        enabled: attrs["enabled"] not in [false, "false", "0", 0]
      }

      values =
        cond do
          auth -> Map.put(values, :auth_encrypted, ReviewRelay.Crypto.encrypt_secret(actor.tenant_id, auth))
          attrs["clear_auth"] in [true, "true", "1", 1] -> Map.put(values, :auth_encrypted, nil)
          true -> values
        end

      result =
        if existing do
          existing |> Ash.Changeset.for_update(:update, values) |> Ash.update(opts)
        else
          TelemetryIntegration |> Ash.Changeset.for_create(:create, values) |> Ash.create(opts)
        end

      with {:ok, integration} <- result do
        ReviewRelay.Audit.log(actor.tenant_id, "operations.telemetry_saved",
          entity_type: "telemetry_integration",
          entity_id: integration.id,
          actor: actor
        )

        {:ok, %{id: integration.id, ingest_secret: ingest_secret}}
      end
    end
  end

  @doc """
  Deletes an integration together with its collected signals and their review links (admins only, enforced by the
  policy) and writes `operations.telemetry_deleted`. Returns `{:ok, name}` or `{:error, %UserError{}}`.
  """
  def delete_integration(%Actor{} = actor, id) do
    opts = Tenancy.opts(actor)

    case existing_integration(id, opts) do
      {:ok, %TelemetryIntegration{} = integration} ->
        with :ok <- Ash.destroy(integration, opts) do
          ReviewRelay.Audit.log(actor.tenant_id, "operations.telemetry_deleted",
            entity_type: "telemetry_integration",
            entity_id: integration.id,
            actor: actor,
            detail: %{name: integration.name}
          )

          {:ok, integration.name}
        end

      _ ->
        {:error, UserError.new("Die Telemetrie-Quelle wurde nicht gefunden.", "The telemetry source was not found.")}
    end
  end

  defp new_secret do
    secret = ReviewRelay.Crypto.random_token(32)
    {secret, ReviewRelay.Crypto.sha256_hex(secret)}
  end

  defp existing_integration(id, opts) do
    case blank_to_nil(id) do
      nil -> {:ok, nil}
      id -> Ash.get(TelemetryIntegration, id, Keyword.put(opts, :not_found_error?, false))
    end
  end

  defp app_exists?(tenant_id, app_id) do
    app_id != "" and
      match?({:ok, %App{}}, Ash.get(App, app_id, Tenancy.system_opts(tenant_id, not_found_error?: false)))
  end

  defp validate_base_url(nil), do: :ok

  defp validate_base_url(url) do
    case ExternalHTTP.validate_external_http_url(url, "Telemetry Base URL") do
      {:ok, _} -> :ok
      {:error, error} -> {:error, error}
    end
  end

  defp check(true, _de, _en), do: :ok
  defp check(_, de, en), do: {:error, UserError.new(de, en)}

  # ------------------------------------------------------------------------------------------------------ ingest

  @doc """
  Generic ingest (system actor of the tenant). `signals` are maps with `"id" | "externalId"`, `"kind"`,
  `"title"` (required), `"fingerprint"`, `"appVersion" | "version"`, `"severity"`, `"eventCount" | "count"`,
  `"affectedUsers"`, `"firstSeenAt"`, `"lastSeenAt"`, `"url"` (http(s) only). Returns `{:ok, %{accepted: n}}` or
  `{:error, :invalid_secret}` (unknown, disabled or non-generic integration, or wrong secret).
  """
  def ingest(tenant_id, integration_id, secret, signals) when is_list(signals) do
    case authenticate_ingest(tenant_id, integration_id, secret) do
      {:ok, integration} -> ingest_authenticated(tenant_id, integration, signals)
      error -> error
    end
  end

  @doc """
  Checks the ingest secret of a generic integration before the request body is read (security review finding 6).
  `{:ok, integration}` or `{:error, :invalid_secret}`.
  """
  def authenticate_ingest(tenant_id, integration_id, secret) do
    integration =
      if is_binary(integration_id) and integration_id != "" and byte_size(integration_id) <= 200 do
        TelemetryIntegration
        |> Ash.Query.filter(id == ^integration_id and enabled == true and provider == "generic")
        |> Ash.read_one!(Tenancy.system_opts(tenant_id))
      end

    if integration && integration.ingest_secret_hash &&
         ReviewRelay.Crypto.secure_compare(
           integration.ingest_secret_hash,
           ReviewRelay.Crypto.sha256_hex(to_string(secret))
         ),
       do: {:ok, integration},
       else: {:error, :invalid_secret}
  end

  @doc """
  A generic, enabled integration of `app_id` that receives error reports of product analytics app keys
  (`ReviewRelay.ProductAnalytics.ErrorReports`). `{:ok, integration}` or `{:error, :not_found}`.
  """
  def integration_for_reports(tenant_id, integration_id, app_id) when is_binary(integration_id) do
    TelemetryIntegration
    |> Ash.Query.filter(id == ^integration_id and app_id == ^app_id and enabled == true and provider == "generic")
    |> Ash.read_one(Tenancy.system_opts(tenant_id))
    |> case do
      {:ok, %TelemetryIntegration{} = integration} -> {:ok, integration}
      _ -> {:error, :not_found}
    end
  end

  def integration_for_reports(_tenant_id, _integration_id, _app_id), do: {:error, :not_found}

  @doc """
  Records one occurrence of a signal (product analytics error reports): the signal with the same `external_id` gets
  `event_count + 1` and `last_seen_at = now`, a new one starts at 1. `signal` has `external_id`, `kind`, `title`,
  `fingerprint`, `app_version`, `severity`. Correlation with reviews runs with the next telemetry pass.
  """
  def record_occurrence(tenant_id, integration, signal) do
    opts = Tenancy.system_opts(tenant_id)
    external_id = signal[:external_id]
    now = DateTime.utc_now()

    existing =
      TelemetrySignal
      |> Ash.Query.filter(integration_id == ^integration.id and external_id == ^external_id)
      |> Ash.read_one!(opts)

    upsert_signal(
      tenant_id,
      integration,
      Map.merge(signal, %{
        event_count: ((existing && existing.event_count) || 0) + 1,
        first_seen_at: (existing && existing.first_seen_at) || now,
        last_seen_at: now
      })
    )
  end

  @doc "Stores the signals of an integration returned by `authenticate_ingest/3`."
  def ingest_authenticated(tenant_id, integration, signals) when is_list(signals) do
    accepted =
      signals
      |> Enum.take(@max_signals)
      |> Enum.reduce(0, fn signal, count ->
        title = text(signal["title"], 1000)

        if title == "" do
          count
        else
          upsert_signal(tenant_id, integration, %{
            external_id: text(signal["id"] || signal["externalId"], 500),
            kind: text(signal["kind"] || "issue", 80),
            title: title,
            fingerprint: text(signal["fingerprint"], 1000),
            app_version: text(signal["appVersion"] || signal["version"], 120),
            severity: text(signal["severity"], 80),
            event_count: count_value(truthy(signal["eventCount"]) || signal["count"]),
            affected_users: if(is_nil(signal["affectedUsers"]), do: nil, else: count_value(signal["affectedUsers"])),
            first_seen_at: text(signal["firstSeenAt"], 80),
            last_seen_at: text(signal["lastSeenAt"], 80),
            raw_url: text(signal["url"], 2048)
          })

          count + 1
        end
      end)

    correlate(tenant_id)
    {:ok, %{accepted: accepted}}
  end

  defp truthy(value) when value in [nil, false, 0, ""], do: nil
  defp truthy(value), do: value

  @doc false
  def upsert_signal(tenant_id, integration, signal) do
    opts = Tenancy.system_opts(tenant_id)
    now = DateTime.utc_now()
    external_id = blank_to_nil(text(signal[:external_id], 500))

    values = %{
      kind: blank_to_nil(text(signal[:kind] || "issue", 80)) || "issue",
      title: text(signal[:title], 1000),
      fingerprint: blank_to_nil(text(signal[:fingerprint], 1000)),
      app_version: blank_to_nil(text(signal[:app_version], 120)),
      severity: blank_to_nil(text(signal[:severity], 80)),
      event_count: count_value(signal[:event_count]),
      affected_users: if(is_nil(signal[:affected_users]), do: nil, else: count_value(signal[:affected_users])),
      first_seen_at: parse_time(signal[:first_seen_at]),
      last_seen_at: parse_time(signal[:last_seen_at]) || now,
      raw_url: http_url_or_nil(text(signal[:raw_url], 2048))
    }

    existing =
      external_id &&
        TelemetrySignal
        |> Ash.Query.filter(integration_id == ^integration.id and external_id == ^external_id)
        |> Ash.read_one!(opts)

    if existing do
      existing |> Ash.Changeset.for_update(:update, values) |> Ash.update!(opts)
    else
      TelemetrySignal
      |> Ash.Changeset.for_create(
        :create,
        Map.merge(values, %{integration_id: integration.id, app_id: integration.app_id, external_id: external_id})
      )
      |> Ash.create!(opts)
    end
  end

  # -------------------------------------------------------------------------------------------------------- sync

  @doc "Pulls all enabled Sentry/Crashlytics integrations, then correlates. Returns `%{checked, signals, failed, linked}`."
  def sync(tenant_id) do
    opts = Tenancy.system_opts(tenant_id)

    integrations =
      TelemetryIntegration
      |> Ash.Query.filter(enabled == true and provider != "generic")
      |> Ash.read!(opts)

    result =
      Enum.reduce(integrations, %{checked: 0, signals: 0, failed: 0}, fn integration, acc ->
        case fetch(tenant_id, integration) do
          {:ok, count} ->
            integration
            |> Ash.Changeset.for_update(:update, %{last_sync_at: DateTime.utc_now(), last_error: nil})
            |> Ash.update!(opts)

            %{acc | checked: acc.checked + 1, signals: acc.signals + count}

          {:error, message} ->
            integration
            |> Ash.Changeset.for_update(:update, %{last_error: String.slice(message, 0, 1000)})
            |> Ash.update!(opts)

            %{acc | failed: acc.failed + 1}
        end
      end)

    Map.put(result, :linked, correlate(tenant_id).linked)
  end

  defp fetch(tenant_id, %{provider: "sentry"} = integration) do
    token = decrypt(tenant_id, integration.auth_encrypted)

    with {:ok, {org, project}} <- sentry_project(token, integration.project_key),
         base = String.replace(integration.base_url || "https://sentry.io", ~r{/+$}, ""),
         url =
           "#{base}/api/0/projects/#{URI.encode(org, &URI.char_unreserved?/1)}/#{URI.encode(project, &URI.char_unreserved?/1)}/issues/?statsPeriod=24h&query=is%3Aunresolved",
         {:ok, data} <- get_json(url, token, "Sentry API", "Sentry") do
      items = if is_list(data), do: Enum.take(data, 200), else: []

      for item <- items, is_map(item) do
        metadata = if is_map(item["metadata"]), do: item["metadata"], else: %{}

        upsert_signal(tenant_id, integration, %{
          external_id: to_string(item["id"] || item["shortId"] || ""),
          kind: "crash",
          title: to_string(item["title"] || item["culprit"] || "Sentry issue"),
          fingerprint: to_string(metadata["type"] || metadata["value"] || item["culprit"] || ""),
          severity: to_string(item["level"] || "error"),
          event_count: item["count"],
          affected_users: positive_or_nil(item["userCount"]),
          first_seen_at: item["firstSeen"],
          last_seen_at: item["lastSeen"],
          raw_url: item["permalink"]
        })
      end

      {:ok, length(items)}
    end
  end

  defp fetch(tenant_id, %{provider: "crashlytics"} = integration) do
    token = decrypt(tenant_id, integration.auth_encrypted)

    if token in [nil, ""] or blank_to_nil(integration.project_key) == nil or blank_to_nil(integration.app_key) == nil do
      {:error, "Crashlytics OAuth token/project/app missing"}
    else
      base = String.replace(integration.base_url || "https://firebasecrashlytics.googleapis.com", ~r{/+$}, "")

      url =
        "#{base}/v1alpha/projects/#{URI.encode(integration.project_key, &URI.char_unreserved?/1)}/apps/#{URI.encode(integration.app_key, &URI.char_unreserved?/1)}/issues?pageSize=100"

      with {:ok, data} <- get_json(url, token, "Crashlytics API", "Crashlytics") do
        items = if is_map(data) and is_list(data["issues"]), do: Enum.take(data["issues"], 200), else: []

        for item <- items, is_map(item) do
          upsert_signal(tenant_id, integration, %{
            external_id: to_string(item["issueId"] || item["name"] || ""),
            kind: "crash",
            title: to_string(item["title"] || item["subtitle"] || item["displayName"] || "Crashlytics issue"),
            fingerprint: to_string(item["issueId"] || item["name"] || ""),
            app_version: to_string(item["lastSeenVersion"] || item["firstSeenVersion"] || ""),
            severity: to_string(item["severity"] || "error"),
            event_count: truthy(item["eventCount"]) || item["eventsCount"],
            affected_users: positive_or_nil(truthy(item["impactedUsersCount"]) || item["userCount"]),
            first_seen_at: item["firstSeenTime"],
            last_seen_at: item["lastSeenTime"],
            raw_url: item["uri"]
          })
        end

        {:ok, length(items)}
      end
    end
  end

  defp fetch(_tenant_id, _integration), do: {:error, "Unsupported telemetry provider"}

  defp sentry_project(token, project_key) do
    if token in [nil, ""] or blank_to_nil(project_key) == nil do
      {:error, "Sentry token/project missing"}
    else
      case String.split(project_key, "/") do
        [org, project | _] when org != "" and project != "" -> {:ok, {org, project}}
        _ -> {:error, "Sentry project must be org/project"}
      end
    end
  end

  defp get_json(url, token, label, short) do
    headers = [{"authorization", "Bearer " <> token}, {"accept", "application/json"}]

    case ExternalHTTP.request(:get, url, headers: headers, label: label, max_body: 5 * 1024 * 1024) do
      {:ok, %{status: status} = response} when status in 200..299 ->
        case ExternalHTTP.json(response, "#{short} response") do
          {:ok, data} -> {:ok, data}
          {:error, error} -> {:error, UserError.localized(error, "en")}
        end

      {:ok, %{status: status} = response} ->
        detail = ExternalHTTP.upstream_error_detail(response)
        {:error, String.trim("#{short} #{status}: #{detail}")}

      {:error, %UserError{} = error} ->
        {:error, UserError.localized(error, "en")}

      {:error, other} ->
        {:error, "#{label} failed: #{inspect(other)}"}
    end
  end

  defp decrypt(_tenant_id, nil), do: nil

  defp decrypt(tenant_id, value) do
    ReviewRelay.Crypto.decrypt_secret_or_nil(tenant_id, value)
  rescue
    _ -> nil
  end

  defp positive_or_nil(value) do
    case count_value(value) do
      n when n > 0 -> n
      _ -> nil
    end
  end

  # ------------------------------------------------------------------------------------------------- correlation

  @doc "Links reviews of the last 14 days to telemetry signals of the same app. Returns `%{linked: new_links}`."
  def correlate(tenant_id) do
    opts = Tenancy.system_opts(tenant_id)
    since = DateTime.add(DateTime.utc_now(), -14 * 86_400, :second)

    reviews =
      Review
      |> Ash.Query.filter(fragment("COALESCE(?, ?)", apple_created_at, created_at) >= ^since)
      |> Ash.Query.select([:id, :app_id, :app_version, :title, :body])
      |> Ash.read!(opts)

    {linked, _cache} =
      Enum.reduce(reviews, {0, %{}}, fn review, {linked, cache} ->
        {signals, cache} = signals_for_app(cache, review.app_id, since, opts)

        if signals == [] do
          {linked, cache}
        else
          review_words =
            words("#{String.slice(review.title || "", 0, 1000)} #{String.slice(review.body || "", 0, 10_000)}")

          added =
            Enum.count(signals, fn signal -> link(review, review_words, signal, opts) == :created end)

          {linked + added, cache}
        end
      end)

    %{linked: linked}
  end

  defp signals_for_app(cache, app_id, since, opts) do
    case Map.fetch(cache, app_id) do
      {:ok, signals} ->
        {signals, cache}

      :error ->
        signals =
          TelemetrySignal
          |> Ash.Query.filter(app_id == ^app_id and last_seen_at >= ^since)
          |> Ash.Query.sort(last_seen_at: :desc)
          |> Ash.Query.limit(200)
          |> Ash.read!(opts)
          |> Enum.map(&%{id: &1.id, app_version: &1.app_version, words: words("#{&1.title} #{&1.fingerprint}")})

        {signals, Map.put(cache, app_id, signals)}
    end
  end

  defp link(review, review_words, signal, opts) do
    text_score = word_similarity(review_words, signal.words) * 0.7
    reasons = if text_score >= 0.14, do: ["text similarity"], else: []

    {score, reasons} =
      if review.app_version && signal.app_version && review.app_version == signal.app_version,
        do: {text_score + 0.45, reasons ++ ["same app version"]},
        else: {text_score, reasons}

    score = min(1.0, score)
    reason = if reasons == [], do: "temporal/text signal", else: Enum.join(reasons, ", ")

    if score < 0.25 do
      :skip
    else
      existing =
        ReviewTelemetryCorrelation
        |> Ash.Query.filter(review_id == ^review.id and telemetry_signal_id == ^signal.id)
        |> Ash.read_one!(opts)

      if existing do
        existing |> Ash.Changeset.for_update(:update, %{score: score, reason: reason}) |> Ash.update!(opts)
        :updated
      else
        ReviewTelemetryCorrelation
        |> Ash.Changeset.for_create(:create, %{
          review_id: review.id,
          telemetry_signal_id: signal.id,
          score: score,
          reason: reason
        })
        |> Ash.create!(opts)

        :created
      end
    end
  end

  @doc false
  def words(value) do
    value
    |> String.downcase()
    |> String.replace(~r/[^\p{L}\p{N}]+/u, " ")
    |> String.split(~r/\s+/u, trim: true)
    |> Enum.filter(&(String.length(&1) >= 4 and not MapSet.member?(@stopwords, &1)))
    |> MapSet.new()
  end

  defp word_similarity(x, y) do
    if MapSet.size(x) == 0 or MapSet.size(y) == 0 do
      0.0
    else
      MapSet.size(MapSet.intersection(x, y)) / max(MapSet.size(x), MapSet.size(y))
    end
  end

  @doc "Correlated telemetry of a review (top 20 by score) visible to `actor`."
  def for_review(%Actor{} = actor, review_id) do
    opts = Tenancy.opts(actor)

    correlations =
      ReviewTelemetryCorrelation
      |> Ash.Query.filter(review_id == ^review_id)
      |> Ash.Query.load(:telemetry_signal)
      |> Ash.read!(opts)

    correlations
    |> Enum.filter(& &1.telemetry_signal)
    |> Enum.sort_by(&{-&1.score, -DateTime.to_unix(&1.telemetry_signal.last_seen_at, :microsecond)})
    |> Enum.take(20)
    |> Enum.map(fn %{telemetry_signal: s} = c ->
      %{
        score: c.score,
        reason: c.reason,
        title: s.title,
        kind: s.kind,
        app_version: s.app_version,
        severity: s.severity,
        event_count: s.event_count,
        affected_users: s.affected_users,
        raw_url: s.raw_url,
        last_seen_at: s.last_seen_at
      }
    end)
  end

  # ------------------------------------------------------------------------------------------------------ helpers

  @doc false
  def text(nil, _max), do: ""
  # NUL and other control characters (PostgreSQL cannot store NUL) and invalid UTF-8 are dropped.
  def text(value, max) when is_binary(value) do
    value
    |> String.replace_invalid("")
    |> String.replace(~r/[\x{0000}-\x{0008}\x{000B}\x{000C}\x{000E}-\x{001F}\x{007F}]/u, "")
    |> String.trim()
    |> String.slice(0, max)
  end

  def text(value, max) when is_number(value) or is_boolean(value) or is_atom(value), do: text(to_string(value), max)
  def text(value, max), do: text(Jason.encode!(value), max)

  @doc false
  def count_value(value) when is_integer(value), do: value |> max(0) |> min(1_000_000_000)
  def count_value(value) when is_float(value), do: count_value(trunc(value))

  def count_value(value) when is_binary(value) do
    case Float.parse(String.trim(value)) do
      {n, ""} -> count_value(n)
      _ -> 0
    end
  end

  def count_value(_), do: 0

  defp http_url_or_nil(value) do
    if Regex.match?(~r{^https?://}i, value), do: value, else: nil
  end

  defp parse_time(nil), do: nil
  defp parse_time(%DateTime{} = value), do: value

  defp parse_time(value) do
    value = text(value, 80)

    case DateTime.from_iso8601(value) do
      {:ok, dt, _} ->
        dt

      _ ->
        case NaiveDateTime.from_iso8601(value) do
          {:ok, naive} -> DateTime.from_naive!(naive, "Etc/UTC")
          _ -> nil
        end
    end
  end

  defp blank_to_nil(nil), do: nil

  defp blank_to_nil(value) do
    case value |> to_string() |> String.trim() do
      "" -> nil
      text -> text
    end
  end
end
