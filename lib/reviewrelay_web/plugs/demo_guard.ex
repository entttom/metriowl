defmodule ReviewRelayWeb.Plugs.DemoGuard do
  @moduledoc """
  Refuses a JSON controller action in demo mode (`ReviewRelay.DemoMode.guard/1`) with 403
  `{error, detail, demoMode: true}`. Usage: `plug ReviewRelayWeb.Plugs.DemoGuard, :passkeys when action in [...]`.
  """
  import Plug.Conn

  def init(action) when is_atom(action), do: action

  def call(conn, action) do
    case ReviewRelay.DemoMode.guard(action) do
      :ok ->
        conn

      {:error, error} ->
        locale = locale(conn)

        body = %{
          error: ReviewRelay.UserError.localized(error, locale),
          detail: ReviewRelay.UserError.detail(error, locale),
          demoMode: true
        }

        conn
        |> put_resp_header("cache-control", "no-store")
        |> put_status(403)
        |> Phoenix.Controller.json(body)
        |> halt()
    end
  end

  defp locale(conn) do
    case conn do
      %{private: %{plug_session_fetch: :done}} -> get_session(conn, "locale") || "de"
      _ -> "de"
    end
  end
end
