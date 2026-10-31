defmodule RevadraWeb.InsightsRedirectController do
  @moduledoc """
  `GET /insights` (port of `src/app/insights/page.tsx`): the former Insights page was merged into Auswertung. Permanent
  redirect (308) to `/analytics?…&tab=reports` (or `tab=team|overview` when requested); other query parameters are
  kept, old `#anchors` are resolved on the analytics page by the `InsightsLegacyHashRedirect` hook.
  """
  use RevadraWeb, :controller

  def show(conn, _params) do
    pairs = URI.query_decoder(conn.query_string) |> Enum.to_list()
    requested = Enum.find_value(pairs, fn {key, value} -> if key == "tab", do: value end)
    tab = if requested in ["team", "overview"], do: requested, else: "reports"
    query = pairs |> Enum.reject(fn {key, _} -> key == "tab" end) |> Kernel.++([{"tab", tab}]) |> URI.encode_query()

    conn
    |> put_status(308)
    |> redirect(to: "/analytics?" <> query)
  end
end
