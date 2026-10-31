defmodule ReviewRelay.Auth.ClientIP do
  @moduledoc """
  Client IP for per-IP rate limits (`src/lib/client-ip.ts`).

  With REVIEWRELAY_TRUSTED_PROXY_HOPS=N (default 1) the N-th X-Forwarded-For entry from the right is used;
  REVIEWRELAY_CLIENT_IP_HEADER (e.g. cf-connecting-ip) uses one header the trusted proxy always overwrites instead.
  Keys are normalized: port/brackets/zone stripped, IPv4-mapped IPv6 unwrapped, IPv6 reduced to its /64.
  """

  @default_hops 1

  def trusted_proxy_hops do
    case Integer.parse(String.trim(ReviewRelay.Env.app_env("TRUSTED_PROXY_HOPS", ""))) do
      {value, ""} when value >= 0 and value <= 10 -> value
      _ -> @default_hops
    end
  end

  @doc "Client IP from request headers (list of {name, value}); nil when unknown."
  def from_headers(headers, peer \\ nil) do
    custom = ReviewRelay.Env.app_env("CLIENT_IP_HEADER", "") |> String.trim() |> String.downcase()

    if custom != "" and Regex.match?(~r/^[a-z0-9-]{1,64}$/, custom) do
      headers |> header(custom) |> then(&(&1 && &1 |> String.split(",") |> hd())) |> normalize()
    else
      chain =
        (header(headers, "x-forwarded-for") || "")
        |> String.split(",")
        |> Enum.map(&String.trim/1)
        |> Enum.reject(&(&1 == ""))

      case chain do
        [] ->
          if trusted_proxy_hops() == 0 && peer, do: normalize(peer), else: nil

        _ ->
          hops = trusted_proxy_hops()
          index = if hops == 0, do: length(chain) - 1, else: max(0, length(chain) - hops)
          normalize(Enum.at(chain, index))
      end
    end
  end

  def from_conn(%Plug.Conn{req_headers: headers, remote_ip: remote_ip}) do
    from_headers(headers, remote_ip && to_string(:inet.ntoa(remote_ip)))
  end

  @doc "Canonical form for rate-limit keys."
  def normalize(nil), do: nil

  def normalize(raw) do
    value = raw |> to_string() |> String.trim() |> String.trim("\"")

    if value == "" or byte_size(value) > 100 do
      nil
    else
      value =
        case Regex.run(~r/^\[([^\]]+)\](?::\d+)?$/, value) do
          [_, inner] ->
            inner

          _ ->
            if Regex.match?(~r/^\d{1,3}(\.\d{1,3}){3}:\d+$/, value),
              do: String.replace(value, ~r/:\d+$/, ""),
              else: value
        end

      value = value |> String.split("%") |> hd() |> String.downcase()

      value =
        if String.starts_with?(value, "::ffff:") and ipv4?(String.slice(value, 7..-1//1)),
          do: String.slice(value, 7..-1//1),
          else: value

      case :inet.parse_strict_address(String.to_charlist(value)) do
        {:ok, {_, _, _, _}} ->
          value

        {:ok, {a, b, c, d, _, _, _, _}} ->
          Enum.map_join([a, b, c, d], ":", &Integer.to_string(&1, 16)) |> String.downcase() |> Kernel.<>("::/64")

        _ ->
          nil
      end
    end
  end

  defp ipv4?(value), do: match?({:ok, {_, _, _, _}}, :inet.parse_strict_address(String.to_charlist(value)))

  defp header(headers, name) do
    Enum.find_value(headers, fn {k, v} -> if String.downcase(k) == name, do: v end)
  end
end
