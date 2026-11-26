defmodule MetriOwlWeb.UsersLive.Index do
  @moduledoc """
  Users & access (`src/app/users/page.tsx`): roles, app access, password reset, Telegram link and new users.
  Create/update/telegram forms are LiveView events with the rules of `src/app/api/users/*` (`MetriOwl.Auth.Users`).
  `/users` lists the users (and adds new ones), `/users/:id` is the page of one user.
  """
  use MetriOwlWeb, :live_view

  import MetriOwlWeb.SecurityComponents, only: [step_up_fields: 1]

  alias MetriOwl.Auth.{StepUp, Users}
  alias MetriOwl.Tenancy
  alias MetriOwlWeb.AuthLive.Helpers

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:user_id, nil)
     |> assign(:client_ip, Helpers.client_ip(socket))
     |> assign(:form_nonce, 0)
     |> assign(:password_reset_open, false)
     |> load()}
  end

  defp load(socket) do
    actor = socket.assigns.current_actor
    rows = Users.list(actor)

    apps =
      MetriOwl.Reviews.App
      |> Ash.read!(Tenancy.opts(actor))
      |> Enum.sort_by(&String.downcase(&1.name))

    socket
    |> assign(:rows, rows)
    |> assign(:apps, apps)
    |> assign(:access, Users.access_map(actor))
    |> assign(:active_admins, Enum.count(rows, &(&1.enabled and &1.role == "admin")))
    |> assign(:step_up_active, StepUp.active?(actor))
    |> assign_user()
  end

  @impl true
  def handle_params(%{"id" => id}, _uri, socket) do
    socket = socket |> assign(:user_id, id) |> assign(:password_reset_open, false) |> assign_user()

    case socket.assigns.user do
      nil -> raise MetriOwlWeb.AuthLive.NotFoundError
      _user -> {:noreply, socket}
    end
  end

  def handle_params(_params, _uri, socket) do
    {:noreply,
     socket |> assign(:user_id, nil) |> assign_user() |> assign(:page_title, dgettext("auth", "Users & access"))}
  end

  # The user of the subpage (nil on the list), re-picked after every reload; the page is titled with their name.
  defp assign_user(%{assigns: %{user_id: id, rows: rows}} = socket) do
    case id && Enum.find(rows, &(&1.id == id)) do
      nil -> assign(socket, :user, nil)
      user -> assign(socket, user: user, page_title: user.display_name)
    end
  end

  @impl true
  def handle_event("create", params, socket) do
    actor = socket.assigns.current_actor

    case Users.create(actor, normalize(params), socket.assigns.client_ip) do
      {:ok, message} ->
        {:noreply,
         socket
         |> Helpers.flash(:info, message)
         |> update(:form_nonce, &(&1 + 1))
         |> MetriOwlWeb.FormReset.reset("new-user")
         |> load()}

      {:error, error, detail} ->
        {:noreply, socket |> Helpers.flash(:error, error, detail) |> load()}
    end
  end

  def handle_event("open_password_reset", _params, socket), do: {:noreply, assign(socket, :password_reset_open, true)}

  def handle_event("update", params, socket) do
    case Users.update(socket.assigns.current_actor, normalize(params), socket.assigns.client_ip) do
      {:ok, message} ->
        {:noreply,
         socket
         |> Helpers.flash(:info, message)
         |> update(:form_nonce, &(&1 + 1))
         |> assign(:password_reset_open, false)
         |> load()}

      {:error, error, detail} ->
        {:noreply, socket |> Helpers.flash(:error, error, detail) |> load()}
    end
  end

  def handle_event("telegram_link", params, socket) do
    case Users.telegram_link(socket.assigns.current_actor, params) do
      {:ok, message} -> {:noreply, socket |> Helpers.flash(:info, message) |> load()}
      {:error, error, detail} -> {:noreply, Helpers.flash(socket, :error, error, detail)}
    end
  end

  defp normalize(params), do: Map.put(params, "appIds", List.wrap(params["appIds"] || []))

  # ------------------------------------------------------------------------------------------- view helpers

  defp roles do
    %{
      "admin" => %{
        label: "Admin",
        short: dgettext("auth", "Manage everything, incl. users & integrations"),
        points: [
          dgettext("auth", "Access to all apps"),
          dgettext("auth", "Manage users, integrations and settings"),
          dgettext("auth", "Approve and publish responses")
        ]
      },
      "editor" => %{
        label: dgettext("auth", "Editor"),
        short: dgettext("auth", "Work on and answer reviews"),
        points: [
          dgettext("auth", "Only assigned apps"),
          dgettext("auth", "Write drafts, notes, labels"),
          dgettext("auth", "Publish responses (may require admin approval)")
        ]
      },
      "viewer" => %{
        label: dgettext("auth", "Viewer"),
        short: dgettext("auth", "Read-only"),
        points: [
          dgettext("auth", "Only assigned apps"),
          dgettext("auth", "View reviews and analytics"),
          dgettext("auth", "No changes or responses")
        ]
      }
    }
  end

  # The signed-in user's own row: their password changes on /security (with the current password), not here.
  defp own_account?(%{user_id: user_id}, %{id: id}) when is_binary(user_id), do: user_id == id
  defp own_account?(_actor, _user), do: false

  defp role_of(role) when role in ["admin", "viewer"], do: role
  defp role_of(_), do: "editor"

  defp initials(name) do
    name
    |> to_string()
    |> String.split(~r/\s+/, trim: true)
    |> Enum.take(2)
    |> Enum.map_join("", &String.first/1)
    |> case do
      "" -> "?"
      value -> value
    end
  end

  defp access_summary(user, access) do
    count = access |> Map.get(user.id, MapSet.new()) |> MapSet.size()

    cond do
      user.role == "admin" or user.access_all_apps -> dgettext("auth", "All apps")
      count == 0 -> dgettext("auth", "No apps")
      count == 1 -> dgettext("auth", "1 app")
      true -> dgettext("auth", "%{count} apps", count: count)
    end
  end

  # "email · access · last sign-in" under a user.
  defp user_meta(user, access, locale) do
    sign_in =
      if user.last_login_at,
        do: "#{dgettext("auth", "Last sign-in")} #{MetriOwlWeb.Format.date_time(user.last_login_at, locale)}",
        else: dgettext("auth", "Never signed in")

    "#{user.email || dgettext("auth", "No email address")} · #{access_summary(user, access)} · #{sign_in}"
  end

  attr :user, :map, required: true
  attr :roles, :map, required: true
  attr :current_actor, :any, required: true

  defp user_pills(assigns) do
    ~H"""
    <.status_pill :if={@user.id == @current_actor.user_id} tone="info">{dgettext("auth", "You")}</.status_pill>
    <.status_pill :if={!@user.enabled} tone="warn">{dgettext("auth", "Disabled")}</.status_pill>
    <.status_pill tone={if @user.role == "admin", do: "info", else: "neutral"}>
      {@roles[role_of(@user.role)].label}
    </.status_pill>
    """
  end

  # A row of the user list (like `link_row`, with the avatar in front): opens the user's page, which slides in.
  attr :user, :map, required: true
  attr :access, :map, required: true
  attr :roles, :map, required: true
  attr :current_actor, :any, required: true
  attr :locale, :string, required: true

  defp user_row(assigns) do
    ~H"""
    <.link navigate={~p"/users/#{@user.id}"} id={"user-#{@user.id}"} class="admLinkRow" data-nav-transition="forward">
      <span class="admUserHead">
        <span class="avatar" aria-hidden="true">{initials(@user.display_name)}</span>
        <span class="admRowMain">
          <span class="admRowTitle">
            {@user.display_name}
            <.status_pill :if={@user.id == @current_actor.user_id} tone="info">
              {dgettext("auth", "You")}
            </.status_pill><.status_pill
              :if={!@user.enabled}
              tone="warn"
            >
              {dgettext("auth", "Disabled")}
            </.status_pill>
          </span>
          <span class="admRowMeta">{user_meta(@user, @access, @locale)}</span>
        </span>
      </span>
      <span class="admSummaryEnd">
        <.status_pill tone={if @user.role == "admin", do: "info", else: "neutral"}>
          {@roles[role_of(@user.role)].label}
        </.status_pill>
        <span class="admChevron admChevronNext" aria-hidden="true"></span>
      </span>
    </.link>
    """
  end

  attr :default, :string, required: true
  attr :legend, :string, required: true
  attr :roles, :map, required: true

  defp role_choice(assigns) do
    ~H"""
    <fieldset class="admFieldset">
      <legend>{@legend}</legend>
      <div class="admRoleChoice">
        <label :for={role <- ["viewer", "editor", "admin"]}>
          <input type="radio" name="role" value={role} checked={@default == role} required />
          <span>
            <strong>{@roles[role].label}</strong><small class="muted">{@roles[role].short}</small>
            <ul class="admRolePoints">
              <li :for={point <- @roles[role].points}>{point}</li>
            </ul>
          </span>
        </label>
      </div>
    </fieldset>
    """
  end

  attr :apps, :list, required: true
  attr :assigned, :any, default: nil
  attr :access_all, :boolean, default: false

  defp app_access(assigns) do
    ~H"""
    <fieldset class="admFieldset">
      <legend>{dgettext("auth", "App access")}</legend>
      <p class="fieldHint admAdminAllApps">
        {dgettext("auth", "Admins always have access to all apps – nothing to select here.")}
      </p>
      <div class="admAppAccess">
        <.check_field
          name="accessAllApps"
          label={dgettext("auth", "Access to all apps")}
          description={dgettext("auth", "Includes apps added later. Otherwise pick individual apps below.")}
          checked={@access_all}
        />
        <div :if={@apps != []} class="admAppList" role="group" aria-label={dgettext("auth", "Individual apps")}>
          <span class="admAppListLabel">{dgettext("auth", "Individual apps (%{count})", count: length(@apps))}</span>
          <label :for={app <- @apps} class="admCheck">
            <input type="checkbox" name="appIds[]" value={app.id} checked={@assigned && MapSet.member?(@assigned, app.id)} />
            <span><span class="admCheckLabel">{app.name}</span></span>
          </label>
        </div>
        <small :if={@apps == []} class="admHint">{dgettext("auth", "No apps synced yet.")}</small>
      </div>
    </fieldset>
    """
  end

  @impl true
  def render(%{user: %{}} = assigns) do
    assigns = assign(assigns, :roles, roles())

    ~H"""
    <Layouts.settings
      flash={@flash}
      current_actor={@current_actor}
      nav_counts={@nav_counts}
      current_path={@current_path}
      locale={@locale}
      theme={@theme}
      title={@user.display_name}
      description={user_meta(@user, @access, @locale)}
      back={%{href: ~p"/users", label: dgettext("auth", "Users & access")}}
    >
      <:actions><.user_pills user={@user} roles={@roles} current_actor={@current_actor} /></:actions>

      <form class="admForm admStack admUserForm" phx-submit="update" id={"user-form-#{@user.id}"}>
        <input type="hidden" name="userId" value={@user.id} />

        <.adm_section id="user-profile" title={dgettext("auth", "Profile")}>
          <div class="admGrid2">
            <.field label={dgettext("auth", "Display name")} error={dgettext("auth", "Please enter a name.")}>
              <input name="displayName" value={@user.display_name} required maxlength="100" autocomplete="off" />
            </.field>
            <.field
              label={dgettext("auth", "Email address (sign-in)")}
              hint={dgettext("auth", "Changes apply to sign-in immediately. Must be unique on this server.")}
              error={dgettext("auth", "Please enter a valid email address.")}
            >
              <input
                type="email"
                name="email"
                value={@user.email || ""}
                required
                maxlength="254"
                autocomplete="off"
                placeholder="name@example.com"
              />
            </.field>
          </div>
        </.adm_section>

        <.adm_section id="user-access" title={dgettext("auth", "Role & app access")}>
          <.role_choice roles={@roles} default={role_of(@user.role)} legend={dgettext("auth", "Role")} />
          <.app_access
            apps={@apps}
            assigned={Map.get(@access, @user.id, MapSet.new())}
            access_all={@user.access_all_apps}
          />
        </.adm_section>

        <.adm_section id="user-account" title={dgettext("auth", "Password & account")}>
          <%!-- The reset field is only rendered on request: password managers fill visible new-password fields
               on their own, and saving the form would then silently replace the password. --%>
          <p :if={own_account?(@current_actor, @user)} class="muted mt-0" id="user-own-password">
            {dgettext("auth", "You change your own password with your current password under")}
            <.link navigate={~p"/security"}>{dgettext("auth", "Security")}</.link>.
          </p>
          <div
            :if={not own_account?(@current_actor, @user) and not @password_reset_open}
            class="admRowActions"
          >
            <button
              type="button"
              class="button secondary"
              phx-click="open_password_reset"
              id="user-password-reset-open"
            >
              {dgettext("auth", "Reset password")}
            </button>
          </div>
          <.field
            :if={not own_account?(@current_actor, @user) and @password_reset_open}
            label={dgettext("auth", "Set new password")}
            hint={dgettext("auth", "Leave empty to keep the password. At least 10 characters.")}
            error={dgettext("auth", "At least %{count} characters.", count: 10)}
          >
            <input
              type="password"
              name="newPassword"
              id={"user-new-password-#{@form_nonce}"}
              minlength="10"
              autocomplete="new-password"
              phx-mounted={JS.focus()}
            />
          </.field>
          <.check_field
            name="enabled"
            label={dgettext("auth", "Account enabled")}
            description={
              if @user.role == "admin" and @user.enabled and @active_admins <= 1,
                do: dgettext("auth", "The last active admin cannot be disabled or demoted."),
                else: dgettext("auth", "Disabled users can no longer sign in.")
            }
            checked={@user.enabled}
          />
          <.step_up_fields
            actor={@current_actor}
            locale={@locale}
            active={@step_up_active}
            hint={
              dgettext(
                "auth",
                "Only needed when changing the role, email address or password. Then valid for 10 minutes in this session."
              )
            }
          />
        </.adm_section>

        <div class="admSaveBar">
          <button class="button" type="submit">{dgettext("auth", "Save changes")}</button>
        </div>
      </form>

      <.adm_section id="user-telegram" title="Telegram">
        <form class="admForm" phx-submit="telegram_link" id={"telegram-form-#{@user.id}"}>
          <input type="hidden" name="userId" value={@user.id} />
          <.field
            label={dgettext("auth", "Telegram user ID")}
            hint={
              dgettext(
                "auth",
                "For personal Telegram notifications and bot actions. The bot shows the ID via /chatid."
              )
            }
            error={dgettext("auth", "Digits only.")}
          >
            <input
              name="telegramUserId"
              inputmode="numeric"
              pattern="[0-9]+"
              value={@user.telegram_user_id || ""}
              placeholder="123456789"
              autocomplete="off"
            />
          </.field>
          <div class="admRowActions">
            <button class="button secondary" type="submit">{dgettext("auth", "Save Telegram ID")}</button>
          </div>
        </form>
        <form
          :if={@user.telegram_user_id}
          phx-submit="telegram_link"
          class="admRowActions"
          id={"telegram-unlink-#{@user.id}"}
        >
          <input type="hidden" name="userId" value={@user.id} />
          <input type="hidden" name="telegramUserId" value="" />
          <button
            type="submit"
            class="button danger"
            data-confirm={dgettext("auth", "Remove the Telegram link for “%{name}”?", name: @user.display_name)}
          >
            {dgettext("auth", "Remove Telegram link")}
          </button>
        </form>
      </.adm_section>
    </Layouts.settings>
    """
  end

  def render(assigns) do
    assigns = assign(assigns, :roles, roles())

    ~H"""
    <Layouts.settings
      flash={@flash}
      current_actor={@current_actor}
      nav_counts={@nav_counts}
      current_path={@current_path}
      locale={@locale}
      theme={@theme}
      title={dgettext("auth", "Users & access")}
      description={dgettext("auth", "Control who uses MetriOwl, which role they have and which apps they can access.")}
    >
      <:actions><a class="button" href="#new-user">{dgettext("auth", "Add user")}</a></:actions>

      <.section
        title={dgettext("auth", "What can each role do?")}
        description={
          dgettext("auth", "Every user has exactly one role. Editors and viewers only see the apps assigned to them.")
        }
        class="admSection admCollapsible"
      >
        <:status>
          <.status_pill tone="info">{dgettext("auth", "%{count} active admins", count: @active_admins)}</.status_pill>
        </:status>
        <div class="admSectionBody">
          <div class="admRoles">
            <div :for={role <- ["admin", "editor", "viewer"]} class="admRole">
              <strong>{@roles[role].label}</strong>
              <ul>
                <li :for={point <- @roles[role].points}>{point}</li>
              </ul>
            </div>
          </div>
        </div>
      </.section>

      <.adm_section
        id="users"
        flush
        title={dgettext("auth", "Users")}
        description={dgettext("auth", "Open a user to edit them.")}
      >
        <:status>
          <.status_pill tone="info">
            {if length(@rows) == 1,
              do: dgettext("auth", "1 user"),
              else: dgettext("auth", "%{count} users", count: length(@rows))}
          </.status_pill>
        </:status>
        <div :if={@rows != []} class="admList">
          <.user_row
            :for={user <- @rows}
            user={user}
            access={@access}
            roles={@roles}
            current_actor={@current_actor}
            locale={@locale}
          />
        </div>
        <.empty_state
          :if={@rows == []}
          title={dgettext("auth", "No users yet")}
          text={dgettext("auth", "Create the first user below.")}
        />
      </.adm_section>

      <form phx-submit="create" id="new-user">
        <.adm_section
          id="new-user-section"
          title={dgettext("auth", "Add user")}
          description={
            dgettext(
              "auth",
              "MetriOwl does not send invitation emails. Set an initial password and share it through a secure channel; the person then signs in with their email address."
            )
          }
        >
          <div class="admGrid2">
            <.field label={dgettext("auth", "Display name")} error={dgettext("auth", "Please enter a name.")}>
              <input
                name="displayName"
                required
                maxlength="100"
                placeholder={dgettext("auth", "Jane Doe")}
                autocomplete="off"
              />
            </.field>
            <.field
              label={dgettext("auth", "Email address (sign-in)")}
              hint={dgettext("auth", "Can only be used once on this server.")}
              error={dgettext("auth", "Please enter a valid email address.")}
            >
              <input type="email" name="email" required maxlength="254" placeholder="name@example.com" autocomplete="off" />
            </.field>
            <.field
              label={dgettext("auth", "Initial password")}
              hint={dgettext("auth", "At least 10 characters.")}
              error={dgettext("auth", "At least %{count} characters.", count: 10)}
            >
              <input type="password" name="password" required minlength="10" autocomplete="new-password" />
            </.field>
            <.field
              label={dgettext("auth", "Telegram user ID")}
              optional={dgettext("auth", "optional")}
              error={dgettext("auth", "Digits only.")}
            >
              <input name="telegramUserId" inputmode="numeric" pattern="[0-9]+" placeholder="123456789" autocomplete="off" />
            </.field>
          </div>
          <.role_choice roles={@roles} default="editor" legend={dgettext("auth", "Role")} />
          <.app_access apps={@apps} />
          <.step_up_fields
            actor={@current_actor}
            locale={@locale}
            active={@step_up_active}
            hint={dgettext("auth", "Only needed when creating an admin. Then valid for 10 minutes in this session.")}
          />
          <:footer>
            <span class="admFootNote">{dgettext("auth", "The user can sign in immediately.")}</span>
            <button class="button" type="submit">{dgettext("auth", "Create user")}</button>
          </:footer>
        </.adm_section>
      </form>
    </Layouts.settings>
    """
  end
end
