defmodule MetriOwlWeb.ServerLive.Tenants do
  @moduledoc """
  Server tenants page (port of `src/app/server/tenants/page.tsx` and the create/toggle routes): list, create
  (`MetriOwl.Tenants.create/2`), enable/disable (`MetriOwl.Tenants.set_enabled/3`), the 24 h hand-off panel for a
  freshly created tenant (`?created=<id>`), the welcome checklist after setup (`?welcome=1`), the passkey/2FA nudge and
  the access recovery for a locked-out tenant admin (`MetriOwl.Tenants.reset_admin_access/5`).
  """
  use MetriOwlWeb, :live_view

  require Ash.Query
  import MetriOwlWeb.SettingsComponents, only: [copy_button: 1, focus_link: 1]
  alias MetriOwl.Control.{ControlAuditLog, ServerWebauthnCredential}
  alias MetriOwlWeb.Feedback

  @reserved ~w(server admin api setup login help share health www)
  @handoff_max_age_ms 24 * 60 * 60 * 1000

  @impl true
  def mount(_params, _session, socket) do
    {:ok, assign(socket, page_title: dgettext("settings", "Tenants"), origin: nil, reset: nil)}
  end

  @impl true
  def handle_params(params, url, socket) do
    uri = URI.parse(url)
    origin = MetriOwl.Env.app_env("BASE_URL") || "#{uri.scheme}://#{uri.authority}"

    {:noreply,
     socket
     |> assign(
       origin: String.trim_trailing(origin, "/"),
       welcome: params["welcome"] == "1",
       created_id: params["created"]
     )
     |> load()}
  end

  defp load(socket) do
    admin = socket.assigns.current_server_admin
    tenants = MetriOwl.Tenants.list(true)
    handoff = handoff(socket.assigns.created_id, socket.assigns.origin)

    secured =
      admin.totp_enabled or
        ServerWebauthnCredential
        |> Ash.Query.filter(server_admin_id == ^admin.id)
        |> Ash.exists?(actor: MetriOwl.Actor.system())

    assign(socket,
      tenants: tenants,
      handoff: handoff,
      secured: secured,
      show_welcome: is_nil(handoff) and (tenants == [] or socket.assigns.welcome),
      admin: admin
    )
  end

  defp handoff(nil, _origin), do: nil

  defp handoff(id, origin) do
    with {:ok, %{} = tenant} <- MetriOwl.Tenants.get(id),
         true <- DateTime.diff(DateTime.utc_now(), tenant.created_at, :millisecond) < @handoff_max_age_ms do
      %{tenant: tenant, email: initial_admin_email(tenant.id), login_url: origin <> "/login"}
    else
      _ -> nil
    end
  rescue
    _ -> nil
  end

  defp initial_admin_email(tenant_id) do
    ControlAuditLog
    |> Ash.Query.filter(action == "tenant.created" and tenant_id == ^tenant_id)
    |> Ash.Query.sort(created_at: :desc)
    |> Ash.Query.limit(1)
    |> Ash.read_one!(actor: MetriOwl.Actor.system())
    |> case do
      %{detail: detail} when is_binary(detail) ->
        case Jason.decode(detail) do
          {:ok, %{"initialAdminEmail" => email}} when is_binary(email) and email != "" -> email
          _ -> nil
        end

      _ ->
        nil
    end
  end

  @impl true
  def handle_event("open_reset", %{"tenant-id" => id}, socket) do
    case MetriOwl.Tenants.get(to_string(id)) do
      {:ok, %{} = tenant} ->
        {:noreply, assign(socket, :reset, %{tenant: tenant, admins: MetriOwl.Tenants.admins(tenant.id)})}

      _ ->
        {:noreply, Feedback.put_error_text(socket, {"Mandant wurde nicht gefunden.", "Tenant was not found."})}
    end
  end

  def handle_event("close_reset", _params, socket), do: {:noreply, assign(socket, :reset, nil)}

  def handle_event(event, params, socket) when event in ["create", "toggle", "reset_admin"] do
    case MetriOwl.DemoMode.guard(:tenant_admin) do
      :ok ->
        # Security review finding 4: creating, enabling and disabling tenants is confirmed per action.
        MetriOwlWeb.StepUpGuard.run(socket, params, &tenant_event(event, params, &1))

      {:error, error} ->
        {:noreply, Feedback.put_error_text(socket, {error.de, error.en}, {error.detail_de, error.detail_en})}
    end
  end

  defp tenant_event("create", params, socket) do
    attrs = %{
      name: params["name"],
      slug: params["slug"],
      admin_display_name: params["adminDisplayName"] || "Administrator",
      admin_email: params["adminEmail"],
      admin_password: params["adminPassword"],
      admin_password_confirm: params["adminPasswordConfirm"] || ""
    }

    case MetriOwl.Tenants.create(attrs, server_admin_id: socket.assigns.current_server_admin.id) do
      {:ok, %{tenant: tenant}} ->
        {:noreply,
         socket
         |> MetriOwlWeb.FormReset.reset("new-tenant")
         |> push_patch(to: "/server/tenants?created=#{URI.encode_www_form(tenant.id)}")}

      {:error, %MetriOwl.UserError{} = error} ->
        {:noreply, put_flash(socket, :error, with_detail(error, socket.assigns.locale))}
    end
  rescue
    error ->
      require Logger
      Logger.error("[server] tenant creation failed: #{Exception.message(error)}")
      {:noreply, Feedback.put_error(socket, error)}
  end

  defp tenant_event("toggle", %{"enabled" => enabled} = params, socket) do
    id = to_string(params["tenantId"] || params["id"] || "")
    enabled = enabled == "1"

    with {:ok, %{} = tenant} <- MetriOwl.Tenants.get(id),
         {:ok, _} <-
           MetriOwl.Tenants.set_enabled(tenant, enabled, server_admin_id: socket.assigns.current_server_admin.id) do
      message =
        if enabled,
          do: {"Mandant „#{tenant.name}“ wurde aktiviert.", "Tenant “#{tenant.name}” was enabled."},
          else:
            {"Mandant „#{tenant.name}“ wurde deaktiviert. Offene Datenbankverbindungen und ORM-Caches wurden geschlossen.",
             "Tenant “#{tenant.name}” was disabled. Open database connections and ORM caches were closed."}

      {:noreply, socket |> Feedback.put_success(message) |> load()}
    else
      {:error, _} ->
        {:noreply,
         Feedback.put_error_text(
           socket,
           {"Der Mandant konnte nicht geändert werden.", "The tenant could not be changed."}
         )}

      _ ->
        {:noreply, Feedback.put_error_text(socket, {"Mandant wurde nicht gefunden.", "Tenant was not found."})}
    end
  end

  defp tenant_event("reset_admin", params, socket) do
    result =
      MetriOwl.Tenants.reset_admin_access(
        params["tenantId"],
        params["userId"],
        params["password"],
        params["passwordConfirm"],
        server_admin_id: socket.assigns.current_server_admin.id,
        reset_totp: params["resetTotp"] in ["1", "true", "on"]
      )

    case result do
      {:ok, user} ->
        message =
          {"Neues Passwort für #{user.display_name} gesetzt. Offene Sitzungen wurden beendet.",
           "New password set for #{user.display_name}. Open sessions were ended."}

        {:noreply, socket |> assign(:reset, nil) |> Feedback.put_success(message) |> load()}

      {:error, %MetriOwl.UserError{} = error} ->
        {:noreply, put_flash(socket, :error, with_detail(error, socket.assigns.locale))}
    end
  end

  # Detail lines of the Node.js route for the two errors that need an explanation.
  defp with_detail(%MetriOwl.UserError{en: "The tenant slug is invalid."} = error, locale),
    do: %{
      message: MetriOwl.UserError.localized(error, locale),
      detail:
        MetriOwlWeb.I18n.tr(
          locale,
          "Erlaubt sind 2–50 Kleinbuchstaben, Zahlen und Bindestriche; Anfang und Ende müssen alphanumerisch sein.",
          "Allowed are 2–50 lowercase letters, digits and hyphens; it must start and end with a letter or digit."
        )
    }

  defp with_detail(%MetriOwl.UserError{en: "This email address is already in use."} = error, locale),
    do: %{
      message: MetriOwl.UserError.localized(error, locale),
      detail:
        MetriOwlWeb.I18n.tr(
          locale,
          "Eine E-Mail-Adresse kann serverweit nur einem einzigen Benutzer zugeordnet sein.",
          "An email address can only be assigned to a single user across the server."
        )
    }

  defp with_detail(error, locale), do: MetriOwl.UserError.localized(error, locale)

  defp handoff_text(nil), do: ""

  defp handoff_text(handoff) do
    [
      dgettext("settings", "MetriOwl – access to the “%{name}” workspace", name: handoff.tenant.name),
      "#{dgettext("settings", "Sign in")}: #{handoff.login_url}",
      handoff.email && "#{dgettext("settings", "Email address")}: #{handoff.email}",
      dgettext("settings", "Password: shared with you separately."),
      dgettext("settings", "MetriOwl guides you through the setup when you first sign in.")
    ]
    |> Enum.filter(& &1)
    |> Enum.join("\n")
  end

  @impl true
  def render(assigns) do
    assigns = assign(assigns, reserved: Enum.join(@reserved, ", "), handoff_text: handoff_text(assigns.handoff))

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
          eyebrow={dgettext("settings", "Server administration")}
          title={dgettext("settings", "Tenants")}
          description={
            dgettext("settings", "Each tenant is a separate workspace with its own database, users and integrations.")
          }
        >
          <:actions :if={!@show_welcome}>
            <.focus_link
              id="create-tenant-top"
              class="button"
              href="#new-tenant"
              focus_selector="#new-tenant input[name=name]"
            >
              {dgettext("settings", "Create tenant")}
            </.focus_link>
          </:actions>
        </.page_header>

        <section
          :if={@handoff}
          class="card onbHandoff"
          id={"created-#{@handoff.tenant.id}"}
          aria-labelledby="handoff-title"
          phx-hook="HashFocus"
          data-selector="#handoff-title"
          data-always="1"
        >
          <div class="onbHandoffHead">
            <span class="onbSuccessMark" aria-hidden="true"><.icon name="check" size={18} /></span>
            <div>
              <h2 id="handoff-title" tabindex="-1">
                {dgettext("settings", "“%{name}” is ready", name: @handoff.tenant.name)}
              </h2>
              <p>
                {dgettext(
                  "settings",
                  "Pass these sign-in details on to the administrator. On first sign-in, MetriOwl guides them through the setup step by step."
                )}
              </p>
            </div>
          </div>
          <dl class="onbFacts">
            <div>
              <dt>{dgettext("settings", "Sign-in URL")}</dt>
              <dd>
                <code class="onbCode">{@handoff.login_url}</code>
                <.copy_button
                  id="copy-login-url"
                  text={@handoff.login_url}
                  label={dgettext("settings", "Copy")}
                  copied_label={dgettext("settings", "Copied")}
                  failed_label={dgettext("settings", "Copy failed – please select the text manually.")}
                  class="button ghost sm"
                />
              </dd>
            </div>
            <div :if={@handoff.email}>
              <dt>{dgettext("settings", "Email address")}</dt>
              <dd>
                <code class="onbCode">{@handoff.email}</code>
                <.copy_button
                  id="copy-admin-email"
                  text={@handoff.email}
                  label={dgettext("settings", "Copy")}
                  copied_label={dgettext("settings", "Copied")}
                  failed_label={dgettext("settings", "Copy failed – please select the text manually.")}
                  class="button ghost sm"
                />
              </dd>
            </div>
            <div>
              <dt>{dgettext("settings", "Password")}</dt>
              <dd>
                <span class="onbMuted">
                  {dgettext(
                    "settings",
                    "The password you just set. For security reasons it is not shown again – share it separately through a secure channel."
                  )}
                </span>
              </dd>
            </div>
          </dl>
          <div class="onbHandoffFoot">
            <.copy_button
              id="copy-handoff"
              text={@handoff_text}
              label={dgettext("settings", "Copy sign-in details (without password)")}
              copied_label={dgettext("settings", "Sign-in details copied")}
              failed_label={dgettext("settings", "Copy failed – please select the text manually.")}
              class="button"
            />
            <.focus_link
              id="create-another"
              class="button secondary"
              href="#new-tenant"
              focus_selector="#new-tenant input[name=name]"
            >
              {dgettext("settings", "Create another tenant")}
            </.focus_link>
            <.link class="button ghost onbPushRight" patch="/server/tenants">{dpgettext("settings", "close", "Done")}</.link>
          </div>
        </section>

        <section :if={@show_welcome} class="card onbHero" aria-labelledby="server-welcome-title">
          <div class="onbHeroText">
            <span class="admEyebrow">{dgettext("settings", "Welcome")}</span>
            <h2 id="server-welcome-title">
              {dgettext("settings", "Your server is set up, %{name}.", name: @admin.display_name)}
            </h2>
            <p>
              {dgettext(
                "settings",
                "A tenant is an isolated workspace – e.g. per company or team – with its own database, users, store connections and integrations. Here you only manage tenants; their teams work on the reviews."
              )}
            </p>
          </div>
          <ol class="onbMini">
            <li class="isDone">
              <span class="onbMiniMark" aria-hidden="true"><.icon name="check" size={12} /></span>
              <span>
                <strong>{dgettext("settings", "Server administrator created")}</strong>
                <small>{dgettext("settings", "Done")}</small>
              </span>
            </li>
            <li class="isNext">
              <span class="onbMiniMark" aria-hidden="true">2</span>
              <span>
                <strong>{dgettext("settings", "Create the first tenant")}</strong>
                <small>{dgettext("settings", "Name, slug and first administrator")}</small>
              </span>
            </li>
            <li>
              <span class="onbMiniMark" aria-hidden="true">3</span>
              <span>
                <strong>{dgettext("settings", "Hand over access")}</strong>
                <small>{dgettext("settings", "The administrator is guided through setup on first sign-in")}</small>
              </span>
            </li>
          </ol>
          <div class="onbHeroActions">
            <.focus_link id="create-first" class="button" href="#new-tenant" focus_selector="#new-tenant input[name=name]">
              {dgettext("settings", "Create the first tenant")}<.icon name="arrowRight" />
            </.focus_link>
            <.link :if={!@secured} class="button secondary" navigate="/server/security">
              <.icon name="security" />{dgettext("settings", "Enable 2FA")}<span class="badge accent">{dgettext(
                "settings",
                "Recommended"
              )}</span>
            </.link>
          </div>
        </section>

        <div :if={!@secured and !@show_welcome} class="notice info onbNotice" role="note">
          <.icon name="security" />
          <p>
            <strong>{dgettext("settings", "Recommended:")}</strong>
            {dgettext(
              "settings",
              "Protect the server administrator account with two-factor authentication or a passkey."
            )}
          </p>
          <.link class="button secondary sm" navigate="/server/security">{dpgettext("settings", "short", "Secure account")}</.link>
        </div>

        <form :if={@reset} id="reset-admin" phx-submit="reset_admin">
          <.adm_section
            id="reset-admin-section"
            title={dgettext("settings", "Restore admin access")}
            description={
              dgettext(
                "settings",
                "“%{name}”: sets a new password for an administrator of this workspace who can no longer sign in.",
                name: @reset.tenant.name
              )
            }
          >
            <input type="hidden" name="tenantId" value={@reset.tenant.id} />
            <.empty_state :if={@reset.admins == []} title={dgettext("settings", "No administrators")}>
              {dgettext("settings", "This workspace has no administrator account.")}
            </.empty_state>
            <div :if={@reset.admins != []} class="admGrid2">
              <.field label={dgettext("settings", "Administrator")}>
                <select name="userId" required phx-mounted={JS.focus()}>
                  <option :for={admin <- @reset.admins} value={admin.id}>
                    {admin.display_name} ({admin.email}){if !admin.enabled,
                      do: " – " <> dgettext("settings", "disabled")}
                  </option>
                </select>
              </.field>
              <div></div>
              <.field
                label={dgettext("settings", "New password")}
                hint={dgettext("settings", "At least 12 characters.")}
                error={dgettext("settings", "At least 12 characters.")}
              >
                <input name="password" type="password" minlength="12" maxlength="1024" required autocomplete="new-password" />
              </.field>
              <.field
                label={dgettext("settings", "Repeat password")}
                error={dgettext("settings", "At least 12 characters.")}
              >
                <input
                  name="passwordConfirm"
                  type="password"
                  minlength="12"
                  maxlength="1024"
                  required
                  autocomplete="new-password"
                />
              </.field>
            </div>
            <.check_field
              :if={@reset.admins != []}
              name="resetTotp"
              label={dgettext("settings", "Also switch off two-factor authentication")}
              description={
                dgettext(
                  "settings",
                  "Only if the authenticator app was lost as well. The admin can set it up again under Security."
                )
              }
            />
            <MetriOwlWeb.SecurityComponents.step_up_fields
              :if={@reset.admins != []}
              actor={@current_actor}
              locale={@locale}
              active={false}
              hint={dgettext("settings", "Server changes are confirmed for every action.")}
            />
            <:footer>
              <span class="admFootNote">
                {dgettext("settings", "Open sessions of the admin end. The reset is recorded in both audit logs.")}
              </span>
              <button class="button secondary" type="button" phx-click="close_reset">
                {dgettext("settings", "Cancel")}
              </button>
              <button :if={@reset.admins != []} class="button" type="submit">
                {dgettext("settings", "Set new password")}
              </button>
            </:footer>
          </.adm_section>
        </form>

        <.adm_section id="all-tenants" flush title={dgettext("settings", "All tenants")}>
          <:status>
            <.status_pill tone="info">{length(@tenants)}</.status_pill>
          </:status>
          <ul :if={@tenants != []} class="admList">
            <li :for={tenant <- @tenants} class="admRow" id={"tenant-#{tenant.id}"}>
              <div class="admRowMain">
                <span class="admRowTitle">
                  {tenant.name}
                  <.status_pill :if={tenant.enabled} tone="good">{dgettext("settings", "Active")}</.status_pill>
                  <.status_pill :if={!tenant.enabled} tone="warn">{dgettext("settings", "Disabled")}</.status_pill>
                </span>
                <span class="admRowMeta">
                  <span class="admMono">{tenant.slug}</span>
                  · {dgettext("settings", "Created")} {MetriOwlWeb.Format.date(tenant.created_at, @locale)}
                </span>
                <span>
                  <button
                    type="button"
                    class="button ghost sm"
                    phx-click="open_reset"
                    phx-value-tenant-id={tenant.id}
                    id={"tenant-reset-open-#{tenant.id}"}
                  >
                    {dgettext("settings", "Restore admin access")}
                  </button>
                </span>
              </div>
              <form class="admRowActions" id={"tenant-toggle-#{tenant.id}"} phx-submit="toggle">
                <input type="hidden" name="tenantId" value={tenant.id} />
                <input type="hidden" name="enabled" value={if tenant.enabled, do: "0", else: "1"} />
                <input
                  type="password"
                  name="stepUpPassword"
                  autocomplete="current-password"
                  maxlength="1024"
                  required
                  aria-label={dgettext("settings", "Current password")}
                  placeholder={dgettext("settings", "Current password")}
                />
                <button
                  :if={tenant.enabled}
                  class="button danger"
                  type="submit"
                  data-confirm={
                    dgettext(
                      "settings",
                      "Disable tenant “%{name}”? Users will no longer be able to sign in and background jobs stop.",
                      name: tenant.name
                    )
                  }
                >
                  {dgettext("settings", "Disable")}
                </button>
                <button :if={!tenant.enabled} class="button secondary" type="submit">
                  {dgettext("settings", "Enable")}
                </button>
              </form>
            </li>
          </ul>
          <.empty_state :if={@tenants == []} title={dgettext("settings", "No tenants yet")}>
            {dgettext("settings", "Create the first tenant below.")}
          </.empty_state>
        </.adm_section>

        <%!-- a new key after each created tenant renders a fresh, empty form (the TS route redirected) --%>
        <div id="new-tenant-form" style="display: contents">
          <form id="new-tenant" phx-submit="create">
            <.adm_section
              id="create-tenant"
              title={dgettext("settings", "Create tenant")}
              description={dgettext("settings", "Creates a new workspace together with its first administrator.")}
            >
              <div class="admGrid2">
                <.field label={dgettext("settings", "Name")} error={dgettext("settings", "Please enter a name.")}>
                  <input name="name" maxlength="100" required placeholder="Acme Apps GmbH" autocomplete="organization" />
                </.field>
                <.field
                  label={dgettext("settings", "Slug")}
                  hint={
                    dgettext("settings", "2–50 lowercase letters, digits or hyphens. Not allowed: %{reserved}.",
                      reserved: @reserved
                    )
                  }
                  error={dgettext("settings", "Only 2–50 lowercase letters, digits or hyphens.")}
                >
                  <input
                    name="slug"
                    minlength="2"
                    maxlength="50"
                    pattern="[a-z0-9\-]{2,50}"
                    required
                    placeholder="acme"
                    autocapitalize="none"
                    autocomplete="off"
                    spellcheck="false"
                    class="admMono"
                  />
                </.field>
              </div>
              <h3 class="admSubhead">{dgettext("settings", "First administrator")}</h3>
              <div class="admGrid2">
                <.field label={dgettext("settings", "Display name")} error={dgettext("settings", "Please enter a name.")}>
                  <input name="adminDisplayName" value="Administrator" maxlength="100" required autocomplete="off" />
                </.field>
                <.field
                  label={dgettext("settings", "Email address (sign-in)")}
                  hint={dgettext("settings", "Must be unique across the server.")}
                  error={dgettext("settings", "Please enter a valid email address.")}
                >
                  <input name="adminEmail" type="email" maxlength="254" required autocomplete="off" />
                </.field>
                <.field
                  label={dgettext("settings", "Password")}
                  hint={dgettext("settings", "At least 12 characters.")}
                  error={dgettext("settings", "At least 12 characters.")}
                >
                  <input
                    name="adminPassword"
                    type="password"
                    minlength="12"
                    maxlength="1024"
                    required
                    autocomplete="new-password"
                  />
                </.field>
                <.field
                  label={dgettext("settings", "Repeat password")}
                  error={dgettext("settings", "At least 12 characters.")}
                >
                  <input
                    name="adminPasswordConfirm"
                    type="password"
                    minlength="12"
                    maxlength="1024"
                    required
                    autocomplete="new-password"
                  />
                </.field>
              </div>
              <MetriOwlWeb.SecurityComponents.step_up_fields
                actor={@current_actor}
                locale={@locale}
                active={false}
                hint={dgettext("settings", "Server changes are confirmed for every action.")}
              />
              <:footer>
                <span class="admFootNote">
                  {dgettext("settings", "The administrator can sign in right away with email and password.")}
                </span>
                <button class="button" type="submit">{dgettext("settings", "Create tenant")}</button>
              </:footer>
            </.adm_section>
          </form>
        </div>
      </div>
    </Layouts.server>
    """
  end
end
