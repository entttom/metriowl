defmodule ReviewRelayWeb.DemoLive.Start do
  @moduledoc """
  Start page of the public demo (`/demo`, demo mode only; otherwise it redirects to the login page). One button
  claims an own sandbox (`ReviewRelayWeb.DemoController.start/2`); `utm_*` parameters of the link are passed on to
  the statistics. Signed-in visitors of a running sandbox are sent to their workspace.
  """
  use ReviewRelayWeb, :live_view

  import ReviewRelayWeb.SecurityComponents, only: [login_brand: 1, login_error: 1]

  alias ReviewRelay.DemoMode.Sandbox

  @impl true
  def mount(params, _session, socket) do
    cond do
      not ReviewRelay.DemoMode.enabled?() ->
        {:ok, redirect(socket, to: "/login")}

      running_sandbox?(socket.assigns[:current_actor]) ->
        {:ok, redirect(socket, to: "/")}

      true ->
        {:ok,
         socket
         |> assign(:page_title, dgettext("demo", "Live demo"))
         |> assign(:params, params)
         |> assign(:hours, Sandbox.config(:hours))}
    end
  end

  defp running_sandbox?(%ReviewRelay.Actor{kind: :user, tenant_id: tenant_id}),
    do: Sandbox.active_visit(tenant_id) != nil

  defp running_sandbox?(_actor), do: false

  @impl true
  def render(assigns) do
    ~H"""
    <div class="loginWrap">
      <main class="loginCard" id="main-content">
        <.login_brand subtitle={dgettext("demo", "Live demo")} />
        <div class="loginIntro">
          <h1>{dgettext("demo", "Try ReviewRelay with sample data")}</h1>
          <p>
            {dgettext(
              "demo",
              "You get your own workspace with three sample apps, about 200 reviews, drafts, approvals, incidents and insights. Nobody else sees what you do there."
            )}
          </p>
        </div>
        <.login_error flash={@flash} />
        <section class="card authPrimary stack">
          <ul class="demoFacts">
            <li>{dgettext("demo", "No sign-up, no email address, no cookies besides the session.")}</li>
            <li>
              {dgettext(
                "demo",
                "AI drafts, translations and checks come from a simulated demo AI: no AI provider is called and nothing costs money."
              )}
            </li>
            <li>{dgettext("demo", "Stores, email, push, Telegram and webhooks are not contacted.")}</li>
            <li>
              {dgettext("demo", "Your demo is deleted after %{hours} hours or after a few hours without activity.",
                hours: @hours
              )}
            </li>
          </ul>
          <ReviewRelayWeb.DemoComponents.start_form id="demo-start" params={@params} />
        </section>
        <div class="authFooter">
          <.link class="authBackLink" href="/login">{dgettext("demo", "Sign in to an existing account")}</.link>
        </div>
      </main>
    </div>
    <div id="flash-group" aria-live="polite"><.flash kind={:info} flash={@flash} locale={@locale} /></div>
    """
  end
end
