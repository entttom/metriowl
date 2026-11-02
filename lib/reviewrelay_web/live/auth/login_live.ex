defmodule ReviewRelayWeb.AuthLive.Login do
  @moduledoc """
  Tenant sign-in page (`src/app/login/page.tsx`): email + password posts to `/api/auth/login`, passkey sign-in via
  the `PasskeyLogin` hook, SSO via GET `/api/auth/oidc/start`. Signed-in visitors are sent to their start page.

  Demo mode: the sign-in form comes first and the live demo is a folded option below it; only `/login?demo` (any
  value but `0`) puts the demo box above the form, for links that are meant to start a demo.
  """
  use ReviewRelayWeb, :live_view

  import ReviewRelayWeb.SecurityComponents

  @impl true
  def mount(params, _session, socket) do
    case ReviewRelayWeb.AuthLive.Redirects.signed_in_target(socket) do
      nil ->
        demo_mode = ReviewRelay.DemoMode.enabled?()

        {:ok,
         socket
         |> assign(:page_title, dgettext("auth", "Sign in"))
         |> assign(:demo_mode, demo_mode)
         |> assign(:demo_first, demo_mode and Map.has_key?(params, "demo") and params["demo"] != "0")}

      path ->
        {:ok, redirect(socket, to: path)}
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
          <section :if={@demo_first} class="card demoAccounts" id="demo-accounts" aria-labelledby="demo-accounts-title">
            <h3 id="demo-accounts-title">{dgettext("demo", "Live demo")}</h3>
            <.demo_body />
          </section>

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
            <details :if={@demo_mode and !@demo_first} class="authOption" id="demo-option">
              <summary>{dgettext("demo", "Try the live demo")}</summary>
              <div class="authOptionBody stack"><.demo_body /></div>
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

  # Demo mode only (`ReviewRelay.DemoMode`): "start your own demo" (a private sandbox, `ReviewRelay.DemoMode.Sandbox`)
  # and, folded, the shared demo accounts with one-click sign-in. The password is the public demo password
  # (DEMO_PASSWORD or the documented default) and is shown only in demo mode.
  defp demo_body(assigns) do
    assigns =
      assigns
      |> assign(:accounts, ReviewRelay.DemoMode.accounts())
      |> assign(:password, ReviewRelay.DemoSeed.password())

    ~H"""
    <p class="fieldHint">
      {dgettext(
        "demo",
        "Start your own workspace with sample data. Nobody else sees it; AI answers are simulated and nothing costs money."
      )}
    </p>
    <ReviewRelayWeb.DemoComponents.start_form id="login-demo-start" />
    <details class="authOption">
      <summary>{dgettext("auth", "Demo accounts")}</summary>
      <div class="authOptionBody stack">
        <p class="fieldHint">
          {dgettext(
            "auth",
            "This is a public demo with sample data. It is reset every night; emails, push, stores and AI are disabled."
          )}
        </p>
        <p class="fieldHint">
          {dgettext("auth", "Password for all demo accounts:")} <code class="demoPassword">{@password}</code>
        </p>
        <div class="demoAccountList">
          <form :for={{email, role} <- @accounts} action="/api/auth/login" method="post" class="demoAccount">
            <input type="hidden" name="email" value={email} />
            <input type="hidden" name="password" value={@password} />
            <span><strong>{role_label(role)}</strong><small>{email}</small></span>
            <button type="submit" class="button secondary">{dgettext("auth", "Sign in")}</button>
          </form>
        </div>
        <p class="fieldHint">
          {dgettext("auth", "Server administration:")} <code>{ReviewRelay.DemoMode.server_account()}</code>
          (<.link href="/server/login">/server/login</.link>)
        </p>
      </div>
    </details>
    """
  end

  defp role_label("admin"), do: dgettext("auth", "Admin")
  defp role_label("editor"), do: dgettext("auth", "Editor")
  defp role_label(_), do: dgettext("auth", "Viewer")
end
