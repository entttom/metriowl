defmodule MetriOwlWeb.SecurityLive.Index do
  @moduledoc """
  Personal security page of tenant users (`src/app/security/page.tsx`): password, sessions, TOTP, passkeys, the
  user's connected AI apps (OAuth connections of the MCP endpoint), the devices signed in with the MetriOwl apps and
  the own GitHub account (`MetriOwlWeb.SettingsLive.GithubAccountComponent`, only with a GitHub App).
  Removing a passkey needs the password or a TOTP/recovery code (throttled step-up); disconnecting an app or removing
  a device needs nothing (it only removes access).

  Admins also see "Mobile apps": the workspace switch (switching on needs a step-up, switching off signs every device
  out) and every signed-in device of the workspace, which they can remove. The API permission matrix does not apply
  to devices; they act like their user in the web, without Manage.
  """
  use MetriOwlWeb, :live_view

  import MetriOwlWeb.AuthComponents

  import MetriOwlWeb.SecurityComponents, only: [step_up_fields: 1]

  alias MetriOwl.Auth.{OAuth, Passkeys, PasswordChange, StepUp, TOTP}
  alias MetriOwl.Auth.OAuth.Devices
  alias MetriOwl.UserError
  alias MetriOwlWeb.AuthLive.Helpers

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
    |> assign(:devices, Devices.list(actor))
    |> assign(:admin?, actor.role == "admin")
    |> load_admin(actor)
  end

  defp load_admin(socket, %{role: "admin"} = actor) do
    devices = Devices.list_all(actor)

    owners =
      devices |> Enum.map(&{&1.user_id, &1[:user_name]}) |> Map.new(fn {id, name} -> {id, name || "—"} end)

    socket
    |> assign(:mobile_enabled, Devices.enabled?(actor.tenant_id))
    |> assign(:mobile_available, MetriOwl.Public.Meta.mobile_apps_enabled?())
    |> assign(:tenant_devices, devices)
    |> assign(:owners, owners)
    |> assign(:step_up_active, StepUp.active?(actor))
  end

  defp load_admin(socket, _actor), do: socket

  @impl true
  def handle_event("oauth_disconnect", %{"grantId" => id}, socket) do
    case OAuth.disconnect(socket.assigns.current_actor, to_string(id)) do
      :ok ->
        {:noreply, socket |> Helpers.flash(:info, UserError.new("App getrennt.", "App disconnected.")) |> load()}

      {:error, %UserError{} = error} ->
        {:noreply, socket |> Helpers.flash(:error, error) |> load()}
    end
  end

  def handle_event("device_remove", %{"deviceId" => id}, socket) do
    case Devices.remove(socket.assigns.current_actor, to_string(id), socket.assigns.client_ip) do
      :ok ->
        {:noreply, socket |> Helpers.flash(:info, UserError.new("Gerät abgemeldet.", "Device signed out.")) |> load()}

      {:error, :not_found} ->
        {:noreply,
         socket
         |> Helpers.flash(:error, UserError.new("Gerät nicht gefunden.", "Device not found."))
         |> load()}
    end
  end

  def handle_event("mobile_toggle", %{"enabled" => value} = params, socket) do
    actor = socket.assigns.current_actor
    enabled = value == "true"

    case Devices.set_enabled(actor, enabled, Map.put(params, "ip", socket.assigns.client_ip)) do
      :ok ->
        message =
          if enabled,
            do: UserError.new("Mobile Apps sind jetzt erlaubt.", "Mobile apps are allowed now."),
            else:
              UserError.new(
                "Ausgeschaltet. Alle Geräte wurden abgemeldet.",
                "Switched off. All devices were signed out."
              )

        {:noreply, socket |> Helpers.flash(:info, message) |> load()}

      {:error, %UserError{} = error} ->
        {:noreply, socket |> Helpers.flash(:error, error, StepUp.detail(error)) |> load()}
    end
  end

  def handle_event("delete_passkey", params, socket) do
    case MetriOwl.DemoMode.guard(:passkeys) do
      :ok ->
        delete_passkey(params, socket)

      {:error, _} ->
        {message, detail} = MetriOwl.DemoMode.refused_pair(:passkeys)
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
          MetriOwl.Audit.log(actor.tenant_id, "user.passkey_deleted",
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
        <MetriOwlWeb.SettingsComponents.setup_return_bar summary={@nav_counts && @nav_counts.setup} />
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
        <.devices_section :if={@devices != [] or @admin?} devices={@devices} locale={@locale} connect />
        <.live_component
          module={MetriOwlWeb.SettingsLive.GithubAccountComponent}
          id="github-account"
          current_actor={@current_actor}
          locale={@locale}
          return_to="/security"
        />
        <.adm_section
          :if={@admin?}
          id="mobile-apps"
          title={dgettext("auth", "Mobile apps")}
          description={
            dgettext(
              "auth",
              "When on, every user of this workspace can sign in with the MetriOwl app for iPhone, iPad and Android. A device acts like its user in the web, without Manage permissions; the API permission matrix does not apply to it. Switching off signs every device out at once."
            )
          }
        >
          <:status>
            <.status_pill tone={if @mobile_enabled, do: "good", else: "neutral"}>
              {if @mobile_enabled, do: dgettext("auth", "On"), else: dgettext("auth", "Off")}
            </.status_pill>
          </:status>
          <p :if={!@mobile_available} class="notice warn">
            {dgettext("auth", "The server operator switched the mobile apps off for this server.")}
          </p>
          <form phx-submit="mobile_toggle" id="mobile-toggle-form" class="stack">
            <input type="hidden" name="enabled" value={if @mobile_enabled, do: "false", else: "true"} />
            <.step_up_fields
              :if={!@mobile_enabled}
              actor={@current_actor}
              locale={@locale}
              active={@step_up_active}
            />
            <div class="admRowActions">
              <button
                type="submit"
                class={if @mobile_enabled, do: "button danger", else: "button"}
                data-confirm={
                  @mobile_enabled && dgettext("auth", "Switch off? Every device of this workspace is signed out.")
                }
              >
                {if @mobile_enabled, do: dgettext("auth", "Switch off"), else: dgettext("auth", "Switch on")}
              </button>
            </div>
          </form>
        </.adm_section>
        <.devices_section
          :if={@admin?}
          id="tenant-devices"
          devices={@tenant_devices}
          owners={@owners}
          locale={@locale}
          title={dgettext("auth", "Devices of this workspace")}
          description={dgettext("auth", "All devices the users of this workspace signed in. Users see their own above.")}
          empty_text={dgettext("auth", "Nobody has signed in with the app yet.")}
        />
      </div>
    </Layouts.app>
    """
  end
end
