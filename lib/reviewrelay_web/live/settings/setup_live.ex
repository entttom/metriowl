defmodule ReviewRelayWeb.SetupLive do
  @moduledoc """
  First-run setup page (port of `src/app/setup/page.tsx`). Only reachable while no server administrator exists;
  afterwards it redirects to `/server/login`. The form posts to `ReviewRelayWeb.SetupController` (`POST /setup`),
  which creates the account and sets the session cookie.
  """
  use ReviewRelayWeb, :live_view

  alias ReviewRelay.Settings.Setup

  @impl true
  def mount(_params, _session, socket) do
    if Setup.required?() do
      {:ok,
       assign(socket,
         page_title: dgettext("settings", "Set up server"),
         poll_interval: ReviewRelay.RuntimeConfig.poll_interval_seconds(),
         token_required: Setup.token_required?()
       )}
    else
      {:ok, redirect(socket, to: "/server/login")}
    end
  end

  @impl true
  def render(assigns) do
    assigns = assign(assigns, :error, flash_text(Phoenix.Flash.get(assigns.flash, :error)))

    ~H"""
    <div class="setupWrap">
      <main class="card setupCard" id="main-content" tabindex="-1">
        <div class="setupBrand brand">
          <div class="brandMark"><img src="/icon.svg" alt="" width="40" height="40" aria-hidden="true" /></div>
          <div><strong>ReviewRelay</strong><span>{dgettext("settings", "Server setup")}</span></div>
        </div>
        <div class="setupIntro">
          <h1>{dgettext("settings", "Set up server")}</h1>
          <p>{dgettext("settings", "Create the server administrator and configure the basic settings.")}</p>
        </div>
        <div :if={@error} class="notice bad loginError" role="alert">
          <strong>{@error.message}</strong>
          <p :if={@error.detail}>{@error.detail}</p>
        </div>

        <.form for={%{}} action="/setup" method="post" class="stack setupForm" id="setup-form">
          <label :if={@token_required}>
            {dgettext("settings", "Setup token")}
            <input name="setupToken" type="password" autocomplete="off" maxlength="512" required />
            <small class="fieldHint">
              {dgettext("settings", "The value of REVIEWRELAY_SETUP_TOKEN from the server configuration.")}
            </small>
          </label>
          <section class="formSection">
            <div class="formSectionHeader">
              <span class="stepNumber">1</span>
              <div>
                <h2>{dgettext("settings", "Server administrator")}</h2>
                <p>{dgettext("settings", "This account manages tenants and server settings.")}</p>
              </div>
            </div>
            <div class="stack">
              <label>
                {dgettext("settings", "Administrator language")}
                <select name="locale">
                  <option value="de" selected={@locale != "en"}>Deutsch</option>
                  <option value="en" selected={@locale == "en"}>English</option>
                </select>
              </label>
              <label>
                {dgettext("settings", "Display name")}
                <input
                  name="displayName"
                  value={dgettext("settings", "Server administrator")}
                  maxlength="100"
                  autocomplete="name"
                  required
                  autofocus
                />
              </label>
              <label>
                {dgettext("settings", "Email address")}
                <input
                  name="email"
                  type="email"
                  maxlength="254"
                  autocomplete="username"
                  autocapitalize="none"
                  spellcheck="false"
                  inputmode="email"
                  required
                />
                <small class="fieldHint">{dgettext("settings", "You use this to sign in to “Server administration”.")}</small>
              </label>
              <label>
                {dgettext("settings", "Password")}
                <input
                  name="password"
                  type="password"
                  minlength="12"
                  maxlength="1024"
                  autocomplete="new-password"
                  required
                />
                <small class="fieldHint">{dgettext("settings", "At least 12 characters.")}</small>
              </label>
              <label>
                {dgettext("settings", "Repeat password")}
                <input
                  name="passwordConfirm"
                  type="password"
                  minlength="12"
                  maxlength="1024"
                  autocomplete="new-password"
                  required
                />
              </label>
            </div>
          </section>

          <section class="formSection">
            <div class="formSectionHeader">
              <span class="stepNumber">2</span>
              <div>
                <h2>{dgettext("settings", "Polling interval")}</h2>
                <p>{dgettext("settings", "Controls how often ReviewRelay checks for new reviews.")}</p>
              </div>
            </div>
            <label>
              {dgettext("settings", "Interval in seconds")}
              <input
                name="pollIntervalSeconds"
                type="number"
                inputmode="numeric"
                min="60"
                max="86400"
                step="1"
                value={@poll_interval}
                required
              />
              <small class="fieldHint">
                {dgettext(
                  "settings",
                  "60 to 86,400 seconds. Default: 300 (5 minutes). Can be changed later under “Runtime”."
                )}
              </small>
            </label>
          </section>

          <button class="button fullWidth" type="submit">{dgettext("settings", "Complete setup")}</button>
        </.form>
      </main>
    </div>
    """
  end

  defp flash_text(nil), do: nil
  defp flash_text(%{message: message} = flash), do: %{message: message, detail: flash[:detail]}
  defp flash_text(message) when is_binary(message), do: %{message: message, detail: nil}
end
