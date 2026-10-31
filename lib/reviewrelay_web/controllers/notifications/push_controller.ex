defmodule ReviewRelayWeb.PushController do
  @moduledoc """
  Browser push JSON endpoints used by the PushControls hook (port of src/app/api/push/{public-key,subscribe,
  unsubscribe}/route.ts). Session API pipeline (origin check, session); every endpoint requires a signed-in user.
  """
  use ReviewRelayWeb, :controller

  alias ReviewRelay.Actor
  alias ReviewRelay.Notifications.WebPush
  alias ReviewRelayWeb.I18n

  @max_subscribe_body 32 * 1024

  def public_key(conn, _params) do
    with_user(conn, fn actor -> json(conn, WebPush.public_key(actor.tenant_id)) end)
  end

  def subscribe(conn, params) do
    with_user(conn, fn actor ->
      cond do
        too_large?(conn) ->
          conn
          |> put_resp_header("cache-control", "no-store")
          |> put_status(413)
          |> json(%{error: "Payload too large"})

        not match?(%{enabled: true}, WebPush.settings(actor.tenant_id)) ->
          conn
          |> put_status(409)
          |> json(%{error: text(conn, "Web Push ist nicht aktiviert.", "Web Push is not enabled.")})

        true ->
          do_subscribe(conn, actor, params)
      end
    end)
  end

  defp do_subscribe(conn, actor, params) do
    endpoint = params["endpoint"]
    keys = if is_map(params["keys"]), do: params["keys"], else: %{}

    if blank?(endpoint) or blank?(keys["p256dh"]) or blank?(keys["auth"]) do
      conn
      |> put_status(400)
      |> json(%{error: text(conn, "Push-Abonnement ist unvollständig.", "The push subscription is incomplete.")})
    else
      input = %{
        endpoint: endpoint,
        p256dh: keys["p256dh"],
        auth: keys["auth"],
        user_agent: conn |> get_req_header("user-agent") |> List.first()
      }

      case WebPush.subscribe(actor, input) do
        :ok ->
          conn |> put_resp_header("cache-control", "no-store") |> json(%{ok: true})

        _ ->
          conn
          |> put_resp_header("cache-control", "no-store")
          |> put_status(400)
          |> json(%{
            error:
              text(
                conn,
                "Push-Benachrichtigungen konnten nicht aktiviert werden.",
                "Push notifications could not be enabled."
              )
          })
      end
    end
  end

  def unsubscribe(conn, params) do
    with_user(conn, fn actor ->
      endpoint = if is_binary(params["endpoint"]) and params["endpoint"] != "", do: params["endpoint"]
      {:ok, remaining} = WebPush.unsubscribe(actor, endpoint)
      json(conn, %{ok: true, remaining: remaining})
    end)
  end

  defp with_user(conn, fun) do
    case conn.assigns[:current_actor] do
      %Actor{kind: :user} = actor -> fun.(actor)
      _ -> conn |> put_status(401) |> json(%{error: "Unauthorized"})
    end
  end

  defp too_large?(conn) do
    case conn |> get_req_header("content-length") |> List.first() do
      nil ->
        false

      value ->
        case Integer.parse(value) do
          {n, ""} -> n > @max_subscribe_body
          _ -> false
        end
    end
  end

  defp blank?(value), do: not is_binary(value) or value == ""

  defp text(conn, de, en), do: I18n.tr(conn.assigns[:locale] || "de", de, en)
end
