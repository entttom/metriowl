defmodule ReviewRelayWeb.AuthLive.OAuthConsent do
  @moduledoc """
  Consent page of the OAuth server of the MCP endpoint (`/oauth/consent?request=…`, `ReviewRelay.Auth.OAuth`). The
  signed-in user sees which app asks for access and where it sends the answer, chooses what the app may read and
  allows or declines. A sign-in older than ten minutes confirms with the password or a 2FA code. Without a session
  the visitor goes through the sign-in and comes back here. Without `request` (or after a failed start at
  `/oauth/authorize`) the page only shows the error from the flash.
  """
  use ReviewRelayWeb, :live_view

  import ReviewRelayWeb.SecurityComponents, only: [login_brand: 1, login_error: 1]

  alias ReviewRelay.Auth.OAuth
  alias ReviewRelay.UserError
  alias ReviewRelayWeb.AuthLive.Helpers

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
    case OAuth.consent_request(id, actor, socket.assigns[:rr_session]) do
      {:ok, info} -> assign(socket, info: info, problem: nil)
      {:error, %UserError{} = error} -> assign(socket, info: nil, problem: error)
    end
  end

  @impl true
  def handle_event("approve", params, socket) do
    actor = socket.assigns.current_actor

    case OAuth.approve(socket.assigns.request_id, actor, socket.assigns[:rr_session], params, socket.assigns.client_ip) do
      {:ok, url} ->
        {:noreply, redirect(socket, external: url)}

      {:error, %UserError{} = error} ->
        socket = Helpers.flash(socket, :error, error)
        {:noreply, load(socket, socket.assigns.request_id, actor)}
    end
  end

  def handle_event("deny", _params, socket) do
    case OAuth.deny(socket.assigns.request_id, socket.assigns.current_actor) do
      {:ok, url} -> {:noreply, redirect(socket, external: url)}
      {:error, %UserError{} = error} -> {:noreply, assign(socket, info: nil, problem: error)}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="loginWrap">
      <main class="loginCard oauthConsent" id="main-content">
        <.login_brand />
        <%= cond do %>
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
      <.link class="authBackLink" href="/">{dgettext("auth", "Back to ReviewRelay")}</.link>
    </div>
    """
  end

  attr :info, :map, required: true
  attr :actor, :any, required: true
  attr :flash, :map, required: true
  attr :locale, :string, required: true

  defp consent(assigns) do
    ~H"""
    <div class="loginIntro">
      <h1>{dgettext("auth", "Connect an app with ReviewRelay")}</h1>
      <p>
        {dgettext("auth", "%{app} wants to access ReviewRelay with your account.",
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
          <div class="admCheckGrid">
            <.check_field
              :for={scope <- @info.scopes}
              name="scopes[]"
              value={scope}
              label={scope_label(scope)}
              description={scope_hint(scope)}
              checked={scope in @info.default_scopes}
              disabled={scope == "analytics:read"}
            />
          </div>
          <input type="hidden" name="scopes[]" value="analytics:read" />
        </fieldset>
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

  defp scope_label("analytics:read"), do: dgettext("auth", "Read analytics")
  defp scope_label("reviews:read"), do: dgettext("auth", "Read reviews")
  defp scope_label("incidents:read"), do: dgettext("auth", "Read incidents")
  defp scope_label("usage:read"), do: dgettext("auth", "Read product analytics")
  defp scope_label("notes:write"), do: dgettext("auth", "Write notes")
  defp scope_label("responses:write"), do: dgettext("auth", "Write and send responses")
  defp scope_label(scope), do: scope

  defp scope_hint("analytics:read"), do: dgettext("auth", "Always included: product health, executive briefs.")
  defp scope_hint("notes:write"), do: dgettext("auth", "Adds internal notes to reviews.")

  defp scope_hint("responses:write"),
    do:
      dgettext(
        "auth",
        "Public responses in the App Store and Google Play, as your role allows: admins publish at once, editors may need an approval."
      )

  defp scope_hint(_), do: nil

  defp signed_in_as(%ReviewRelay.Actor{user: user, tenant_slug: slug}) do
    name = Map.get(user || %{}, :display_name) || login_name(%{user: user}) || "—"
    "#{name} · #{slug}"
  end

  defp login_name(%{user: %{} = user}), do: Map.get(user, :email) || Map.get(user, :username)
  defp login_name(_), do: nil
end
