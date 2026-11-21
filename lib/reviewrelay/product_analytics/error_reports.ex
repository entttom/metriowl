defmodule ReviewRelay.ProductAnalytics.ErrorReports do
  @moduledoc """
  `POST /api/v0/error` (Swift SDK `Aptabase.shared.trackError(_:fatal:)`; the Kotlin SDK has no error reporting).

  Error reports are **not** usage events and never land in `pa_events`. They reuse the existing crash/telemetry
  infrastructure: an admin links the app key to a *generic* telemetry integration of the same app
  (`pa_app_keys.telemetry_integration_id`), and each report becomes an occurrence of a telemetry signal
  (`ReviewRelay.Public.Telemetry.record_occurrence/3`) – grouped by error type and the top stack frames, so the
  existing review ↔ telemetry correlation and incident views pick them up. Without a linked integration the endpoint
  answers 403 (the Swift SDK then drops the report without retrying).

  Stored: error type (≤ 100), message (≤ 1000, e-mail addresses redacted), app version, `fatal`/`error` severity and
  `crash`/`handled` kind. Not stored: the stack trace (only a digest of its first frames for grouping), session id,
  OS details.
  """

  alias ReviewRelay.Public.Telemetry

  @email ~r/[^\s@]+@[^\s@]+\.[^\s@]{2,}/u

  @doc "Ingests one report for a resolved key (`Keys.resolve/1`). `{:ok, %{accepted: 1}}`, `{:error, :disabled}` or `{:error, reason}`."
  def ingest(%{tenant_id: tenant_id, key: %{telemetry_integration_id: integration_id} = key}, body)
      when is_binary(integration_id) and is_map(body) do
    with {:ok, report} <- normalize(body),
         {:ok, integration} <- Telemetry.integration_for_reports(tenant_id, integration_id, key.app_id) do
      Telemetry.record_occurrence(tenant_id, integration, report)
      {:ok, %{accepted: 1}}
    else
      {:error, :not_found} -> {:error, :disabled}
      {:error, reason} -> {:error, reason}
    end
  end

  def ingest(%{key: %{telemetry_integration_id: nil}}, _body), do: {:error, :disabled}
  def ingest(_resolved, _body), do: {:error, "The body must be one error report object."}

  @doc false
  def normalize(body) do
    message = text(body["errorMessage"], 1000)
    type = text(body["errorType"], 100)

    if message == "" and type == "" do
      {:error, "errorMessage or errorType is required."}
    else
      frames =
        body["stackTrace"]
        |> text(10_000)
        |> String.split("\n", trim: true)
        |> Enum.take(5)
        |> Enum.map_join("\n", &String.replace(&1, ~r/0x[0-9a-fA-F]+|\s+\+\s+\d+$/, ""))

      fingerprint =
        "aptabase:" <>
          (ReviewRelay.Crypto.sha256_hex(type <> "\n" <> frames) |> binary_part(0, 32))

      {:ok,
       %{
         external_id: fingerprint,
         fingerprint: fingerprint,
         kind: if(body["kind"] == "crash" or body["severity"] == "fatal", do: "crash", else: "error"),
         title: if(message == "", do: type, else: redact(message)),
         app_version: text(body["appVersion"], 50),
         severity: if(body["severity"] == "fatal", do: "fatal", else: "error")
       }}
    end
  end

  defp redact(text), do: Regex.replace(@email, text, "[redacted]")

  defp text(value, max) when is_binary(value), do: value |> String.trim() |> String.slice(0, max)
  defp text(_value, _max), do: ""
end
