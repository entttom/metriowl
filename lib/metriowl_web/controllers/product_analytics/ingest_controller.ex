defmodule MetriOwlWeb.ProductAnalytics.IngestController do
  @moduledoc """
  Aptabase-compatible ingestion (pipeline `:machine_api`, no session, no CSRF; CORS for every origin by
  `MetriOwlWeb.Plugs.IngestCORS`, so the Aptabase web SDK works from browsers):

  * `POST /api/v0/event` – one event object (official Kotlin SDK)
  * `POST /api/v0/events` – a JSON array of at most 25 events (official Swift SDK); a single object is accepted too
  * `GET /api/v0/feature-flags`, `/api/v0/feature-flags/:key` – remote configuration values (`flags/2`)
  * `POST /api/v0/error` – one error report (Swift SDK `trackError` and others), stored in `pa_errors`, see
    `MetriOwl.ProductAnalytics.ErrorReports` (202 when accepted)

  Header `App-Key: A-SH-…` (the public analytics key of one app). Responses (JSON, `Cache-Control: no-store`):

  | Status | Body `error` | When |
  |---|---|---|
  | 200 | – | `{"accepted": n, "rejected": m, "errors": [...]}`; invalid events of a batch are skipped and listed |
  | 400 | `invalid_json`, `invalid_event`, `too_many_events` | body is not JSON, the single event (or every event of a batch) is invalid, more than 25 events |
  | 401 | `missing_app_key`, `invalid_app_key` | no key, unknown, revoked or expired key, key of a disabled tenant |
  | 202 | – | error report accepted (`/api/v0/error`) |
  | 403 | `app_key_disabled`, `error_quota_exceeded` | key paused by an admin; daily error report limit reached |
  | 413 | `payload_too_large` | body over 128 KB |
  | 415 | `unsupported_media_type` | Content-Type other than JSON |
  | 429 | `rate_limited`, `quota_exceeded` | per-IP/per-key rate limit (`MetriOwlWeb.Plugs.MachineRateLimit`), daily tenant quota |

  The Swift SDK retries only on status ≥ 500 and network errors, the Kotlin SDK never retries, so a 4xx (also 429)
  drops the events on the device. The body is only read after the key is known. IP address and User-Agent are never
  stored: the User-Agent completes events of the web SDK (OS, browser), the IP address feeds the daily user hash and
  the GeoIP lookup when the workspace enabled them (in memory only). Rejections are counted per key
  (`MetriOwl.ProductAnalytics.Rejections`).
  """
  use MetriOwlWeb, :controller

  import MetriOwlWeb.Public.APIHelpers

  alias MetriOwl.ProductAnalytics.{ErrorReports, Flags, Ingest, Keys, Payload, Rejections}

  @max_body 128_000

  @doc """
  `GET /api/v0/feature-flags` and `/api/v0/feature-flags/:key` (Aptabase-compatible): the enabled flags of the key's
  app for the build's environment (`?environment=debug`, or a JSON body with `systemProps.isDebug`), see
  `MetriOwl.ProductAnalytics.Flags`. 200 with `[{key, value, environment}]` (at most 50) resp. one object; an
  unknown key is 404 `not_found`; key errors as for events.
  """
  def flags(conn, params) do
    case precheck(conn) do
      {:ok, conn, resolved} ->
        environment = flag_environment(conn, params)

        case {params["key"], Flags.deliver(resolved, environment, params["key"])} do
          {nil, flags} -> json_resp(conn, 200, flags)
          {_key, [flag]} -> json_resp(conn, 200, flag)
          {_key, []} -> fail(conn, 404, "not_found", "No enabled flag with this key.")
        end

      {:halt, conn} ->
        conn
    end
  end

  defp flag_environment(conn, params) do
    debug? =
      params["environment"] == "debug" or
        case content_length(conn) > 0 && json_body(conn, 16_000) do
          {:ok, %{"systemProps" => %{"isDebug" => true}}, _conn} -> true
          _ -> false
        end

    if debug?, do: "debug", else: "release"
  end

  def event(conn, _params), do: handle(conn, :single)
  def events(conn, _params), do: handle(conn, :batch)

  def error(conn, _params) do
    with {:ok, conn, resolved} <- precheck(conn),
         {:ok, body, conn} <- body(conn) do
      case ErrorReports.ingest(resolved, body, client: client(conn)) do
        {:ok, result} ->
          json_resp(conn, 202, result)

        {:error, :quota_exceeded} ->
          fail(conn, 403, "error_quota_exceeded", "The daily error report limit of this workspace is reached.")

        {:error, reason} ->
          fail(conn, 400, "invalid_error_report", reason)
      end
    else
      {:halt, conn} -> conn
    end
  end

  defp handle(conn, mode) do
    with {:ok, conn, resolved} <- precheck(conn),
         {:ok, body, conn} <- body(conn),
         {:ok, events} <- events_of(conn, body, mode) do
      case Ingest.ingest_resolved(resolved, events, client: client(conn)) do
        {:ok, result} ->
          json_resp(conn, 200, result)

        {:error, :no_valid_events, %{errors: [first | _]} = result} ->
          json_resp(conn, 400, %{
            error: "invalid_event",
            detail: first.detail,
            rejected: result.rejected,
            errors: result.errors
          })

        {:error, :no_valid_events, _result} ->
          fail(conn, 400, "invalid_event", "No valid event.")

        {:error, :too_many_events} ->
          too_many(conn)

        {:error, :quota_exceeded} ->
          conn
          |> put_resp_header("retry-after", "3600")
          |> fail(429, "quota_exceeded", "The daily event limit of this workspace is reached.")
      end
    else
      {:halt, conn} -> conn
    end
  end

  @doc false
  # What the request reveals about the sender, used in memory only (see the moduledoc).
  def client(conn) do
    peer = conn.remote_ip && to_string(:inet.ntoa(conn.remote_ip))

    %{
      ip: MetriOwl.Auth.ClientIP.from_conn(conn),
      user_agent: conn |> get_req_header("user-agent") |> List.first() |> then(&(&1 && String.slice(&1, 0, 512))),
      headers: conn.req_headers,
      trusted_proxy: MetriOwl.Auth.ClientIP.trusted_proxy?(peer)
    }
  end

  # Content type, size and key before the body is read.
  defp precheck(conn) do
    type = content_type(conn)

    cond do
      content_length(conn) > @max_body ->
        Rejections.record_raw(app_key(conn), "payload_too_large")
        {:halt, fail(conn, 413, "payload_too_large", "The request body exceeds 128 KB.")}

      not (type == "" or String.contains?(type, "application/json")) ->
        {:halt, fail(conn, 415, "unsupported_media_type", "Content-Type must be application/json.")}

      true ->
        case Keys.resolve(app_key(conn)) do
          {:ok, resolved} ->
            {:ok, conn, resolved}

          {:error, :key_disabled} ->
            Rejections.record_raw(app_key(conn), "key_disabled")
            {:halt, key_error(conn, :key_disabled)}

          {:error, reason} ->
            {:halt, key_error(conn, reason)}
        end
    end
  end

  defp body(conn) do
    case json_body(conn, @max_body) do
      {:ok, body, conn} ->
        {:ok, body, conn}

      {:error, :too_large, conn} ->
        {:halt, fail(conn, 413, "payload_too_large", "The request body exceeds 128 KB.")}

      {:error, _, conn} ->
        Rejections.record_raw(app_key(conn), "invalid_json")
        {:halt, fail(conn, 400, "invalid_json", "The request body is not valid JSON.")}
    end
  end

  defp events_of(_conn, body, :single) when is_map(body), do: {:ok, [body]}
  defp events_of(conn, _body, :single), do: {:halt, fail(conn, 400, "invalid_event", Payload.reason(:invalid_event))}

  defp events_of(conn, body, :batch) when is_list(body) do
    if length(body) > Ingest.max_batch(), do: {:halt, too_many(conn)}, else: {:ok, body}
  end

  defp events_of(_conn, body, :batch) when is_map(body), do: {:ok, [body]}

  defp events_of(conn, _body, :batch),
    do: {:halt, fail(conn, 400, "invalid_event", "The body must be a JSON array of events.")}

  defp too_many(conn),
    do: fail(conn, 400, "too_many_events", "At most #{Ingest.max_batch()} events per request.")

  defp key_error(conn, :missing_key), do: fail(conn, 401, "missing_app_key", "The App-Key header is missing.")
  defp key_error(conn, :key_disabled), do: fail(conn, 403, "app_key_disabled", "This app key is disabled.")
  defp key_error(conn, _invalid), do: fail(conn, 401, "invalid_app_key", "The app key is not valid.")

  defp app_key(conn), do: conn |> get_req_header("app-key") |> List.first("")

  defp fail(conn, status, error, detail), do: conn |> json_resp(status, %{error: error, detail: detail}) |> halt()
end
