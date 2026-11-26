defmodule MetriOwl.ProductAnalytics.Geo do
  @moduledoc """
  Country (and region) of an ingestion request, only for workspaces that enabled GeoIP
  (`pa_settings.geo_enabled`, off by default). The IP address is only used in memory for the lookup and never
  stored or logged; only the ISO country code and the region name are kept with the event.

  Sources, in this order:

  1. Country headers of a CDN in front of MetriOwl (`CF-IPCountry`, `CloudFront-Viewer-Country`,
     `CloudFront-Viewer-Country-Region-Name`, `CDN-RequestCountryCode`), only when the TCP peer is a trusted proxy
     (`MetriOwl.Auth.ClientIP.trusted_proxy?/1`), so a client cannot choose its country.
  2. The local DB-IP Lite database (`MetriOwl.ProductAnalytics.GeoDB`, CC BY 4.0, "IP Geolocation by DB-IP"),
     server-wide `METRIOWL_GEOIP=country` (default, country only), `city` (country and region) or `off`.

  Without a source the result is empty (`%{country: "", region: ""}`).
  """

  @database :pa_geoip
  @empty %{country: "", region: ""}
  @country_headers ~w(cf-ipcountry cloudfront-viewer-country cdn-requestcountrycode x-vercel-ip-country)
  @region_headers ~w(cloudfront-viewer-country-region-name x-vercel-ip-country-region)

  @doc "Geolix database id of the local database."
  def database, do: @database

  @doc "Server-wide mode: `:country`, `:city` or `:off` (`METRIOWL_GEOIP`; `:geoip_mode` app env in tests)."
  @spec mode() :: :country | :city | :off
  def mode do
    case Application.get_env(:metriowl, :geoip_mode) || MetriOwl.Env.app_env("GEOIP", "country") do
      mode when mode in [:country, :city, :off] -> mode
      "city" -> :city
      "off" -> :off
      _ -> :country
    end
  end

  @doc """
  Looks up a request. `client` is the map built by the ingest controller: `%{ip: address string or nil,
  headers: [{name, value}], trusted_proxy: boolean}`.
  """
  @spec lookup(map()) :: %{country: String.t(), region: String.t()}
  def lookup(%{} = client) do
    from_headers(client) || from_database(Map.get(client, :ip)) || @empty
  rescue
    _ -> @empty
  end

  def lookup(_client), do: @empty

  defp from_headers(%{trusted_proxy: true, headers: headers}) when is_list(headers) do
    country = headers |> header(@country_headers) |> country_code()

    if country != "" do
      %{country: country, region: headers |> header(@region_headers) |> region()}
    end
  end

  defp from_headers(_client), do: nil

  defp from_database(ip) when is_binary(ip) do
    with false <- mode() == :off,
         {:ok, address} <- address(ip),
         %{} = result <- Geolix.lookup(address, where: @database, as: :raw) do
      country = result |> get([:country, :iso_code]) |> country_code()

      if country != "" do
        region =
          case get(result, [:subdivisions]) do
            [first | _] -> first |> get([:names, :en]) |> region()
            _ -> ""
          end

        %{country: country, region: region}
      end
    else
      _ -> nil
    end
  end

  defp from_database(_ip), do: nil

  # ClientIP normalises IPv6 to its /64 ("2001:db8:1:2::/64"): the network address is good enough for GeoIP.
  defp address(ip) do
    ip
    |> String.split("/")
    |> hd()
    |> String.to_charlist()
    |> :inet.parse_address()
  end

  defp get(map, []), do: map

  defp get(map, [key | rest]) when is_map(map),
    do: get(Map.get(map, key) || Map.get(map, Atom.to_string(key)), rest)

  defp get(_other, _path), do: nil

  defp header(headers, names) do
    Enum.find_value(names, fn name ->
      Enum.find_value(headers, fn {k, v} -> if String.downcase(k) == name, do: v end)
    end)
  end

  # "XX" (unknown) and "T1" (Tor) are not countries.
  defp country_code(value) when is_binary(value) do
    code = value |> String.trim() |> String.upcase()
    if Regex.match?(~r/^[A-Z]{2}$/, code) and code not in ["XX", "T1"], do: code, else: ""
  end

  defp country_code(_), do: ""

  defp region(value) when is_binary(value), do: value |> String.trim() |> String.slice(0, 100)
  defp region(_), do: ""
end
