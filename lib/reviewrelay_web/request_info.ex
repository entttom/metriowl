defmodule ReviewRelayWeb.RequestInfo do
  @moduledoc """
  Scheme, host and origin the client addressed (`src/lib/request-origin.ts`). X-Forwarded-Proto/-Host are read the
  same way everywhere (first value of a comma-separated list), and only when the TCP peer is a trusted proxy
  (`ReviewRelay.Auth.ClientIP.trusted_proxy?/1`, security review finding 9): a client that reaches the app directly
  cannot choose the origin used for WebAuthn, OIDC redirect URIs or the Origin check.
  """
  import Plug.Conn

  defp first_value(nil), do: ""
  defp first_value(value), do: value |> String.split(",") |> hd() |> String.trim() |> String.downcase()

  defp forwarded(conn, name) do
    peer = conn.remote_ip && conn.remote_ip |> :inet.ntoa() |> to_string()
    if ReviewRelay.Auth.ClientIP.trusted_proxy?(peer), do: get_req_header(conn, name) |> List.first(), else: nil
  end

  def https?(conn) do
    case first_value(forwarded(conn, "x-forwarded-proto")) do
      "" -> conn.scheme == :https
      proto -> proto == "https"
    end
  end

  def host(conn) do
    forwarded = first_value(forwarded(conn, "x-forwarded-host"))
    host = first_value(get_req_header(conn, "host") |> List.first())

    cond do
      forwarded != "" -> forwarded
      host != "" -> host
      true -> conn.host
    end
  end

  def origin(conn) do
    case host(conn) do
      "" -> ""
      host -> "#{if https?(conn), do: "https", else: "http"}://#{host}"
    end
  end

  @doc """
  CSRF defence: rejects when Sec-Fetch-Site is present and not same-origin/none, or when an Origin header names a
  different scheme or host. Requests carrying neither header pass.
  """
  def same_origin?(conn) do
    sec_fetch_site =
      conn |> get_req_header("sec-fetch-site") |> List.first() |> then(&(&1 && String.downcase(String.trim(&1))))

    if sec_fetch_site in [nil, "same-origin", "none"] do
      case get_req_header(conn, "origin") do
        [] -> true
        [origin | _] -> normalize_origin(origin) == normalize_origin(origin(conn)) and origin(conn) != ""
      end
    else
      false
    end
  end

  defp normalize_origin(value) do
    case URI.parse(value) do
      %URI{scheme: scheme, host: host, port: port} when is_binary(scheme) and is_binary(host) ->
        {String.downcase(scheme), String.downcase(host), port}

      _ ->
        :invalid
    end
  end
end
