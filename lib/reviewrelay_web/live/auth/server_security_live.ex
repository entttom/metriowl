defmodule ReviewRelayWeb.ServerLive.Security do
  @moduledoc """
  Security page of the server administrator (`src/app/server/security/page.tsx`): password, sessions, TOTP,
  passkeys. The recovery-kit form posts to `/api/server/recovery/export`, which belongs to the Settings area.
  """
  use ReviewRelayWeb, :live_view

  import ReviewRelayWeb.AuthComponents

  alias ReviewRelay.Auth.{PasswordChange, ServerPasskeys, StepUp, TOTP}
  alias ReviewRelay.UserError
  alias ReviewRelayWeb.AuthLive.Helpers

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:page_title, dgettext("auth", "Security"))
     |> assign(:client_ip, Helpers.client_ip(socket))
     |> load()}
  end

  defp load(socket) do
    actor = socket.assigns.current_actor
    admin = ReviewRelay.Auth.ServerAdmins.get(actor.server_admin_id) || socket.assigns.current_server_admin

    socket
    |> assign(:admin, admin)
    |> assign(:pending, TOTP.pending({:server, admin.id}))
    |> assign(:passkeys, ServerPasskeys.list(actor))
  end

  @impl true
  def handle_event("delete_passkey", params, socket) do
    case ReviewRelay.DemoMode.guard(:passkeys) do
      :ok ->
        delete_passkey(params, socket)

      {:error, _} ->
        {message, detail} = ReviewRelay.DemoMode.refused_pair(:passkeys)
        {:noreply, Helpers.flash(socket, :error, message, detail)}
    end
  end

  defp delete_passkey(params, socket) do
    actor = socket.assigns.current_actor

    case StepUp.verify_server(
           actor.server_admin_id,
           %{password: params["password"], code: params["code"]},
           socket.assigns.client_ip
         ) do
      :ok ->
        passkey_id = to_string(params["passkeyId"] || "")

        if passkey_id != "" and ServerPasskeys.delete(actor, passkey_id) do
          ReviewRelay.ControlAudit.log("server_admin.passkey_deleted",
            server_admin_id: actor.server_admin_id,
            detail: %{passkeyId: passkey_id}
          )

          {:noreply,
           socket
           |> Helpers.flash(:info, UserError.new("Server-Passkey wurde entfernt.", "Server passkey was removed."))
           |> load()}
        else
          {:noreply,
           Helpers.flash(socket, :error, UserError.new("Passkey wurde nicht gefunden.", "Passkey not found."))}
        end

      _ ->
        {:noreply,
         Helpers.flash(
           socket,
           :error,
           UserError.new(
             "Zum Entfernen eines Passkeys ist das Passwort oder ein gültiger TOTP-/Recovery-Code erforderlich.",
             "Removing a passkey requires your password or a valid TOTP/recovery code."
           )
         )}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.server
      flash={@flash}
      current_actor={@current_actor}
      current_path={@current_path}
      locale={@locale}
      theme={@theme}
      main_class="admMain"
    >
      <div class="admContent admSingle">
        <.page_header
          class="admPageHeader"
          eyebrow={dgettext("auth", "Server administration")}
          title={dgettext("auth", "Security")}
          description={
            dgettext("auth", "Two-factor authentication, passkeys and recovery kit for the server administrator account.")
          }
        />
        <.password_section email={to_string(@admin.email || "")} min={PasswordChange.server_min_length()} />
        <.sessions_section />
        <.totp_section enabled={@admin.totp_enabled} pending={@pending} scope="server" />
        <.passkeys_section passkeys={@passkeys} locale={@locale} scope="server" />

        <form action="/api/server/recovery/export" method="post">
          <.adm_section
            id="recovery-kit"
            title={dgettext("auth", "Server recovery kit")}
            description={
              dgettext(
                "auth",
                "Contains the control data and keys needed to restore the server, encrypted with your passphrase. Tenant data is not included."
              )
            }
          >
            <div class="notice warn">
              <strong>{dgettext("auth", "Store securely")}</strong>
              <p>
                {dgettext(
                  "auth",
                  "Keep the recovery kit and passphrase separately. A full restore additionally needs the tenant backups."
                )}
              </p>
            </div>
            <.field
              label={dgettext("auth", "Recovery passphrase")}
              hint={dgettext("auth", "At least 16 characters. Needed for decryption – cannot be recovered.")}
              error={dgettext("auth", "At least %{count} characters.", count: 16)}
            >
              <input type="password" name="recoveryPassphrase" minlength="16" autocomplete="new-password" required />
            </.field>
            <fieldset class="admFieldset">
              <legend>{dgettext("auth", "Confirm with password or 2FA code")}</legend>
              <div class="admGrid2">
                <.field label={dgettext("auth", "Current password")}>
                  <input type="password" name="password" autocomplete="current-password" />
                </.field>
                <.field label={dgettext("auth", "… or 2FA/recovery code")}>
                  <input name="code" autocomplete="one-time-code" autocapitalize="characters" spellcheck="false" />
                </.field>
              </div>
            </fieldset>
            <:footer>
              <span class="admFootNote">{dgettext("auth", "Downloads as an encrypted file.")}</span>
              <button class="button" type="submit">{dgettext("auth", "Download recovery kit")}</button>
            </:footer>
          </.adm_section>
        </form>
      </div>
    </Layouts.server>
    """
  end
end
