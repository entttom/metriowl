defmodule MetriOwlWeb.AuthLive.OAuthConsent do
  @moduledoc """
  Consent page of the OAuth server of the MCP endpoint (`/oauth/consent?request=…`, `MetriOwl.Auth.OAuth`). The
  signed-in user sees which app asks for access and where it sends the answer, chooses what the app may read and
  allows or declines. A sign-in older than ten minutes confirms with the password or a 2FA code. Without a session
  the visitor goes through the sign-in and comes back here. Without `request` (or after a failed start at
  `/oauth/authorize`) the page only shows the error from the flash.

  A MetriOwl app on a phone or tablet (`kind: :device`) gets its own variant: the device as reported by the app
  (plain text), a warning, "Sign in" and "Decline", no choice of permissions (the device acts like the user in the
  web, without Manage). When the workspace switch is off the page explains that an admin must switch it on; at ten
  devices it names the limit and offers no sign-in.
  """
  use MetriOwlWeb, :live_view

  import MetriOwlWeb.SecurityComponents, only: [login_brand: 1, login_error: 1]

  alias MetriOwl.Auth.{OAuth, Permissions}
  alias MetriOwl.UserError
  alias MetriOwlWeb.AuthLive.Helpers

  @impl true
  def mount(params, _session, socket) do
    socket =
      socket
      |> assign(:page_title, dgettext("auth", "Connect an app"))
      |> assign(:request_id, params["request"])
      |> assign(:info, nil)
      |> assign(:problem, nil)
      |> assign(:client_ip, Helpers.client_ip(socket))

    case {params["request"], socket.assigns.current_actor} do
      {nil, _} ->
        {:ok, socket}

      {id, nil} when is_binary(id) ->
        {:ok, redirect(socket, to: "/oauth/login?" <> URI.encode_query(%{request: id}))}

      {id, actor} ->
        {:ok, load(socket, id, actor)}
    end
  end

  defp load(socket, id, actor) do
    case OAuth.consent_request(id, actor, socket.assigns[:mo_session]) do
      {:ok, info} -> assign(socket, info: info, problem: nil)
      {:error, %UserError{} = error} -> assign(socket, info: nil, problem: error)
    end
  end

  @impl true
  def handle_event("approve", params, socket) do
    actor = socket.assigns.current_actor

    case OAuth.approve(socket.assigns.request_id, actor, socket.assigns[:mo_session], params, socket.assigns.client_ip) do
      {:ok, url} ->
        {:noreply, redirect(socket, external: external_target(url))}

      {:error, %UserError{} = error} ->
        socket = Helpers.flash(socket, :error, error)
        {:noreply, load(socket, socket.assigns.request_id, actor)}
    end
  end

  def handle_event("deny", _params, socket) do
    case OAuth.deny(socket.assigns.request_id, socket.assigns.current_actor) do
      {:ok, url} -> {:noreply, redirect(socket, external: external_target(url))}
      {:error, %UserError{} = error} -> {:noreply, assign(socket, info: nil, problem: error)}
    end
  end

  # The MetriOwl apps return through a private URI scheme (`com.metriowl.app:`), which LiveView only redirects to as
  # `{scheme, rest}`. The scheme comes from the fixed app clients, never from the request.
  @app_scheme :"com.metriowl.app"

  defp external_target(url) do
    case String.split(url, ":", parts: 2) do
      [scheme, rest] when scheme not in ["http", "https"] ->
        if scheme == Atom.to_string(@app_scheme), do: {@app_scheme, rest}, else: external_atom(scheme, rest, url)

      _ ->
        url
    end
  end

  defp external_atom(scheme, rest, url) do
    {String.to_existing_atom(scheme), rest}
  rescue
    ArgumentError -> url
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="loginWrap">
      <main class="loginCard oauthConsent" id="main-content">
        <.login_brand />
        <%= cond do %>
          <% @info && @info[:kind] == :device -> %>
            <.device_consent info={@info} actor={@current_actor} flash={@flash} />
          <% @info -> %>
            <.consent info={@info} actor={@current_actor} flash={@flash} locale={@locale} />
          <% @problem -> %>
            <.problem title={dgettext("auth", "Connecting is not possible")} error={@problem} locale={@locale} />
          <% true -> %>
            <div class="loginIntro">
              <h1>{dgettext("auth", "Connecting is not possible")}</h1>
            </div>
            <.login_error flash={@flash} />
            <p class="oauthConsentHint">
              {dgettext("auth", "Please start connecting in the app again. If the error persists, contact your admin.")}
            </p>
        <% end %>
      </main>
    </div>
    """
  end

  attr :title, :string, required: true
  attr :error, :any, required: true
  attr :locale, :string, required: true

  defp problem(assigns) do
    ~H"""
    <div class="loginIntro">
      <h1>{@title}</h1>
    </div>
    <div class="notice bad" role="alert">
      <strong>{Helpers.text(@error, @locale)}</strong>
    </div>
    <div class="authFooter">
      <.link class="authBackLink" href="/">{dgettext("auth", "Back to MetriOwl")}</.link>
    </div>
    """
  end

  attr :info, :map, required: true
  attr :actor, :any, required: true
  attr :flash, :map, required: true

  defp device_consent(assigns) do
    ~H"""
    <div class="loginIntro">
      <h1>{dgettext("auth", "Sign in with the MetriOwl app")}</h1>
      <p>{dgettext("auth", "A MetriOwl app wants to sign in with your account on this device.")}</p>
    </div>
    <.login_error flash={@flash} />
    <section class="card authPrimary">
      <form phx-submit="approve" class="stack" id="oauth-consent-form">
        <dl class="oauthFacts">
          <div>
            <dt>{dgettext("auth", "Device")}</dt>
            <dd id="oauth-device-name">{@info.device["name"]}</dd>
          </div>
          <div :if={@info.device["model"] || @info.device["osVersion"]}>
            <dt>{dgettext("auth", "Model and system")}</dt>
            <dd>{device_system(@info.device)}</dd>
          </div>
          <div :if={@info.device["appVersion"]}>
            <dt>{dgettext("auth", "App version")}</dt>
            <dd>{@info.device["appVersion"]}</dd>
          </div>
          <div>
            <dt>{dgettext("auth", "Signed in as")}</dt>
            <dd>{signed_in_as(@actor)}</dd>
          </div>
        </dl>
        <%= if @info.limit_reached do %>
          <div class="notice bad" role="alert" id="oauth-device-limit">
            <strong>{dgettext("auth", "You are already signed in on 10 devices.")}</strong>
            <p>
              {dgettext(
                "auth",
                "Remove a device under Settings → Security → Signed-in devices, then start signing in in the app again."
              )}
            </p>
          </div>
          <div class="oauthActions">
            <button type="button" class="button secondary" phx-click="deny" id="oauth-deny">
              {dgettext("auth", "Decline")}
            </button>
          </div>
        <% else %>
          <fieldset :if={@info.confirm_required} class="stepUpFields">
            <legend>{dgettext("auth", "Confirm with your password or 2FA code")}</legend>
            <input type="text" autocomplete="username" value={login_name(@actor)} hidden readonly />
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
          </fieldset>
          <div class="notice warn">
            <strong>{dgettext("auth", "Only sign in if you just started signing in in the app on your own device.")}</strong>
            <p>
              {dgettext(
                "auth",
                "The device can then read and work like you do in the web, but cannot change settings. You can remove it at any time under Settings → Security."
              )}
            </p>
          </div>
          <div class="oauthActions">
            <button type="submit" class="button" id="oauth-approve">{dgettext("auth", "Sign in")}</button>
            <button type="button" class="button secondary" phx-click="deny" id="oauth-deny">
              {dgettext("auth", "Decline")}
            </button>
          </div>
        <% end %>
      </form>
    </section>
    """
  end

  defp device_system(device) do
    [device["model"], device["osVersion"]] |> Enum.reject(&is_nil/1) |> Enum.join(" · ")
  end

  attr :info, :map, required: true
  attr :actor, :any, required: true
  attr :flash, :map, required: true
  attr :locale, :string, required: true

  defp consent(assigns) do
    ~H"""
    <div class="loginIntro">
      <h1>{dgettext("auth", "Connect an app with MetriOwl")}</h1>
      <p>
        {dgettext("auth", "%{app} wants to access MetriOwl with your account.",
          app: @info.client_name || dgettext("auth", "An app")
        )}
      </p>
    </div>
    <.login_error flash={@flash} />
    <section class="card authPrimary">
      <form phx-submit="approve" class="stack" id="oauth-consent-form">
        <dl class="oauthFacts">
          <div>
            <dt>{dgettext("auth", "Answer goes to")}</dt>
            <dd class="admMono">{@info.redirect_host}</dd>
          </div>
          <div>
            <dt>{dgettext("auth", "Signed in as")}</dt>
            <dd>{signed_in_as(@actor)}</dd>
          </div>
        </dl>
        <p :if={@info.loopback} class="notice info">
          {dgettext(
            "auth",
            "The app runs on your own computer (for example Claude Code or Codex) and receives the answer there."
          )}
        </p>
        <fieldset class="admFieldset">
          <legend>{dgettext("auth", "The app may")}</legend>
          <div :for={{area, perms} <- grouped(@info.scopes)} class="authScopeGroup">
            <h4 class="authScopeArea">{Permissions.area_label(area, @locale)}</h4>
            <div class="admCheckGrid">
              <.check_field
                :for={p <- perms}
                name="scopes[]"
                value={p.name}
                label={scope_label(p.name, @locale)}
                description={scope_hint(p.name, @locale)}
                checked={p.name in @info.default_scopes}
                disabled={p.name == "analytics:read"}
              />
            </div>
          </div>
          <input type="hidden" name="scopes[]" value="analytics:read" />
        </fieldset>
        <fieldset :if={@info.confirm_required or manage_offered?(@info.scopes)} class="stepUpFields">
          <legend>{dgettext("auth", "Confirm with your password or 2FA code")}</legend>
          <p :if={!@info.confirm_required} class="admHint">
            {dgettext("auth", "Only needed when you give the app a Manage permission.")}
          </p>
          <input type="text" autocomplete="username" value={login_name(@actor)} hidden readonly />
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
        </fieldset>
        <div class="notice warn">
          <strong>{dgettext("auth", "Only allow if you just started connecting in the app yourself.")}</strong>
          <p>
            {dgettext(
              "auth",
              "The app's provider processes what the app reads (reviews, analytics, incidents). It never gets more rights than your account. You can disconnect it at any time under Security."
            )}
          </p>
        </div>
        <div class="oauthActions">
          <button type="submit" class="button" id="oauth-approve">{dgettext("auth", "Allow connection")}</button>
          <button type="button" class="button secondary" phx-click="deny" id="oauth-deny">
            {dgettext("auth", "Decline")}
          </button>
        </div>
      </form>
    </section>
    """
  end

  defp scope_label(scope, locale) do
    case Permissions.get(scope) do
      nil -> scope
      permission -> Permissions.label(permission, locale)
    end
  end

  defp scope_hint("analytics:read", _locale),
    do: dgettext("auth", "Always included: product health, executive briefs.")

  defp scope_hint("responses:write", _locale),
    do:
      dgettext(
        "auth",
        "Public responses in the App Store and Google Play, as your role allows: admins publish at once, editors may need an approval."
      )

  defp scope_hint(scope, locale) do
    case Permissions.get(scope) do
      %{level: :manage} = p ->
        Permissions.description(p, locale) <>
          " · " <> dgettext("auth", "Manage: needs your confirmation and ends after 90 days.")

      %{} = p ->
        Permissions.description(p, locale)

      nil ->
        nil
    end
  end

  defp grouped(scopes) do
    Permissions.catalog()
    |> Enum.filter(&(&1.name in scopes))
    |> Enum.chunk_by(& &1.area)
    |> Enum.map(fn [first | _] = list -> {first.area, list} end)
  end

  defp manage_offered?(scopes), do: Enum.any?(scopes, &Permissions.manage?/1)

  defp signed_in_as(%MetriOwl.Actor{user: user, tenant_slug: slug}) do
    name = Map.get(user || %{}, :display_name) || login_name(%{user: user}) || "—"
    "#{name} · #{slug}"
  end

  defp login_name(%{user: %{} = user}), do: Map.get(user, :email) || Map.get(user, :username)
  defp login_name(_), do: nil
end
