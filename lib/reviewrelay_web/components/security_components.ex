defmodule ReviewRelayWeb.SecurityComponents do
  @moduledoc """
  Security UI pieces shared across pages (owner: Auth).

    * `step_up_fields/1` – inline password / 2FA fields of StepUpFields.tsx (`stepUpPassword` / `stepUpCode`);
      renders nothing while the actor's step-up window is active. `variant="plain"` matches label-wrapped grid
      forms.
    * `passkey_login/1`, `passkey_register/1` – the forms of PasskeyLogin.tsx / ServerPasskeyLogin.tsx /
      PasskeyRegister.tsx, driven by the `PasskeyLogin` / `PasskeyRegister` hooks in `assets/js/hooks/auth.js`.
    * `login_brand/1`, `login_error/1` – shared pieces of the sign-in pages.
  """
  use Phoenix.Component
  use Gettext, backend: ReviewRelayWeb.Gettext

  attr :actor, :any, required: true
  attr :locale, :string, default: "de"
  attr :variant, :string, default: "adm"
  attr :hint, :string, default: nil
  attr :active, :any, default: nil, doc: "precomputed window state (avoids one lookup per form)"
  attr :key, :any, default: nil, doc: "changes after a successful action, so the fields are rendered empty again"

  def step_up_fields(assigns) do
    active = if is_boolean(assigns.active), do: assigns.active, else: ReviewRelay.Auth.StepUp.active?(assigns.actor)

    assigns =
      assigns
      |> assign(:active, active)
      |> assign(:username, login_name(assigns.actor))
      |> assign(:note, assigns.hint || dgettext("auth", "Then valid for 10 minutes in this session."))

    ~H"""
    <%= if !@active do %>
      <fieldset :if={@variant == "plain"} id={@key && "step-up-#{@key}"} class="spanAll stepUpFields">
        <legend>{dgettext("auth", "Confirm with your password or 2FA code")}</legend>
        <input type="text" autocomplete="username" value={@username} hidden readonly />
        <label>
          {dgettext("auth", "Current password")}<input
            type="password"
            name="stepUpPassword"
            autocomplete="current-password"
            maxlength="1024"
          />
        </label>
        <label>
          {dgettext("auth", "… or 2FA code")}<input
            name="stepUpCode"
            autocomplete="one-time-code"
            inputmode="text"
            autocapitalize="characters"
            spellcheck="false"
            maxlength="128"
          />
        </label>
        <small class="muted">{@note}</small>
      </fieldset>
      <fieldset :if={@variant != "plain"} id={@key && "step-up-#{@key}"} class="admFieldset stepUpFields">
        <legend>{dgettext("auth", "Confirm with your password or 2FA code")}</legend>
        <input type="text" autocomplete="username" value={@username} hidden readonly />
        <div class="admGrid2">
          <label class="admField">
            <span class="admLabel">{dgettext("auth", "Current password")}</span>
            <input type="password" name="stepUpPassword" autocomplete="current-password" maxlength="1024" />
          </label>
          <label class="admField">
            <span class="admLabel">{dgettext("auth", "… or 2FA code")}</span>
            <input
              name="stepUpCode"
              autocomplete="one-time-code"
              inputmode="text"
              autocapitalize="characters"
              spellcheck="false"
              maxlength="128"
            />
          </label>
        </div>
        <small class="fieldHint admHint">{@note}</small>
      </fieldset>
    <% end %>
    """
  end

  @doc "Passkey sign-in form (tenant: `/api/auth/passkey`, server: `/api/auth/server-passkey`)."
  attr :id, :string, required: true
  attr :scope, :string, default: "tenant"

  def passkey_login(assigns) do
    assigns =
      assign(assigns,
        endpoint: if(assigns.scope == "server", do: "/api/auth/server-passkey", else: "/api/auth/passkey"),
        fallback: if(assigns.scope == "server", do: "/server/tenants", else: "/")
      )

    ~H"""
    <form
      id={@id}
      class="stack"
      phx-hook="PasskeyLogin"
      phx-update="ignore"
      data-endpoint={@endpoint}
      data-redirect={@fallback}
      data-msg-email={
        if @scope == "server",
          do: dgettext("auth", "Please enter the server admin email address."),
          else: dgettext("auth", "Email address is required.")
      }
      data-msg-unsupported={dgettext("auth", "This browser does not support passkeys.")}
      data-msg-unavailable={
        if @scope == "server",
          do: dgettext("auth", "Passkey sign-in is unavailable right now."),
          else: dgettext("auth", "Passkey sign-in is unavailable.")
      }
      data-msg-failed={dgettext("auth", "Passkey sign-in failed.")}
      data-msg-cancelled={dgettext("auth", "Sign-in was cancelled or timed out.")}
      data-msg-busy={dgettext("auth", "Checking passkey …")}
    >
      <label>
        {dgettext("auth", "Email address")}<input
          type="email"
          name="email"
          required
          autocapitalize="none"
          autocorrect="off"
          spellcheck="false"
          inputmode="email"
          autocomplete="username webauthn"
        />
      </label>
      <button type="submit" class="button secondary fullWidth" data-label={dgettext("auth", "Continue with passkey")}>
        {dgettext("auth", "Continue with passkey")}
      </button>
      <div class="notice bad" role="alert" data-error hidden></div>
    </form>
    """
  end

  @doc "Passkey registration form (step-up with password or code)."
  attr :id, :string, required: true
  attr :scope, :string, default: "tenant"

  def passkey_register(assigns) do
    assigns =
      assign(assigns,
        base:
          if(assigns.scope == "server",
            do: "/api/server/security/passkeys/register",
            else: "/api/security/passkeys/register"
          )
      )

    ~H"""
    <form
      id={@id}
      class="admForm"
      phx-hook="PasskeyRegister"
      phx-update="ignore"
      data-base={@base}
      data-msg-unsupported={dgettext("auth", "This browser does not support passkeys.")}
      data-msg-confirm={dgettext("auth", "Please confirm with your password or a 2FA/recovery code.")}
      data-msg-options={dgettext("auth", "Could not create passkey options.")}
      data-msg-verify={dgettext("auth", "The passkey could not be verified.")}
      data-msg-cancelled={dgettext("auth", "The request was cancelled or timed out.")}
      data-msg-added={dgettext("auth", "Passkey added.")}
      data-msg-busy={dgettext("auth", "Setting up passkey …")}
    >
      <label class="admField">
        <span class="admLabel">
          {dgettext("auth", "Name")}<span class="fieldOptional admOptional">{dgettext("auth", "optional")}</span>
        </span>
        <input
          name="deviceName"
          maxlength="120"
          placeholder={dgettext("auth", "e.g. MacBook Touch ID")}
          autocomplete="off"
        />
      </label>
      <fieldset class="admFieldset">
        <legend>{dgettext("auth", "Confirm with password or 2FA code")}</legend>
        <div class="admGrid2">
          <label class="admField">
            <span class="admLabel">{dgettext("auth", "Current password")}</span>
            <input type="password" name="password" autocomplete="current-password" />
          </label>
          <label class="admField">
            <span class="admLabel">{dgettext("auth", "… or 2FA/recovery code")}</span>
            <input
              name="code"
              autocomplete="one-time-code"
              inputmode="text"
              autocapitalize="characters"
              spellcheck="false"
              placeholder="123456"
            />
          </label>
        </div>
      </fieldset>
      <div class="admRowActions">
        <button type="submit" class="button" data-label={dgettext("auth", "Add passkey")}>
          {dgettext("auth", "Add passkey")}
        </button>
      </div>
      <div class="notice bad" role="alert" data-error hidden>
        <strong>{dgettext("auth", "Passkey not added")}</strong>
        <p data-error-text></p>
      </div>
      <div class="notice good" role="status" data-success hidden></div>
    </form>
    """
  end

  attr :subtitle, :string, default: "self-hosted"

  def login_brand(assigns) do
    ~H"""
    <div class="loginBrand brand">
      <div class="brandMark"><img src="/icon.svg" alt="" width="40" height="40" aria-hidden="true" /></div>
      <div><strong>ReviewRelay</strong><span>{@subtitle}</span></div>
    </div>
    """
  end

  @doc "Inline error of the sign-in pages (flash error with optional detail)."
  attr :flash, :map, required: true

  def login_error(assigns) do
    assigns = assign(assigns, :error, Phoenix.Flash.get(assigns.flash, :error))

    ~H"""
    <div :if={@error} class="notice bad loginError" role="alert">
      <strong>{message(@error)}</strong>
      <p :if={detail(@error)}>{detail(@error)}</p>
    </div>
    """
  end

  # Password managers (and Chrome) expect an account field next to a password field; the step-up form has none.
  defp login_name(%{user: %{} = user}), do: Map.get(user, :email) || Map.get(user, :username)
  defp login_name(_actor), do: nil

  defp message(%{message: message}), do: message
  defp message(message), do: message
  defp detail(%{detail: detail}), do: detail
  defp detail(_), do: nil
end
