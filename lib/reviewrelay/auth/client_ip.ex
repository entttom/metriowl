defmodule ReviewRelay.Auth.ClientIP do
  @moduledoc """
  Client IP for per-IP rate limits (`src/lib/client-ip.ts`).

  With REVIEWRELAY_TRUSTED_PROXY_HOPS=N (default 1: one reverse proxy such as Traefik, Caddy or nginx in front of
  the container) the N-th X-Forwarded-For entry from the right is used; REVIEWRELAY_CLIENT_IP_HEADER (e.g.
  cf-connecting-ip) uses one header the trusted proxy always overwrites instead. Both are only read when the TCP
  peer is a trusted proxy: loopback/private/link-local/CGNAT/unique-local addresses by default, or the
  comma-separated CIDRs in REVIEWRELAY_TRUSTED_PROXIES. Otherwise, and when the header is missing or unparsable,
  the peer address is used.
  Keys are normalized: port/brackets/zone stripped, IPv4-mapped IPv6 unwrapped, IPv6 reduced to its /64.
  """

  @default_hops 1

  @default_trusted_proxies ~w(127.0.0.0/8 10.0.0.0/8 172.16.0.0/12 192.168.0.0/16 100.64.0.0/10 169.254.0.0/16
                              ::1/128 fc00::/7 fe80::/10)

  def trusted_proxy_hops do
    case Integer.parse(String.trim(ReviewRelay.Env.app_env("TRUSTED_PROXY_HOPS", ""))) do
      {value, ""} when value >= 0 and value <= 10 -> value
      _ -> @default_hops
    end
  end

  @doc """
  Client IP from request headers (list of {name, value}) and the TCP peer address (string).

  Security review finding 2: forwarded headers are only honoured when the peer is a trusted proxy; a missing,
  empty or unparsable header falls back to the peer address, so a client can neither choose its key nor escape the
  per-IP limits. nil only when neither the headers nor the peer name an address.
  """
  def from_headers(headers, peer \\ nil) do
    peer_ip = normalize(peer)

    if peer_ip != nil and not trusted_proxy?(peer) do
      peer_ip
    else
      forwarded(headers) || peer_ip
    end
  end

  defp forwarded(headers) do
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
          nil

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

  @doc "True when `peer` (an address string) may set forwarded headers (REVIEWRELAY_TRUSTED_PROXIES or private ranges)."
  def trusted_proxy?(peer) when is_binary(peer) do
    case peer |> String.trim() |> String.trim_leading("[") |> String.trim_trailing("]") |> parse_address() do
      {:ok, address} -> Enum.any?(trusted_proxies(), &in_cidr?(address, &1))
      _ -> false
    end
  end

  def trusted_proxy?(_peer), do: false

  defp trusted_proxies do
    case ReviewRelay.Env.app_env("TRUSTED_PROXIES") do
      nil -> @default_trusted_proxies
      value -> String.split(value, [",", " "], trim: true)
    end
    |> Enum.flat_map(fn cidr -> cidr |> parse_cidr() |> List.wrap() end)
  end

  defp parse_address(value) do
    case :inet.parse_strict_address(String.to_charlist(value)) do
      {:ok, {0, 0, 0, 0, 0, 0xFFFF, a, b}} -> {:ok, {div(a, 256), rem(a, 256), div(b, 256), rem(b, 256)}}
      other -> other
    end
  end

  defp parse_cidr(cidr) do
    {address, bits} =
      case String.split(String.trim(cidr), "/", parts: 2) do
        [address, bits] -> {address, Integer.parse(bits)}
        [address] -> {address, :full}
      end

    case parse_address(address) do
      {:ok, parsed} ->
        size = bit_size(to_bits(parsed))

        case bits do
          :full -> {parsed, size}
          {n, ""} when n >= 0 and n <= size -> {parsed, n}
          _ -> nil
        end

      _ ->
        nil
    end
  end

  defp in_cidr?(address, {network, bits}) when tuple_size(address) == tuple_size(network) do
    <<a::bitstring-size(^bits), _::bitstring>> = to_bits(address)
    <<n::bitstring-size(^bits), _::bitstring>> = to_bits(network)
    a == n
  end

  defp in_cidr?(_address, _network), do: false

  defp to_bits({_, _, _, _} = address), do: address |> Tuple.to_list() |> Enum.into(<<>>, &<<&1::8>>)
  defp to_bits(address), do: address |> Tuple.to_list() |> Enum.into(<<>>, &<<&1::16>>)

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
