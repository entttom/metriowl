defmodule ReviewRelayWeb.BackupController do
  @moduledoc """
  `POST /api/backup/database` (port of `src/app/api/backup/database/route.ts`): tenant admins download an
  encrypted logical backup of their tenant schema (`RVBK1`, see `ReviewRelay.Settings.TenantExport`).

  * A recent step-up is required: inside the 10-minute window, or inline with `stepUpPassword` / `stepUpCode`
    (`ReviewRelay.Auth.StepUp`). Otherwise 403 `{error, detail, stepUpRequired: true}` (the BackupButton hook then shows
    the confirmation fields).
  * POST only (security review finding 5): a GET variant would carry the step-up secrets and the passphrase in
    the query string (logs, history) and skip the Origin check of the `:session_api` pipeline.
  * `backupPassphrase` (≥ 16 characters) encrypts the download – new compared to the Node.js version, which
    handed out the raw SQLite file.
  * Audit `backup.database_downloaded` with file name and size.
  """
  use ReviewRelayWeb, :controller

  alias ReviewRelay.Actor
  alias ReviewRelay.Settings.TenantExport

  plug ReviewRelayWeb.Plugs.DemoGuard, :backup_export

  def download(conn, params) do
    locale = locale(conn)
    tr = fn de, en -> ReviewRelayWeb.I18n.tr(locale, de, en) end

    case conn.assigns[:current_actor] do
      %Actor{kind: :user, role: "admin"} = actor ->
        with :ok <- size_ok(conn),
             :ok <- step_up(actor, params, conn, tr),
             {:ok, passphrase} <- passphrase(params, tr) do
          send_backup(conn, actor, passphrase, locale)
        else
          :too_large ->
            conn |> put_status(413) |> json(%{error: "Request too large"})

          {:error, status, body} ->
            conn |> put_resp_header("cache-control", "no-store") |> put_status(status) |> json(body)
        end

      _ ->
        conn
        |> put_status(403)
        |> json(%{
          error: tr.("Keine Berechtigung.", "Not allowed."),
          detail:
            tr.(
              "Datenbank-Backups können nur Administratoren herunterladen.",
              "Only administrators can download database backups."
            )
        })
    end
  end

  defp send_backup(conn, actor, passphrase, locale) do
    stamp =
      DateTime.utc_now()
      |> DateTime.truncate(:millisecond)
      |> DateTime.to_iso8601()
      |> String.replace(":", "-")
      |> String.replace("T", "_")
      |> String.replace("Z", "")

    filename = "reviewrelay-backup-#{stamp}.rvbk"

    case TenantExport.encrypted_bundle(actor.tenant_id, passphrase) do
      {:ok, bundle} ->
        ReviewRelay.Audit.log(actor.tenant_id, "backup.database_downloaded",
          entity_type: "database",
          detail: %{filename: filename, bytes: byte_size(bundle)},
          actor: actor
        )

        conn
        |> put_resp_content_type("application/octet-stream", nil)
        |> put_resp_header("content-disposition", ~s(attachment; filename="#{filename}"))
        |> put_resp_header("cache-control", "no-store, max-age=0")
        |> put_resp_header("pragma", "no-cache")
        |> put_resp_header("x-content-type-options", "nosniff")
        |> send_resp(200, bundle)

      {:error, error} ->
        friendly = ReviewRelayWeb.Feedback.friendly_error(error, :backup, locale)
        conn |> put_status(500) |> json(%{error: friendly.message, detail: friendly.detail})
    end
  end

  defp step_up(actor, params, conn, tr) do
    password = to_string(params["stepUpPassword"] || "")
    code = String.trim(to_string(params["stepUpCode"] || ""))

    cond do
      # Inside the window StepUp.verify/3 still re-checks the stored role (security review finding 1).
      ReviewRelay.Settings.Contracts.step_up_active?(actor) ->
        case ReviewRelay.Settings.Contracts.step_up_verify(actor, %{}, client_ip(conn)) do
          :ok -> :ok
          {:error, error} -> {:error, 403, %{error: ReviewRelayWeb.I18n.error_message(error, locale(conn))}}
        end

      password == "" and code == "" ->
        {:error, 403,
         %{
           error:
             tr.(
               "Bitte bestätige diese Aktion mit deinem Passwort oder 2FA-Code.",
               "Please confirm this action with your password or 2FA code."
             ),
           detail:
             tr.(
               "Kritische Änderungen (Rollen, E-Mail, Passwörter, Admins, API-Tokens, SSO, Backups) erfordern eine erneute Bestätigung; danach gilt sie 10 Minuten für diese Sitzung.",
               "Critical changes (roles, email, passwords, admins, API tokens, SSO, backups) require re-confirmation; it then stays valid for 10 minutes in this session."
             ),
           stepUpRequired: true
         }}

      true ->
        case ReviewRelay.Settings.Contracts.step_up_verify(
               actor,
               %{"stepUpPassword" => password, "stepUpCode" => code},
               client_ip(conn)
             ) do
          :ok ->
            :ok

          {:error, _} ->
            {:error, 403,
             %{
               error: tr.("Passwort oder 2FA-Code ist nicht korrekt.", "The password or 2FA code is incorrect."),
               detail:
                 tr.(
                   "Nach mehreren Fehlversuchen wird die Bestätigung vorübergehend gesperrt.",
                   "After several failed attempts, confirmation is temporarily locked."
                 ),
               stepUpRequired: true
             }}
        end
    end
  end

  defp passphrase(params, tr) do
    passphrase = to_string(params["backupPassphrase"] || "")

    if String.length(passphrase) >= 16 and String.length(passphrase) <= 1024 do
      {:ok, passphrase}
    else
      {:error, 400,
       %{
         error:
           tr.(
             "Die Backup-Passphrase muss mindestens 16 Zeichen lang sein.",
             "The backup passphrase must be at least 16 characters long."
           )
       }}
    end
  end

  defp size_ok(%{method: "POST"} = conn) do
    case get_req_header(conn, "content-length") do
      [value | _] ->
        case Integer.parse(value) do
          {n, _} when n > 8192 -> :too_large
          _ -> :ok
        end

      _ ->
        :ok
    end
  end

  defp size_ok(_conn), do: :ok

  defp client_ip(conn), do: ReviewRelay.Auth.ClientIP.from_conn(conn)
  defp locale(conn), do: get_session(conn, "locale") || "de"
end
