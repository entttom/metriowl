defmodule ReviewRelayWeb.AuthLive.LoginVerify do
  @moduledoc """
  Second sign-in step of tenant users (`src/app/login/verify/page.tsx`): TOTP or recovery code posts to
  `/api/auth/login/verify`. Without a valid pending login (session, 10 minutes, bound to the account version) the
  visitor goes back to `/login`.
  """
  use ReviewRelayWeb, :live_view

  import ReviewRelayWeb.SecurityComponents

  @impl true
  def mount(_params, session, socket) do
    case ReviewRelayWeb.AuthLive.Redirects.signed_in_target(socket) do
      nil ->
        case ReviewRelay.Auth.Tokens.pending_login(session[ReviewRelayWeb.AuthCookies.pending_key()]) do
          {:tenant, _, _} -> {:ok, assign(socket, :page_title, dgettext("auth", "Confirm sign-in"))}
          _ -> {:ok, redirect(socket, to: "/login")}
        end

      path ->
        {:ok, redirect(socket, to: path)}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="loginWrap">
      <main class="loginCard" id="main-content">
        <.login_brand />
        <div class="loginIntro">
          <h1>{dgettext("auth", "Confirm sign-in")}</h1>
          <p>{dgettext("auth", "Enter the code from your authenticator app or a recovery code.")}</p>
        </div>
        <.login_error flash={@flash} />
        <section class="card authPrimary">
          <form action="/api/auth/login/verify" method="post" class="stack">
            <label>
              {dgettext("auth", "Code")}<input
                name="mfaCode"
                class="authCodeInput"
                autocomplete="one-time-code"
                inputmode="text"
                autocapitalize="characters"
                autocorrect="off"
                spellcheck="false"
                maxlength="64"
                placeholder="123456"
                aria-describedby="mfa-hint"
                required
                autofocus
              /><small class="fieldHint" id="mfa-hint">{dgettext(
                "auth",
                "6-digit code from the app or one of your recovery codes."
              )}</small>
            </label>
            <button type="submit" class="button fullWidth">{dgettext("auth", "Confirm sign-in")}</button>
          </form>
        </section>
        <div class="authFooter">
          <.link class="authBackLink" href="/login">{dgettext("auth", "Use a different sign-in")}</.link>
        </div>
      </main>
    </div>
    """
  end
end
