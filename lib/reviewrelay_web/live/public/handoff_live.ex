defmodule ReviewRelayWeb.PublicLive.Handoff do
  @moduledoc """
  Public help page `/help/:tenant/:token` (port of `src/app/help/[tenant]/[token]/page.tsx`). No login. 404 for an
  unknown tenant or token; expired/closed links show a warning instead of the form. The form is a plain multipart
  POST to `ReviewRelayWeb.Public.HandoffController` (attachments); the result comes back as a flash message.
  """
  use ReviewRelayWeb, :live_view

  alias ReviewRelay.Public.SupportHandoffs

  defmodule NotFoundError do
    @moduledoc false
    defexception message: "Not found", plug_status: 404
  end

  @impl true
  def mount(%{"tenant" => slug, "token" => token}, _session, socket) do
    with {:ok, %{enabled: true, id: tenant_id}} <- ReviewRelay.Tenants.get_by_slug(slug),
         %{} = handoff <- SupportHandoffs.by_token(tenant_id, token) do
      {:ok,
       socket
       |> assign(:page_title, dgettext("public", "Support request"))
       |> assign(:handoff, handoff)
       |> assign(:unavailable, SupportHandoffs.unavailable?(handoff))
       |> assign(:action, ReviewRelayWeb.Public.HandoffController.submit_path(slug, token))}
    else
      _ -> raise NotFoundError
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.auth flash={@flash} locale={@locale} class="loginWrap">
      <div class="card loginCard">
        <div class="loginBrand brand">
          <div class="brandMark">
            <img src="/icon.svg" alt="" width="36" height="36" aria-hidden="true" />
          </div>
          <div class="brandText">
            <strong>ReviewRelay</strong><span>{dgettext("public", "Support request")}</span>
          </div>
        </div>
        <div class="loginIntro">
          <h1>{@handoff.app_name}</h1>
          <p>{dgettext("public", "Reference")} <strong>{@handoff.display_code}</strong></p>
        </div>

        <div :if={@unavailable} class="notice warn" role="status">
          <strong>{dgettext("public", "Link no longer available")}</strong>
          <p>{dgettext("public", "This support request has expired or has already been closed.")}</p>
        </div>

        <div :if={!@unavailable} class="stack">
          <div>
            <h2>{dgettext("public", "Send additional information")}</h2>
            <p>
              {dgettext(
                "public",
                "You can send more details about your review here. Email address and technical details are optional."
              )}
            </p>
          </div>
          <form action={@action} method="post" enctype="multipart/form-data" class="stack">
            <label>
              {dgettext("public", "What exactly happens?")}<textarea
                name="details"
                maxlength="10000"
                required
                autofocus
                placeholder={dgettext("public", "Briefly describe what you did and what happened next.")}
              ></textarea>
            </label>
            <label>
              {dgettext("public", "Email address")} <.optional />
              <input
                type="email"
                name="email"
                maxlength="254"
                autocomplete="email"
                inputmode="email"
                autocapitalize="none"
                spellcheck="false"
              />
              <small class="fieldHint">{dgettext("public", "Only if you would like us to reply.")}</small>
            </label>
            <div class="grid cols2">
              <label>
                {dgettext("public", "Device / operating system")} <.optional />
                <input
                  name="device"
                  maxlength="300"
                  placeholder={dgettext("public", "e.g. iPhone 15, iOS 18")}
                />
              </label>
              <label>
                {dgettext("public", "App version")} <.optional />
                <input name="appVersion" maxlength="100" placeholder="2.4.1" />
              </label>
            </div>
            <label>
              {dgettext("public", "Screenshot or PDF")}
              <.optional text={dgettext("public", "optional, max. 8 MB")} />
              <input type="file" name="attachment" accept="image/png,image/jpeg,image/webp,application/pdf" />
            </label>
            <button class="button fullWidth" type="submit">{dgettext("public", "Send information")}</button>
          </form>
          <p class="fieldHint">
            {dgettext(
              "public",
              "Please do not enter passwords, payment details or other confidential credentials."
            )}
          </p>
        </div>
      </div>
    </Layouts.auth>
    """
  end

  attr :text, :string, default: nil

  defp optional(assigns) do
    ~H"""
    <span class="fieldOptional">({@text || dgettext("public", "optional")})</span>
    """
  end
end
