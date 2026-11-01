defmodule ReviewRelayWeb.DemoController do
  @moduledoc """
  Cookie-setting endpoints of the per-visitor demo (demo mode only, `ReviewRelay.DemoMode.Sandbox`). Forms post here
  from `/demo`, the login page and the demo banner; every answer is a 303 with the feedback in the flash.

    * `start` – claims a sandbox, signs the visitor in as its admin (limited per client IP and hour)
    * `switch` – signs in as the sandbox's admin, editor or viewer (only inside the own sandbox)
    * `reset` – replaces the own sandbox with a fresh one (same visit)
  """
  use ReviewRelayWeb, :controller

  require Logger
  alias ReviewRelay.Auth.ClientIP
  alias ReviewRelay.DemoMode
  alias ReviewRelay.DemoMode.{Sandbox, Stats}
  alias ReviewRelayWeb.{AuthFeedback, UserAuth}

  plug ReviewRelayWeb.Plugs.BodyLimit, max: 8_000
  plug :require_demo_mode

  defp require_demo_mode(conn, _opts) do
    if DemoMode.enabled?(), do: conn, else: conn |> send_resp(404, "Not Found") |> halt()
  end

  def start(conn, params) do
    with :ok <- rate_limit(conn),
         meta = Stats.meta(params, user_agent(conn), AuthFeedback.locale(conn), conn.host),
         {:ok, %{visit: visit, tenant_id: tenant_id, user_id: user_id}} <- Sandbox.claim(meta) do
      Stats.action(visit.id, "demo_start")

      conn
      |> UserAuth.log_in_tenant_user(tenant_id, user_id)
      |> AuthFeedback.success("/", welcome())
    else
      {:error, error} -> AuthFeedback.error(conn, "/demo", error)
    end
  rescue
    error ->
      Logger.error("[demo] start failed: #{Exception.message(error)}")
      AuthFeedback.error(conn, "/demo", Sandbox.start_error())
  end

  def switch(conn, %{"role" => role}) when is_binary(role) do
    with {:ok, visit} <- own_visit(conn),
         user_id when is_binary(user_id) <- Sandbox.user_for_role(visit.tenant_id, role) do
      Stats.action(visit.id, "demo_role:" <> role)
      conn |> UserAuth.log_in_tenant_user(visit.tenant_id, user_id) |> AuthFeedback.see_other("/")
    else
      _ -> AuthFeedback.error(conn, "/demo", expired())
    end
  end

  def switch(conn, _params), do: AuthFeedback.error(conn, "/demo", expired())

  def reset(conn, _params) do
    with {:ok, visit} <- own_visit(conn),
         {:ok, %{tenant_id: tenant_id, user_id: user_id}} <- Sandbox.reset(visit) do
      Stats.action(visit.id, "demo_reset")

      conn
      |> UserAuth.log_in_tenant_user(tenant_id, user_id)
      |> AuthFeedback.success("/", ReviewRelay.UserError.new("Deine Demo wurde zurückgesetzt.", "Your demo was reset."))
    else
      {:error, %ReviewRelay.UserError{} = error} -> AuthFeedback.error(conn, "/demo", error)
      _ -> AuthFeedback.error(conn, "/demo", expired())
    end
  end

  # The visit of the sandbox the current session belongs to.
  defp own_visit(conn) do
    case UserAuth.current_session(conn) do
      %{"scope" => "tenant", "tenant_id" => tenant_id} ->
        case Sandbox.active_visit(tenant_id) do
          nil -> :error
          visit -> {:ok, visit}
        end

      _ ->
        :error
    end
  end

  defp rate_limit(conn) do
    limit = Sandbox.config(:starts_per_ip_hour)
    key = "demo_start:" <> to_string(ClientIP.from_conn(conn))

    case ReviewRelay.MachineRateLimit.hit(key, 3_600_000, max(limit, 1)) do
      {:allow, _count} -> :ok
      {:deny, _retry_ms} -> {:error, Sandbox.rate_error()}
    end
  end

  defp user_agent(conn), do: conn |> get_req_header("user-agent") |> List.first()

  defp welcome do
    hours = Sandbox.config(:hours)

    ReviewRelay.UserError.new(
      "Willkommen in deiner eigenen Demo! Probier alles aus – die Sandbox gehört nur dir und wird nach #{hours} Stunden gelöscht.",
      "Welcome to your own demo! Try anything – the sandbox is yours alone and is deleted after #{hours} hours."
    )
  end

  defp expired do
    ReviewRelay.UserError.new(
      "Diese Demo ist abgelaufen. Starte einfach eine neue.",
      "This demo has expired. Just start a new one."
    )
  end
end
