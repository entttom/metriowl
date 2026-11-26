defmodule MetriOwl.ProductAnalytics.ErrorReports do
  @moduledoc """
  `POST /api/v0/error` (Aptabase SDKs: Swift `trackError`, .NET MAUI and others; the Kotlin SDK has no error
  reporting). One report per request, as the Aptabase server accepts it:

      {"errorMessage": "…", "errorType": "NSURLErrorDomain", "stackTrace": "…", "timestamp": "…",
       "platform": "iOS", "osName": "iOS", "osVersion": "26.1", "appVersion": "2.4.0", "sdkVersion": "…",
       "sessionId": "…", "severity": "fatal|error", "kind": "crash|unhandled|taskException|handled", "isDebug": false}

  Error reports are **not** usage events and never land in `pa_events`. Each report is stored in `pa_errors`
  (`MetriOwl.ProductAnalytics.Error`): message (≤ 5000) and stack trace (≤ 10 000) cleaned by
  `MetriOwl.ProductAnalytics.PII`, grouped by a fingerprint of the type and the first five stack frames (addresses
  and offsets removed). Unknown `severity`/`kind` values become `""`; a missing, future or more than 7 days old
  timestamp becomes the receive time. Reports of debug builds follow `store_debug_events`.

  When an admin linked the app key to a *generic* telemetry source of the same app
  (`pa_app_keys.telemetry_integration_id`), the report additionally becomes an occurrence of a telemetry signal
  (`MetriOwl.Public.Telemetry.record_occurrence/3`), so the review ↔ telemetry correlation picks it up.

  The daily error quota of the workspace (`max_errors_per_day`) answers 403, not 429: SDKs retry 429 and would send
  the same queued report again and again.
  """

  alias MetriOwl.Insights.SQL
  alias MetriOwl.{MachineRateLimit, Repo}
  alias MetriOwl.ProductAnalytics.{Config, Geo, PII, Rejections}
  alias MetriOwl.Public.Telemetry

  @severities ~w(fatal error)
  @kinds ~w(crash unhandled taskException handled)

  @doc """
  Ingests one report for a resolved key (`Keys.resolve/1`). Option `:client` as for events (GeoIP), `:now`.
  `{:ok, %{accepted: 1}}`, `{:error, :quota_exceeded}` or `{:error, reason}` (invalid report).
  """
  def ingest(resolved, body, opts \\ [])

  def ingest(%{tenant_id: tenant_id, key: key} = resolved, body, opts) when is_map(body) do
    now = Keyword.get_lazy(opts, :now, &DateTime.utc_now/0)
    settings = Config.get(tenant_id)

    case normalize(body, now) do
      {:ok, report} ->
        cond do
          report.is_debug and not settings.store_debug_events ->
            Rejections.record(resolved, "debug_not_stored")
            {:ok, %{accepted: 1}}

          not within_quota?(tenant_id, settings.max_errors_per_day) ->
            Rejections.record(resolved, "error_quota_exceeded")
            {:error, :quota_exceeded}

          true ->
            geo = if settings.geo_enabled, do: Geo.lookup(Keyword.get(opts, :client, %{})), else: %{country: ""}
            store(tenant_id, key, Map.put(report, :country_code, geo.country), now)
            forward(tenant_id, key, report)
            {:ok, %{accepted: 1}}
        end

      {:error, reason} ->
        Rejections.record(resolved, "error_reports_invalid")
        {:error, reason}
    end
  end

  def ingest(_resolved, _body, _opts), do: {:error, "The body must be one error report object."}

  @doc false
  def normalize(body, now \\ DateTime.utc_now()) do
    message = text(body["errorMessage"], 5000)
    type = text(body["errorType"], 100)

    if message == "" and type == "" do
      {:error, "errorMessage and errorType are required."}
    else
      stack = body["stackTrace"] |> text(10_000) |> PII.clean()
      at = timestamp(body["timestamp"], now)
      os_name = text(body["osName"], 30)
      type = if type == "", do: "Error", else: type

      {:ok,
       %{
         error_type: type,
         message: if(message == "", do: type, else: PII.clean(message)),
         stack_trace: stack,
         fingerprint: fingerprint(type, stack),
         severity: canonical(body["severity"], @severities),
         kind: canonical(body["kind"], @kinds),
         platform: platform(text(body["platform"], 30), os_name),
         os_name: os_name,
         os_version: text(body["osVersion"], 100),
         app_version: text(body["appVersion"], 50),
         app_build: text(body["appBuildNumber"], 20),
         sdk_version: text(body["sdkVersion"], 40),
         session_id: body["sessionId"] |> session() |> text(64),
         is_debug: body["isDebug"] == true,
         occurred_at: at
       }}
    end
  end

  @doc "Fingerprint of a report: the type and the first five stack frames without addresses and offsets."
  def fingerprint(type, stack) do
    frames =
      stack
      |> String.split("\n", trim: true)
      |> Enum.take(5)
      |> Enum.map_join("\n", &String.replace(&1, ~r/0x[0-9a-fA-F]+|\s+\+\s+\d+$/, ""))

    "aptabase:" <> (MetriOwl.Crypto.sha256_hex(type <> "\n" <> frames) |> binary_part(0, 32))
  end

  defp store(tenant_id, key, r, now) do
    received = now |> DateTime.to_naive() |> NaiveDateTime.truncate(:microsecond)
    at = r.occurred_at |> DateTime.to_naive() |> NaiveDateTime.truncate(:microsecond)

    SQL.run(tenant_id, fn ->
      Repo.query!(
        """
        INSERT INTO pa_errors (app_id, key_id, occurred_at, received_at, day, error_type, message, stack_trace,
                               fingerprint, severity, kind, platform, os_name, os_version, app_version, app_build,
                               sdk_version, session_id, country_code, is_debug)
        VALUES ($1, $2, $3, $4, $5::date, $6, $7, $8, $9, $10, $11, $12, $13, $14, $15, $16, $17, $18, $19, $20)
        """,
        [
          key.app_id,
          key.id,
          at,
          received,
          NaiveDateTime.to_date(at),
          r.error_type,
          r.message,
          r.stack_trace,
          r.fingerprint,
          r.severity,
          r.kind,
          r.platform,
          r.os_name,
          r.os_version,
          r.app_version,
          r.app_build,
          r.sdk_version,
          r.session_id,
          r.country_code,
          r.is_debug
        ]
      )
    end)
  end

  defp forward(tenant_id, %{telemetry_integration_id: integration_id} = key, r) when is_binary(integration_id) do
    case Telemetry.integration_for_reports(tenant_id, integration_id, key.app_id) do
      {:ok, integration} ->
        Telemetry.record_occurrence(tenant_id, integration, %{
          external_id: r.fingerprint,
          fingerprint: r.fingerprint,
          kind: if(r.kind == "crash" or r.severity == "fatal", do: "crash", else: "error"),
          title: String.slice(r.message, 0, 1000),
          app_version: r.app_version,
          severity: if(r.severity == "fatal", do: "fatal", else: "error")
        })

      _ ->
        :ok
    end
  end

  defp forward(_tenant_id, _key, _report), do: :ok

  # Per node, fixed UTC day windows, like the event quota.
  defp within_quota?(tenant_id, limit) do
    match?({:allow, _}, MachineRateLimit.hit("pa_error_quota:" <> tenant_id, 86_400_000, limit, 1))
  end

  defp timestamp(value, now) when is_binary(value) do
    case DateTime.from_iso8601(value) do
      # Future timestamps and ones older than 7 days (wrong device clocks) become the receive time.
      {:ok, at, _offset} ->
        if DateTime.compare(at, now) == :gt or DateTime.diff(now, at) > 7 * 86_400, do: now, else: at

      _ ->
        now
    end
  end

  defp timestamp(_value, now), do: now

  defp canonical(value, known) when is_binary(value) do
    Enum.find(known, "", &(String.downcase(&1) == String.downcase(String.trim(value))))
  end

  defp canonical(_value, _known), do: ""

  defp platform(platform, os_name) do
    case String.downcase(if(os_name != "", do: os_name, else: platform)) do
      "" -> ""
      "ipados" -> "ipados"
      "ios" -> "ios"
      "macos" -> "macos"
      "android" -> "android"
      "windows" -> "windows"
      "web" -> "web"
      other -> if String.contains?(other, "linux"), do: "linux", else: "other"
    end
  end

  defp session(value) when is_integer(value), do: Integer.to_string(value)
  defp session(value) when is_binary(value), do: String.downcase(value)
  defp session(_), do: ""

  defp text(value, max) when is_binary(value),
    do: value |> String.replace(<<0>>, "") |> String.trim() |> String.slice(0, max)

  defp text(_value, _max), do: ""
end
