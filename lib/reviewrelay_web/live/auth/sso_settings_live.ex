defmodule ReviewRelayWeb.SettingsLive.Sso do
  @moduledoc """
  Single sign-on settings (`src/app/settings/sso/page.tsx`): OIDC provider, allowed domains, auto-provisioning.
  Saving decides who can sign in, so it needs a step-up (sudo window or inline password/2FA).
  """
  use ReviewRelayWeb, :live_view

  import ReviewRelayWeb.SecurityComponents, only: [step_up_fields: 1]

  alias ReviewRelay.Auth.{OIDC, StepUp}
  alias ReviewRelay.UserError
  alias ReviewRelayWeb.AuthLive.Helpers

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:page_title, "Single Sign-On")
     |> assign(:client_ip, Helpers.client_ip(socket))
     |> assign(:redirect_uri, "/api/auth/oidc/callback")
     |> load()}
  end

  @impl true
  def handle_params(_params, url, socket) do
    base =
      ReviewRelayWeb.OidcController.configured_base_url() ||
        case URI.parse(url) do
          %URI{scheme: scheme, authority: authority} when is_binary(scheme) -> "#{scheme}://#{authority}"
          _ -> ""
        end

    {:noreply, assign(socket, :redirect_uri, "#{base}/api/auth/oidc/callback")}
  end

  defp load(socket) do
    socket
    |> assign(:oidc, OIDC.settings(socket.assigns.current_actor.tenant_id))
    |> assign(:step_up_active, StepUp.active?(socket.assigns.current_actor))
  end

  @impl true
  def handle_event("oidc_save", params, socket) do
    actor = socket.assigns.current_actor
    yes = fn key -> params[key] in ["1", "on", "true"] end

    secret =
      cond do
        yes.("clearClientSecret") -> ""
        String.trim(to_string(params["clientSecret"] || "")) == "" -> nil
        true -> params["clientSecret"]
      end

    with :ok <- step_up(actor, params, socket.assigns.client_ip),
         {:ok, _} <-
           OIDC.save_settings(actor, %{
             enabled: yes.("enabled"),
             issuer: params["issuer"],
             client_id: params["clientId"],
             client_secret: secret,
             scopes: params["scopes"],
             allowed_domains: params["allowedDomains"],
             auto_provision: yes.("autoProvision"),
             default_role: params["defaultRole"]
           }) do
      {:noreply,
       socket
       |> Helpers.flash(:info, UserError.new("OIDC/SSO-Einstellungen gespeichert.", "OIDC/SSO settings saved."))
       |> load()}
    else
      {:error, error, detail} ->
        {:noreply, socket |> Helpers.flash(:error, error, detail) |> load()}

      {:error, %UserError{} = error} ->
        {:noreply, Helpers.flash(socket, :error, error)}

      _ ->
        {:noreply,
         Helpers.flash(
           socket,
           :error,
           UserError.new("Die Aktion konnte nicht abgeschlossen werden.", "The action could not be completed.")
         )}
    end
  end

  defp step_up(actor, params, ip) do
    case StepUp.verify(actor, params, ip) do
      :ok -> :ok
      {:error, error} -> {:error, error, StepUp.detail(error)}
    end
  end

  defp role_label("admin"), do: "Admin"
  defp role_label("editor"), do: dgettext("auth", "Editor")
  defp role_label(_), do: dgettext("auth", "Viewer")

  attr :oidc, :any, required: true

  defp status(assigns) do
    ~H"""
    <%= cond do %>
      <% OIDC.enabled?(@oidc) -> %>
        <.status_pill tone="good">{dgettext("auth", "Active")}</.status_pill>
      <% @oidc.enabled -> %>
        <.status_pill tone="warn">{dgettext("auth", "Incomplete")}</.status_pill>
      <% true -> %>
        <.status_pill>{dgettext("auth", "Not active")}</.status_pill>
    <% end %>
    """
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.settings
      flash={@flash}
      current_actor={@current_actor}
      nav_counts={@nav_counts}
      current_path={@current_path}
      locale={@locale}
      theme={@theme}
      title="Single Sign-On"
      description={
        dgettext(
          "auth",
          "Sign-in through an OpenID Connect provider such as Microsoft Entra ID, Google Workspace, Okta or Keycloak."
        )
      }
    >
      <:actions><.status oidc={@oidc} /></:actions>
      <form phx-submit="oidc_save" class="admForm admStack" id="sso-form">
        <.adm_section
          id="sso-provider"
          title={dgettext("auth", "Connect provider")}
          description={
            dgettext(
              "auth",
              "Register the redirect URI with the provider, then copy the issuer, client ID and secret here."
            )
          }
        >
          <:status><.status oidc={@oidc} /></:status>
          <.field
            label={dgettext("auth", "Redirect URI for the provider")}
            hint={dgettext("auth", "Register this in the provider's app registration.")}
          >
            <input readonly value={@redirect_uri} class="admMono" />
          </.field>
          <div class="admGrid2">
            <.field label="Issuer-URL" error={dgettext("auth", "Please enter a full https URL.")}>
              <input
                name="issuer"
                type="url"
                value={@oidc.issuer || ""}
                placeholder="https://login.example.com/…"
                autocomplete="off"
                spellcheck="false"
              />
            </.field>
            <.field label="Client ID">
              <input name="clientId" value={@oidc.client_id || ""} autocomplete="off" spellcheck="false" class="admMono" />
            </.field>
          </div>
          <.secret_field
            locale={@locale}
            label="Client Secret"
            name="clientSecret"
            configured={@oidc.client_secret_encrypted not in [nil, ""]}
            clear_name="clearClientSecret"
            clear_label={dgettext("auth", "Remove stored secret")}
          />
          <.field label="Scopes" hint={dgettext("auth", "Space-separated.")}>
            <input
              name="scopes"
              value={@oidc.scopes || "openid profile email"}
              autocomplete="off"
              spellcheck="false"
              class="admMono"
            />
          </.field>
        </.adm_section>

        <.adm_section
          id="sso-who"
          title={dgettext("auth", "Who may sign in")}
          description={dgettext("auth", "Limit SSO to your domains and decide how new people are created.")}
        >
          <.field
            label={dgettext("auth", "Allowed email domains")}
            optional={dgettext("auth", "optional")}
            hint={dgettext("auth", "Comma-separated. Blank = any domain.")}
          >
            <input
              name="allowedDomains"
              value={@oidc.allowed_domains || ""}
              placeholder="example.com, example.org"
              autocomplete="off"
              spellcheck="false"
            />
          </.field>
          <.check_field
            name="autoProvision"
            label={dgettext("auth", "Automatically create users on first sign-in")}
            description={dgettext("auth", "Otherwise only users that already exist under Users & access can sign in.")}
            checked={@oidc.auto_provision}
          />
          <.field
            label={dgettext("auth", "Role for new SSO users")}
            hint={dgettext("auth", "Viewer is the safe default; roles can be changed per user afterwards.")}
          >
            <select name="defaultRole">
              <option
                :for={role <- ["viewer", "editor", "admin"]}
                value={role}
                selected={(@oidc.default_role || "viewer") == role}
              >
                {role_label(role)}
              </option>
            </select>
          </.field>
        </.adm_section>

        <.adm_section
          id="sso-save"
          title={dgettext("auth", "Enable & save")}
          description={
            dgettext("auth", "SSO changes decide who can sign in – that's why a fresh confirmation is required.")
          }
        >
          <.check_field
            name="enabled"
            label={dgettext("auth", "Enable SSO sign-in")}
            description={dgettext("auth", "Sign-in with email and password stays available as well.")}
            checked={@oidc.enabled}
          />
          <.step_up_fields actor={@current_actor} locale={@locale} active={@step_up_active} />
          <:footer><button class="button" type="submit">{dgettext("auth", "Save SSO")}</button></:footer>
        </.adm_section>
      </form>
    </Layouts.settings>
    """
  end
end
