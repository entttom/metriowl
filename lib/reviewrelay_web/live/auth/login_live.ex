defmodule ReviewRelayWeb.AuthLive.Login do
  @moduledoc """
  Tenant sign-in page (`src/app/login/page.tsx`): email + password posts to `/api/auth/login`, passkey sign-in via
  the `PasskeyLogin` hook, SSO via GET `/api/auth/oidc/start`. Signed-in visitors are sent to their start page.
  """
  use ReviewRelayWeb, :live_view

  import ReviewRelayWeb.SecurityComponents

  @impl true
  def mount(_params, _session, socket) do
    case ReviewRelayWeb.AuthLive.Redirects.signed_in_target(socket) do
      nil -> {:ok, assign(socket, :page_title, dgettext("auth", "Sign in"))}
      path -> {:ok, redirect(socket, to: path)}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="loginWrap">
      <main class="loginFrame" id="main-content">
        <section class="loginWelcome" aria-labelledby="login-welcome-title">
          <.login_brand />
          <div class="loginWelcomeCopy">
            <span class="loginEyebrow">{dgettext("auth", "Review workspace")}</span>
            <h1 id="login-welcome-title">{dgettext("auth", "Reviews, approvals and feedback in one place.")}</h1>
            <p>
              {dgettext(
                "auth",
                "Prioritize incoming reviews, coordinate responses with your team and keep pending work visible."
              )}
            </p>
          </div>
          <div class="loginHighlights" aria-label={dgettext("auth", "ReviewRelay workflow")}>
            <div class="loginHighlight">
              <span>1</span>
              <div>
                <strong>{dgettext("auth", "Prioritize")}</strong><small>{dgettext("auth", "Spot new reviews and SLA risks")}</small>
              </div>
            </div>
            <div class="loginHighlight">
              <span>2</span>
              <div>
                <strong>{dgettext("auth", "Collaborate")}</strong><small>{dgettext(
                  "auth",
                  "Work on drafts and approvals together"
                )}</small>
              </div>
            </div>
            <div class="loginHighlight">
              <span>3</span>
              <div>
                <strong>{dgettext("auth", "Respond")}</strong><small>{dgettext(
                  "auth",
                  "Manage published responses transparently"
                )}</small>
              </div>
            </div>
          </div>
        </section>

        <section class="loginCard" aria-labelledby="login-title">
          <div class="loginIntro">
            <h2 id="login-title">{dgettext("auth", "Sign in")}</h2>
            <p>{dgettext("auth", "Sign in with your email address. ReviewRelay finds your workspace automatically.")}</p>
          </div>
          <.login_error flash={@flash} />

          <section class="card authPrimary">
            <form action="/api/auth/login" method="post" class="stack">
              <label>
                {dgettext("auth", "Email address")}<input
                  type="email"
                  name="email"
                  autocomplete="username"
                  autocapitalize="none"
                  autocorrect="off"
                  spellcheck="false"
                  inputmode="email"
                  maxlength="254"
                  required
                  autofocus
                />
              </label>
              <label>
                {dgettext("auth", "Password")}<input
                  type="password"
                  name="password"
                  required
                  autocomplete="current-password"
                  maxlength="1024"
                /><small class="fieldHint">{dgettext(
                  "auth",
                  "Forgot your password? An administrator of your workspace can reset it."
                )}</small>
              </label>
              <button type="submit" class="button fullWidth">{dgettext("auth", "Sign in")}</button>
            </form>
          </section>

          <div class="authDivider"><span>{dgettext("auth", "or")}</span></div>
          <div class="authOptions">
            <details class="authOption">
              <summary>{dgettext("auth", "Sign in with passkey")}</summary>
              <div class="authOptionBody"><.passkey_login id="passkey-login" /></div>
            </details>
            <details class="authOption">
              <summary>{dgettext("auth", "Sign in with single sign-on (SSO)")}</summary>
              <div class="authOptionBody">
                <form action="/api/auth/oidc/start" method="get" class="stack">
                  <p class="fieldHint">
                    {dgettext(
                      "auth",
                      "For workspaces with an identity provider configured. You will be redirected to your provider."
                    )}
                  </p>
                  <label>
                    {dgettext("auth", "Work email address")}<input
                      type="email"
                      name="email"
                      required
                      autocapitalize="none"
                      autocorrect="off"
                      spellcheck="false"
                      inputmode="email"
                      autocomplete="email"
                    />
                  </label>
                  <button class="button secondary fullWidth" type="submit">{dgettext("auth", "Sign in with SSO")}</button>
                </form>
              </div>
            </details>
          </div>

          <div class="authFooter">
            <.link class="authBackLink" href="/server/login">{dgettext("auth", "Server administration")}</.link>
          </div>
          <div class="loginPreferences">
            <ReviewRelayWeb.Nav.preferences id="login-prefs" variant="select" locale={@locale} theme={@theme} />
          </div>
        </section>
      </main>
    </div>
    <div id="flash-group" aria-live="polite"><.flash kind={:info} flash={@flash} locale={@locale} /></div>
    """
  end
end
