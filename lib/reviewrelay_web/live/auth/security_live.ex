defmodule ReviewRelayWeb.SecurityLive.Index do
  @moduledoc """
  Personal security page of tenant users (`src/app/security/page.tsx`): password, sessions, TOTP, passkeys and the
  user's connected AI apps (OAuth connections of the MCP endpoint). Removing a passkey needs the password or a
  TOTP/recovery code (throttled step-up); disconnecting an app needs nothing (it only removes access).
  """
  use ReviewRelayWeb, :live_view

  import ReviewRelayWeb.AuthComponents

  alias ReviewRelay.Auth.{OAuth, Passkeys, PasswordChange, StepUp, TOTP}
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
    user = socket.assigns.current_user

    socket
    |> assign(:totp_enabled, user.totp_enabled)
    |> assign(:pending, TOTP.pending({:tenant, actor.tenant_id, user.id}))
    |> assign(:passkeys, Passkeys.list(actor))
    |> assign(:connected_apps, OAuth.list_grants(actor, :own))
  end

  @impl true
  def handle_event("oauth_disconnect", %{"grantId" => id}, socket) do
    case OAuth.disconnect(socket.assigns.current_actor, to_string(id)) do
      :ok ->
        {:noreply, socket |> Helpers.flash(:info, UserError.new("App getrennt.", "App disconnected.")) |> load()}

      {:error, %UserError{} = error} ->
        {:noreply, socket |> Helpers.flash(:error, error) |> load()}
    end
  end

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

    case StepUp.verify_tenant(
           actor.tenant_id,
           actor.user_id,
           %{password: params["password"], code: params["code"]},
           socket.assigns.client_ip
         ) do
      :ok ->
        passkey_id = to_string(params["passkeyId"] || "")

        if passkey_id != "" and Passkeys.delete(actor, passkey_id) do
          ReviewRelay.Audit.log(actor.tenant_id, "user.passkey_deleted",
            entity_type: "user",
            entity_id: actor.user_id,
            user_id: actor.user_id,
            actor: "web:#{actor.user.username}",
            detail: %{passkeyId: passkey_id}
          )

          {:noreply,
           socket |> Helpers.flash(:info, UserError.new("Passkey wurde entfernt.", "Passkey was removed.")) |> load()}
        else
          {:noreply,
           Helpers.flash(socket, :error, UserError.new("Passkey wurde nicht gefunden.", "Passkey was not found."))}
        end

      _ ->
        {:noreply,
         Helpers.flash(
           socket,
           :error,
           UserError.new(
             "Zum Entfernen eines Passkeys ist dein Passwort oder ein gültiger TOTP-/Recovery-Code erforderlich.",
             "Removing a passkey requires your password or a valid TOTP/recovery code."
           )
         )}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_actor={@current_actor}
      nav_counts={@nav_counts}
      current_path={@current_path}
      locale={@locale}
      theme={@theme}
      main_class="admMain"
    >
      <div class="admContent admSingle">
        <ReviewRelayWeb.SettingsComponents.setup_return_bar summary={@nav_counts && @nav_counts.setup} />
        <.page_header
          class="admPageHeader"
          title={dgettext("auth", "Security")}
          description={
            dgettext(
              "auth",
              "Your account's password, signed-in devices, two-factor authentication, passkeys and connected apps."
            )
          }
        />
        <.password_section email={@current_user.email || ""} min={PasswordChange.tenant_min_length()} />
        <.sessions_section />
        <.totp_section enabled={@totp_enabled} pending={@pending} />
        <.passkeys_section passkeys={@passkeys} locale={@locale} />
        <.connected_apps_section
          :if={@connected_apps != [] or OAuth.enabled?(@current_actor.tenant_id)}
          apps={@connected_apps}
          locale={@locale}
        />
      </div>
    </Layouts.app>
    """
  end
end
