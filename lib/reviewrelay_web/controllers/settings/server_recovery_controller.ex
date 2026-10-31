defmodule ReviewRelayWeb.ServerRecoveryController do
  @moduledoc """
  `POST /api/server/recovery/export` (port of `src/app/api/server/recovery/export/route.ts`): server-admin step-up
  (`ReviewRelay.Auth.StepUp.verify/3` with the posted password or 2FA code), recovery passphrase ≥ 16 characters,
  download of the `RVSRK1` kit (`ReviewRelay.Settings.ServerRecovery`). Control audit `server_recovery.exported`.
  """
  use ReviewRelayWeb, :controller

  alias ReviewRelay.Actor
  alias ReviewRelay.Settings.ServerRecovery

  def export(conn, params) do
    with %Actor{kind: :server_admin} = actor <- conn.assigns[:current_actor] || :unauthorized,
         :ok <- ReviewRelay.DemoMode.guard(:recovery_export),
         :ok <- size_ok(conn),
         :ok <- step_up(actor, params, conn),
         {:ok, kit} <- ServerRecovery.create_kit(to_string(params["recoveryPassphrase"] || "")) do
      ReviewRelay.ControlAudit.log("server_recovery.exported",
        server_admin_id: actor.server_admin_id,
        detail: %{bytes: byte_size(kit)}
      )

      stamp = Date.utc_today() |> Date.to_iso8601()

      conn
      |> put_resp_content_type("application/octet-stream", nil)
      |> put_resp_header("content-disposition", ~s(attachment; filename="reviewrelay-server-recovery-#{stamp}.rvsrk"))
      |> put_resp_header("cache-control", "no-store, max-age=0")
      |> put_resp_header("x-content-type-options", "nosniff")
      |> send_resp(200, kit)
    else
      :unauthorized ->
        send_resp(conn, 401, "Unauthorized")

      :too_large ->
        send_resp(conn, 413, "Payload too large")

      {:error, %ReviewRelay.UserError{} = error} ->
        conn
        |> put_resp_header("cache-control", "no-store")
        |> put_resp_content_type("text/plain")
        |> send_resp(400, ReviewRelay.UserError.localized(error, locale(conn)))
    end
  end

  defp step_up(actor, params, conn) do
    step_params = %{
      "stepUpPassword" => to_string(params["password"] || params["stepUpPassword"] || ""),
      "stepUpCode" => to_string(params["code"] || params["stepUpCode"] || "")
    }

    case ReviewRelay.Settings.Contracts.step_up_verify(actor, step_params, ReviewRelay.Auth.ClientIP.from_conn(conn)) do
      :ok ->
        :ok

      {:error, _} ->
        {:error,
         ReviewRelay.UserError.new(
           "Passwort oder gültiger TOTP-/Recovery-Code erforderlich.",
           "Password or a valid TOTP/recovery code is required."
         )}
    end
  end

  defp size_ok(conn) do
    case get_req_header(conn, "content-length") do
      [value | _] ->
        case Integer.parse(value) do
          {n, _} when n > 32_000 -> :too_large
          _ -> :ok
        end

      _ ->
        :ok
    end
  end

  defp locale(conn), do: get_session(conn, "locale") || conn.cookies["reviewrelay_locale"] || "de"
end
