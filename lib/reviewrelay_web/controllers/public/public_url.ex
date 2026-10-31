defmodule ReviewRelayWeb.PublicURL do
  @moduledoc """
  Public base URL of this instance (port of `src/lib/public-url.ts`). `REVIEWRELAY_BASE_URL` wins when set, because
  Host / X-Forwarded-* headers are client- or proxy-controlled; the request origin is only a fallback.
  Only the `REVIEWRELAY_` variable is read (decision: no legacy fallback).
  """

  @doc "Configured base URL without trailing slash, or nil when unset/invalid (http(s) only, no credentials)."
  def configured_base_url(value \\ ReviewRelay.Env.app_env("BASE_URL")) do
    value = value |> to_string() |> String.trim() |> String.replace(~r{/+$}, "")

    with true <- value != "",
         %URI{scheme: scheme, host: host, userinfo: nil} = uri
         when scheme in ["http", "https"] and is_binary(host) and host != "" <-
           URI.parse(value) do
      port = if uri.port && uri.port != URI.default_port(scheme), do: ":#{uri.port}", else: ""
      path = (uri.path || "") |> String.replace(~r{/+$}, "")
      "#{scheme}://#{String.downcase(host)}#{port}#{path}"
    else
      _ -> nil
    end
  end

  @doc "Origin as seen by the client (X-Forwarded-Host/-Proto first, then Host); \"\" when unknown."
  def request_origin(%Plug.Conn{} = conn) do
    host = first_value(conn, "x-forwarded-host") || first_value(conn, "host") || conn.host || ""

    if host == "" do
      ""
    else
      proto =
        case first_value(conn, "x-forwarded-proto") do
          nil ->
            cond do
              conn.scheme == :https -> "https"
              Regex.match?(~r/^(localhost|127\.0\.0\.1|\[::1\])(:\d+)?$/i, host) -> "http"
              conn.scheme == :http -> "http"
              true -> "https"
            end

          value ->
            String.downcase(value)
        end

      "#{if proto == "http", do: "http", else: "https"}://#{host}"
    end
  end

  @doc "Base URL for links: configured value first, request origin as fallback."
  def base_url(conn \\ nil)
  def base_url(%Plug.Conn{} = conn), do: configured_base_url() || request_origin(conn)
  def base_url(_), do: configured_base_url() || ReviewRelayWeb.Endpoint.url()

  defp first_value(conn, header) do
    case Plug.Conn.get_req_header(conn, header) do
      [value | _] ->
        case value |> String.split(",") |> hd() |> String.trim() do
          "" -> nil
          first -> first
        end

      [] ->
        nil
    end
  end
end
