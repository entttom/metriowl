defmodule ReviewRelayWeb.ServerAuthLive.Login do
  @moduledoc """
  Server-administrator sign-in (`src/app/server/login/page.tsx`): posts to `/api/auth/server/login`, passkey via
  the `PasskeyLogin` hook against `/api/auth/server-passkey`.
  """
  use ReviewRelayWeb, :live_view

  import ReviewRelayWeb.SecurityComponents

  @impl true
  def mount(_params, _session, socket) do
    case ReviewRelayWeb.AuthLive.Redirects.signed_in_target(socket) do
      nil -> {:ok, assign(socket, :page_title, dgettext("auth", "Server administration"))}
      path -> {:ok, redirect(socket, to: path)}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="loginWrap">
      <main class="loginCard" id="main-content">
        <.login_brand subtitle={dgettext("auth", "Server administration")} />
        <div class="loginIntro">
          <h1>{dgettext("auth", "Sign in as server administrator")}</h1>
          <p>{dgettext("auth", "This area is reserved for administration of the ReviewRelay installation.")}</p>
        </div>
        <.login_error flash={@flash} />
        <section class="card authPrimary">
          <form action="/api/auth/server/login" method="post" class="stack">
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
              />
            </label>
            <button type="submit" class="button fullWidth">{dgettext("auth", "Open server administration")}</button>
          </form>
        </section>
        <div class="authDivider"><span>{dgettext("auth", "or")}</span></div>
        <div class="authOptions">
          <details class="authOption">
            <summary>{dgettext("auth", "Sign in with passkey")}</summary>
            <div class="authOptionBody"><.passkey_login id="server-passkey-login" scope="server" /></div>
          </details>
        </div>
        <div class="authFooter">
          <.link class="authBackLink" href="/login">{dgettext("auth", "Back to user sign-in")}</.link>
        </div>
      </main>
    </div>
    <div id="flash-group" aria-live="polite"><.flash kind={:info} flash={@flash} locale={@locale} /></div>
    """
  end
end
