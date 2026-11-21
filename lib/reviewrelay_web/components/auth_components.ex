defmodule ReviewRelayWeb.AuthComponents do
  @moduledoc """
  Sections shared by `/security` and `/server/security` (`src/app/security/page.tsx`,
  `src/app/server/security/page.tsx`): password change, sessions, TOTP enrollment and the passkey list.
  Forms that change the session cookie post to `ReviewRelayWeb.SecurityController`; removing a passkey is a LiveView
  event (`delete_passkey`).
  """
  use Phoenix.Component
  use Gettext, backend: ReviewRelayWeb.Gettext

  import ReviewRelayWeb.CoreComponents
  import ReviewRelayWeb.SecurityComponents, only: [passkey_register: 1]

  attr :email, :string, default: ""
  attr :min, :integer, required: true

  def password_section(assigns) do
    ~H"""
    <form action="/api/security/password" method="post">
      <.adm_section
        id="password"
        title={dgettext("auth", "Change password")}
        description={dgettext("auth", "After the change, all other sessions are signed out. This session stays signed in.")}
      >
        <input type="email" name="username" autocomplete="username" value={@email} readonly hidden />
        <.field label={dgettext("auth", "Current password")} error={dgettext("auth", "Please enter your current password.")}>
          <input type="password" name="currentPassword" autocomplete="current-password" maxlength="1024" required />
        </.field>
        <div class="admGrid2">
          <.field
            label={dgettext("auth", "New password")}
            error={dgettext("auth", "At least %{count} characters.", count: @min)}
          >
            <input
              type="password"
              name="newPassword"
              autocomplete="new-password"
              minlength={@min}
              maxlength="1024"
              required
            />
          </.field>
          <.field
            label={dgettext("auth", "Repeat new password")}
            error={dgettext("auth", "At least %{count} characters.", count: @min)}
          >
            <input
              type="password"
              name="confirmPassword"
              autocomplete="new-password"
              minlength={@min}
              maxlength="1024"
              required
            />
          </.field>
        </div>
        <:footer>
          <span class="admFootNote">{dgettext("auth", "At least %{count} characters.", count: @min)}</span>
          <button class="button" type="submit">{dgettext("auth", "Change password")}</button>
        </:footer>
      </.adm_section>
    </form>
    """
  end

  def sessions_section(assigns) do
    ~H"""
    <form action="/api/security/sessions" method="post">
      <.adm_section
        id="sessions"
        title={dgettext("auth", "Sessions")}
        description={
          dgettext(
            "auth",
            "End sign-ins on other devices, e.g. after losing a laptop or signing in on someone else's computer."
          )
        }
      >
        <p class="fieldHint">
          {dgettext("auth", "Signing out takes effect immediately on the server; copied session cookies become invalid.")}
        </p>
        <:footer>
          <button
            type="submit"
            class="button secondary"
            name="action"
            value="all"
            data-confirm={dgettext("auth", "Really sign out on all devices, including this one?")}
          >
            {dgettext("auth", "Sign out everywhere")}
          </button>
          <button
            type="submit"
            class="button"
            name="action"
            value="others"
            data-confirm={dgettext("auth", "End all other sessions? This session stays signed in.")}
          >
            {dgettext("auth", "Sign out all other devices")}
          </button>
        </:footer>
      </.adm_section>
    </form>
    """
  end

  attr :enabled, :boolean, required: true
  attr :pending, :map, default: nil
  attr :scope, :string, default: "tenant"

  def totp_section(assigns) do
    ~H"""
    <.adm_section
      id="totp"
      title={dgettext("auth", "Two-factor authentication")}
      description={
        if @scope == "server",
          do: dgettext("auth", "Strongly recommended for the server administrator account."),
          else: dgettext("auth", "Sign-in additionally asks for a code from an authenticator app.")
      }
    >
      <:action>
        <.status_pill :if={@enabled} tone="good">{dgettext("auth", "Enabled")}</.status_pill>
        <.status_pill :if={!@enabled && @pending} tone="warn">{dgettext("auth", "Setup in progress")}</.status_pill>
        <.status_pill :if={!@enabled && !@pending} tone={if @scope == "server", do: "warn", else: "neutral"}>
          {dgettext("auth", "Not enabled")}
        </.status_pill>
      </:action>

      <form :if={!@enabled && !@pending} action="/api/security/totp" method="post" class="admForm">
        <input type="hidden" name="action" value="start" />
        <.field
          label={dgettext("auth", "Current password")}
          hint={if @scope == "server", do: nil, else: dgettext("auth", "To confirm it's you.")}
          error={dgettext("auth", "Please enter your password.")}
        >
          <input type="password" name="password" autocomplete="current-password" required />
        </.field>
        <div class="admRowActions"><button class="button" type="submit">{dgettext("auth", "Set up 2FA")}</button></div>
      </form>

      <ol :if={@pending} class="admSteps">
        <li>
          <strong>{dgettext("auth", "Connect your authenticator app")}</strong>
          <p class="fieldHint">
            {if @scope == "server",
              do: dgettext("auth", "Add a new account in your authenticator app with this key:"),
              else:
                dgettext(
                  "auth",
                  "Add a new account in your app (e.g. 1Password, Authy, Google Authenticator) and enter this key:"
                )}
          </p>
          <code class="admSecretCode">{@pending.secret}</code>
          <details class="admTech admLegacy">
            <summary>{dgettext("auth", "Show setup URI")}</summary>
            <pre>{@pending.uri}</pre>
          </details>
        </li>
        <li>
          <strong>{dgettext("auth", "Store recovery codes safely")}</strong>
          <p class="fieldHint">
            {if @scope == "server",
              do: dgettext("auth", "Each code works exactly once. They are only shown now."),
              else: dgettext("auth", "Each code works exactly once if you lose access to the app. They are only shown now.")}
          </p>
          <pre class="admCodes">{Enum.join(@pending.recovery_codes, "\n")}</pre>
        </li>
        <li>
          <strong>{dgettext("auth", "Confirm code")}</strong>
          <form action="/api/security/totp" method="post" class="admInlineForm">
            <input type="hidden" name="action" value="confirm" />
            <.field
              label={dgettext("auth", "6-digit code from the app")}
              error={dgettext("auth", "Please enter the 6-digit code.")}
            >
              <input
                name="code"
                inputmode="numeric"
                autocomplete="one-time-code"
                pattern="[0-9]{6}"
                maxlength="6"
                placeholder="123456"
                required
                class="admMono"
              />
            </.field>
            <button class="button" type="submit">{dgettext("auth", "Activate")}</button>
          </form>
        </li>
      </ol>

      <form :if={@enabled && @scope != "server"} action="/api/security/totp" method="post" class="admForm">
        <input type="hidden" name="action" value="disable" />
        <p class="fieldHint">
          {dgettext("auth", "To disable, confirm with your password. Afterwards your password alone is enough to sign in.")}
        </p>
        <div class="admInlineForm">
          <.field label={dgettext("auth", "Current password")} error={dgettext("auth", "Please enter your password.")}>
            <input type="password" name="password" autocomplete="current-password" required />
          </.field>
          <button
            type="submit"
            class="button danger"
            data-confirm={dgettext("auth", "Really disable two-factor authentication?")}
          >
            {dgettext("auth", "Disable 2FA")}
          </button>
        </div>
      </form>

      <form :if={@enabled && @scope == "server"} action="/api/security/totp" method="post" class="admInlineForm">
        <input type="hidden" name="action" value="disable" />
        <.field label={dgettext("auth", "Current password")} error={dgettext("auth", "Please enter your password.")}>
          <input type="password" name="password" autocomplete="current-password" required />
        </.field>
        <button
          type="submit"
          class="button danger"
          data-confirm={dgettext("auth", "Really disable two-factor authentication for the server administrator?")}
        >
          {dgettext("auth", "Disable 2FA")}
        </button>
      </form>
    </.adm_section>
    """
  end

  attr :passkeys, :list, required: true
  attr :scope, :string, default: "tenant"
  attr :locale, :string, default: "de"

  def passkeys_section(assigns) do
    ~H"""
    <.adm_section
      id="passkeys"
      flush
      title="Passkeys"
      description={
        if @scope == "server",
          do: dgettext("auth", "Sign in as server administrator with a passkey."),
          else: dgettext("auth", "Sign in with Touch ID, Face ID, Windows Hello or a security key.")
      }
    >
      <:status>
        <.status_pill tone={if @passkeys != [], do: "good", else: "neutral"}>
          {if length(@passkeys) == 1,
            do: dgettext("auth", "1 passkey"),
            else: dgettext("auth", "%{count} passkeys", count: length(@passkeys))}
        </.status_pill>
      </:status>
      <div :if={@passkeys != []} class="admList">
        <details :for={passkey <- @passkeys} class="admDisclosure" id={"passkey-#{passkey.id}"}>
          <summary>
            <span class="admRowMain">
              <span class="admRowTitle">{passkey.device_name || default_name(@scope)}</span>
              <span class="admRowMeta">
                {dgettext("auth", "Added")} {ReviewRelayWeb.Format.date_time(passkey.created_at, @locale)}{if passkey.last_used_at,
                  do:
                    " · #{dgettext("auth", "Last used")} #{ReviewRelayWeb.Format.date_time(passkey.last_used_at, @locale)}",
                  else: " · #{dgettext("auth", "Never used")}"}
              </span>
            </span>
            <span class="admSummaryEnd">
              <span class="fieldHint">{dgettext("auth", "Remove")}</span><span class="admChevron" aria-hidden="true"></span>
            </span>
          </summary>
          <form phx-submit="delete_passkey" class="admDisclosureBody">
            <input type="hidden" name="passkeyId" value={passkey.id} />
            <p class="fieldHint">{dgettext("auth", "Confirm with your password or a 2FA/recovery code.")}</p>
            <div class="admGrid2">
              <.field label={dgettext("auth", "Current password")}>
                <input type="password" name="password" autocomplete="current-password" />
              </.field>
              <.field label={dgettext("auth", "… or 2FA/recovery code")}>
                <input name="code" autocomplete="one-time-code" autocapitalize="characters" spellcheck="false" />
              </.field>
            </div>
            <div class="admRowActions">
              <button
                type="submit"
                class="button danger"
                data-confirm={
                  if @scope == "server",
                    do: dgettext("auth", "Remove this server passkey?"),
                    else: dgettext("auth", "Remove this passkey?")
                }
              >
                {dgettext("auth", "Remove passkey")}
              </button>
            </div>
          </form>
        </details>
      </div>
      <.empty_state
        :if={@passkeys == []}
        title={dgettext("auth", "No passkey yet")}
        text={if @scope == "server", do: nil, else: dgettext("auth", "Add your first passkey below.")}
      />
      <div class="admDisclosureBody">
        <h3 class="admSubhead">{dgettext("auth", "Add passkey")}</h3>
        <.passkey_register id={"passkey-register-#{@scope}"} scope={@scope} />
      </div>
    </.adm_section>
    """
  end

  defp default_name("server"), do: dgettext("auth", "Server passkey")
  defp default_name(_), do: "Passkey"

  @doc """
  Connected AI apps (OAuth connections of the MCP endpoint, `ReviewRelay.Auth.OAuth`) with a disconnect action.
  `owners` (user id → name) adds the owner of each connection (admin view of the whole tenant).
  """
  attr :id, :string, default: "connected-apps"
  attr :apps, :list, required: true
  attr :owners, :map, default: nil
  attr :locale, :string, default: "de"
  attr :title, :string, default: nil
  attr :description, :string, default: nil
  attr :empty_text, :string, default: nil

  def connected_apps_section(assigns) do
    ~H"""
    <.adm_section
      id={@id}
      flush
      title={@title || dgettext("auth", "Connected apps")}
      description={
        @description ||
          dgettext("auth", "AI apps such as Claude or ChatGPT that read ReviewRelay with your account (MCP).")
      }
    >
      <:status>
        <.status_pill tone={if @apps != [], do: "good", else: "neutral"}>
          {if length(@apps) == 1,
            do: dgettext("auth", "1 app"),
            else: dgettext("auth", "%{count} apps", count: length(@apps))}
        </.status_pill>
      </:status>
      <div :if={@apps != []} class="admList">
        <details :for={app <- @apps} class="admDisclosure" id={"#{@id}-#{app.id}"}>
          <summary>
            <span class="admRowMain">
              <span class="admRowTitle">{app.client_name || app.redirect_host}</span>
              <span class="admRowMeta">
                {connected_meta(app, @owners, @locale)}
              </span>
            </span>
            <span class="admSummaryEnd">
              <span class="fieldHint">{dgettext("auth", "Disconnect")}</span><span class="admChevron" aria-hidden="true"></span>
            </span>
          </summary>
          <form phx-submit="oauth_disconnect" class="admDisclosureBody">
            <input type="hidden" name="grantId" value={app.id} />
            <p class="fieldHint">
              {dgettext("auth", "Permissions")}: {Enum.join(app.api_scopes, ", ")} · {dgettext("auth", "Answer goes to")} {app.redirect_host}
            </p>
            <div class="admRowActions">
              <button
                type="submit"
                class="button danger"
                data-confirm={dgettext("auth", "Disconnect this app? It loses access at once.")}
              >
                {dgettext("auth", "Disconnect app")}
              </button>
            </div>
          </form>
        </details>
      </div>
      <.empty_state
        :if={@apps == []}
        title={dgettext("auth", "No connected apps")}
        text={@empty_text || dgettext("auth", "Connect Claude or ChatGPT as a custom connector with the MCP address.")}
      />
    </.adm_section>
    """
  end

  defp connected_meta(app, owners, locale) do
    owner = if owners, do: [Map.get(owners, app.user_id, "—")], else: []
    connected = dgettext("auth", "Connected") <> " " <> ReviewRelayWeb.Format.date_time(app.created_at, locale)

    used =
      if app.last_used_at,
        do: dgettext("auth", "Last used") <> " " <> ReviewRelayWeb.Format.date_time(app.last_used_at, locale),
        else: dgettext("auth", "Never used")

    Enum.join(owner ++ [connected, used], " · ")
  end
end
