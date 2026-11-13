defmodule ReviewRelayWeb.StoresRedirectController do
  @moduledoc """
  Former store settings pages, merged into `/stores` (permanent redirects, bookmarks keep working):

    * `/connections` → `/stores?store=apple`, `/connections/:id` → `/stores/apple/:id?tab=access`
    * `/settings/google-play` → `/stores?store=google`,
      `/settings/google-play/connections/:id` → `/stores/google/:id?tab=access`,
      `/settings/google-play/apps/:id` → `/apps/:id#stores`
    * `/settings/sales` → `/stores` (sales data is set up per account; financial access moved to
      `/settings/sales/access`)
  """
  use ReviewRelayWeb, :controller

  def apple(conn, %{"id" => id}), do: permanent(conn, "/stores/apple/#{segment(id)}?tab=access")
  def apple(conn, _params), do: permanent(conn, "/stores?store=apple")

  def google(conn, %{"id" => id}), do: permanent(conn, "/stores/google/#{segment(id)}?tab=access")
  def google(conn, _params), do: permanent(conn, "/stores?store=google")

  def google_app(conn, %{"id" => id}), do: permanent(conn, "/apps/#{segment(id)}#stores")

  def sales(conn, _params), do: permanent(conn, "/stores")

  defp segment(id), do: URI.encode(to_string(id), &URI.char_unreserved?/1)

  defp permanent(conn, path), do: conn |> put_status(308) |> redirect(to: path)
end
