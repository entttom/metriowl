defmodule ReviewRelayWeb.OfflineSyncController do
  @moduledoc """
  `POST /api/offline/sync` (`src/app/api/offline/sync/route.ts`): applies one operation of the browser's offline queue
  (IndexedDB `reviewrelay-offline`): a manual draft (checked against the edit version it was written on) or an internal
  note. Idempotent per operation id. JSON in and out, `no-store`.
  """
  use ReviewRelayWeb, :controller

  alias ReviewRelay.Actor
  alias ReviewRelay.Auth.Access
  alias ReviewRelay.Reviews.Workspace

  @max_bytes 32_000

  def sync(conn, params) do
    locale = conn.assigns[:locale] || "de"
    t = fn de, en -> ReviewRelayWeb.I18n.tr(locale, de, en) end

    {status, body} =
      case conn.assigns[:current_actor] do
        %Actor{kind: :user} = actor -> handle(conn, actor, params, locale, t)
        _ -> {401, %{ok: false, error: t.("Nicht angemeldet.", "Not signed in.")}}
      end

    conn
    |> put_resp_header("cache-control", "no-store")
    |> put_status(status)
    |> json(body)
  end

  defp handle(conn, actor, params, locale, t) do
    content_type = conn |> get_req_header("content-type") |> List.first() |> to_string() |> String.downcase()
    length = conn |> get_req_header("content-length") |> List.first() |> to_string() |> Integer.parse()

    cond do
      not Access.can_edit_reviews?(actor) ->
        {403,
         %{
           ok: false,
           error: t.("Keine Berechtigung zum Bearbeiten von Reviews.", "You are not allowed to edit reviews.")
         }}

      not String.contains?(content_type, "application/json") ->
        {415,
         %{
           ok: false,
           error: t.("Content-Type application/json ist erforderlich.", "Content-Type application/json is required.")
         }}

      match?({n, _} when n > @max_bytes, length) ->
        {413, %{ok: false, error: t.("Offline-Sync-Anfrage ist zu groß.", "Offline sync request is too large.")}}

      not is_map(params) or Map.has_key?(params, "_json") ->
        {400, %{ok: false, error: t.("Ungültige Offline-Sync-Anfrage.", "Invalid offline sync request.")}}

      true ->
        expected =
          case params["expectedVersion"] do
            n when is_integer(n) -> n
            _ -> nil
          end

        Workspace.offline_sync(actor, Map.put(params, "expectedVersion", expected), locale)
    end
  end
end
