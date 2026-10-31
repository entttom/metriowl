defmodule ReviewRelayWeb.LiveRevisionController do
  @moduledoc """
  `GET /api/live` (signed-in tenant user): `{revision}` – an opaque string that changes whenever reviews, apps,
  notifications or label assignments change. Kept for compatibility and as polling fallback of the `LiveRevision`
  hook; LiveViews get changes through `ReviewRelay.Public.LiveRevision` (PubSub). 401 `{error: "Unauthorized"}`.
  """
  use ReviewRelayWeb, :controller

  def show(conn, _params) do
    case conn.assigns[:current_actor] do
      %ReviewRelay.Actor{kind: :user, tenant_id: tenant_id} when is_binary(tenant_id) ->
        conn
        |> put_resp_header("cache-control", "no-store")
        |> json(%{revision: ReviewRelay.Public.LiveRevision.revision(tenant_id)})

      _ ->
        conn
        |> put_resp_header("cache-control", "no-store")
        |> put_status(401)
        |> json(%{error: "Unauthorized"})
    end
  end
end
