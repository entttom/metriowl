defmodule ReviewRelayWeb.TelemetryIngestController do
  @moduledoc """
  `POST /api/telemetry/ingest/:tenant/:integration_id` – generic telemetry push (port of the Node.js route).

  Secret via `Authorization: Bearer <secret>` or `X-ReviewRelay-Secret`. Payload: an array of signals,
  `{signals: [...]}` or one signal object; at most 2 MB and 500 signals. Answers `{accepted: n}`; errors are plain
  text: 413 "Payload too large" / "Too many signals", 415 "Unsupported media type" (an empty Content-Type is
  accepted), 404 "Not found", 401 "Unauthorized", 400 "Bad request".
  """
  use ReviewRelayWeb, :controller

  import ReviewRelayWeb.Public.APIHelpers

  alias ReviewRelay.Public.Telemetry

  @max_body 2 * 1024 * 1024
  @max_signals 500

  def create(conn, %{"tenant" => slug, "integration_id" => integration_id}) do
    type = content_type(conn)

    with {:length, true} <- {:length, content_length(conn) <= @max_body},
         {:type, true} <- {:type, type == "" or String.contains?(type, "application/json")},
         {:tenant, %{id: tenant_id}} <- {:tenant, enabled_tenant(slug)},
         {:secret, secret} when secret != "" and byte_size(secret) <= 512 <- {:secret, secret(conn)},
         {:auth, {:ok, integration}} <- {:auth, Telemetry.authenticate_ingest(tenant_id, integration_id, secret)},
         {:json, {:ok, body, conn}} <- {:json, json_body(conn, @max_body)},
         raw_signals = raw_signals(body),
         {:count, true} <- {:count, length(raw_signals) <= @max_signals} do
      signals = raw_signals |> Enum.map(&sanitize/1) |> Enum.filter(&(&1["title"] != ""))
      {:ok, result} = Telemetry.ingest_authenticated(tenant_id, integration, signals)
      json_resp(conn, 200, result)
    else
      {:length, _} -> text_resp(conn, 413, "Payload too large")
      {:type, _} -> text_resp(conn, 415, "Unsupported media type")
      {:tenant, _} -> text_resp(conn, 404, "Not found")
      {:secret, _} -> text_resp(conn, 401, "Unauthorized")
      {:auth, _} -> text_resp(conn, 401, "Unauthorized")
      {:json, {:error, :too_large, conn}} -> text_resp(conn, 413, "Payload too large")
      {:json, {:error, _, conn}} -> text_resp(conn, 400, "Bad request")
      {:count, _} -> text_resp(conn, 413, "Too many signals")
    end
  end

  defp enabled_tenant(slug) do
    case ReviewRelay.Tenants.get_by_slug(slug) do
      {:ok, %{enabled: true} = tenant} -> tenant
      _ -> nil
    end
  end

  defp secret(conn) do
    auth = conn |> get_req_header("authorization") |> List.first("")

    if String.starts_with?(String.downcase(auth), "bearer ") do
      auth |> binary_part(7, byte_size(auth) - 7) |> String.trim()
    else
      conn |> get_req_header("x-reviewrelay-secret") |> List.first("")
    end
  end

  defp raw_signals(body) when is_list(body), do: body
  defp raw_signals(%{"signals" => signals}) when is_list(signals), do: signals
  defp raw_signals(body), do: [body]

  defp sanitize(value) do
    signal = if is_map(value), do: value, else: %{}
    text = &Telemetry.text/2

    %{
      "id" => blank(text.(first(signal["id"], signal["externalId"]), 240)),
      "kind" => blank(text.(first(signal["kind"], "issue"), 80)) || "issue",
      "title" => text.(signal["title"], 1000),
      "fingerprint" => blank(text.(signal["fingerprint"], 1000)),
      "appVersion" => blank(text.(first(signal["appVersion"], signal["version"]), 120)),
      "severity" => blank(text.(signal["severity"], 80)),
      "eventCount" =>
        Telemetry.count_value(if(is_nil(signal["eventCount"]), do: signal["count"], else: signal["eventCount"])),
      "affectedUsers" =>
        if(is_nil(signal["affectedUsers"]), do: nil, else: Telemetry.count_value(signal["affectedUsers"])),
      "firstSeenAt" => blank(text.(signal["firstSeenAt"], 80)),
      "lastSeenAt" => blank(text.(signal["lastSeenAt"], 80)),
      "url" => blank(text.(signal["url"], 2048))
    }
  end

  # JavaScript `a || b`.
  defp first(value, fallback) when value in [nil, false, 0, ""], do: fallback
  defp first(value, _fallback), do: value

  defp blank(""), do: nil
  defp blank(value), do: value
end
