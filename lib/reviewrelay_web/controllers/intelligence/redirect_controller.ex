defmodule ReviewRelayWeb.IntelligenceRedirectController do
  @moduledoc """
  Legacy pages that were merged elsewhere (ports of `src/app/{operations,platform,insights,intelligence/advanced}/page.tsx`).
  Query parameters are kept; old `#anchors` are resolved by the target pages.

    * `/operations` → `/intelligence?tab=status` (permanent)
    * `/platform` → `/settings` (permanent)
    * `/insights` → `/analytics?tab=reports` (`tab=team|overview` kept; permanent)
    * `/intelligence/advanced` → tab map by `?tab=` or the Referer (incident page / `/intelligence` tab); temporary
  """
  use ReviewRelayWeb, :controller

  @tab_targets %{
    "signals" => "/intelligence?tab=signals",
    "competitors" => "/intelligence?tab=signals",
    "incidents" => "/intelligence?tab=incidents",
    "releases" => "/intelligence?tab=releases",
    "roadmap" => "/feedback?tab=features",
    "config" => "/intelligence/automation#watchlists",
    "configuration" => "/intelligence/automation#watchlists"
  }

  @doc false
  def tab_targets, do: @tab_targets

  def operations(conn, params) do
    query = params |> pairs(conn) |> Enum.reject(fn {k, _} -> k == "tab" end) |> Kernel.++([{"tab", "status"}])
    permanent(conn, "/intelligence?" <> URI.encode_query(query))
  end

  def platform(conn, _params) do
    case pairs(%{}, conn) do
      [] -> permanent(conn, "/settings")
      query -> permanent(conn, "/settings?" <> URI.encode_query(query))
    end
  end

  def insights(conn, params) do
    requested = params["tab"]
    tab = if requested in ["team", "overview"], do: requested, else: "reports"
    query = params |> pairs(conn) |> Enum.reject(fn {k, _} -> k == "tab" end) |> Kernel.++([{"tab", tab}])
    permanent(conn, "/analytics?" <> URI.encode_query(query))
  end

  def advanced(conn, params) do
    target = Map.get(@tab_targets, params["tab"] || "") || referer_tab(conn) || @tab_targets["signals"]
    uri = URI.parse(target)
    existing = URI.decode_query(uri.query || "") |> Enum.to_list()
    extra = params |> pairs(conn) |> Enum.reject(fn {k, _} -> k == "tab" end)
    query = existing ++ extra
    path = uri.path <> if(query == [], do: "", else: "?" <> URI.encode_query(query))
    path = if uri.fragment, do: path <> "#" <> uri.fragment, else: path
    redirect(conn, to: path)
  end

  # Repeated query parameters are kept in order (URLSearchParams semantics).
  defp pairs(_params, conn) do
    conn.query_string
    |> String.split("&", trim: true)
    |> Enum.map(fn pair ->
      case String.split(pair, "=", parts: 2) do
        [k, v] -> {URI.decode_www_form(k), URI.decode_www_form(v)}
        [k] -> {URI.decode_www_form(k), ""}
      end
    end)
  end

  defp permanent(conn, path) do
    conn |> put_status(308) |> redirect(to: path)
  end

  defp referer_tab(conn) do
    with [referer | _] <- get_req_header(conn, "referer"),
         %URI{path: path, query: query} <- URI.parse(referer) do
      cond do
        is_binary(path) and Regex.match?(~r{^/intelligence/incidents/[A-Za-z0-9_-]+$}, path) ->
          path

        path == "/intelligence" ->
          tab = URI.decode_query(query || "")["tab"]

          if tab in ~w(incidents releases signals status),
            do: "/intelligence?tab=#{tab}",
            else: "/intelligence?tab=incidents"

        true ->
          nil
      end
    else
      _ -> nil
    end
  end
end
