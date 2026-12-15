defmodule MetriOwlWeb.SettingsLive.Mobile do
  @moduledoc """
  Pairing instructions for any signed-in workspace member. The QR contains only the instance's configured
  HTTPS address, never a request header, account identifier or credential. Authentication happens separately.
  """
  use MetriOwlWeb, :live_view

  alias MetriOwl.Auth.OAuth
  alias MetriOwl.Env

  @impl true
  def mount(_params, _session, socket) do
    enabled = OAuth.mobile_enabled?(socket.assigns.current_actor.tenant_id)
    address = if enabled, do: address(Env.app_env("BASE_URL"))

    {:ok,
     assign(socket,
       page_title: dgettext("settings", "Connect mobile app"),
       enabled: enabled,
       server_enabled: MetriOwl.Public.Meta.mobile_apps_enabled?(),
       address: address,
       qr: if(address, do: qr(address)),
       ios: app_store(Env.app_env("IOS_APP_ID")),
       android: Env.app_env("GOOGLE_PLAY_LIVE") == "1"
     )}
  end

  # Fail closed instead of guessing from Host or X-Forwarded-Host.
  defp address(value) do
    value = value |> to_string() |> String.trim() |> String.trim_trailing("/")

    with true <- byte_size(value) <= 2048,
         {:ok, %URI{scheme: "https", host: host, userinfo: nil, query: nil, fragment: nil, port: port}} <-
           URI.new(value),
         true <- is_binary(host) and String.contains?(host, [".", ":"]) and port in 1..65_535 do
      value
    else
      _ -> nil
    end
  end

  defp qr(address) do
    png = ("https://metriowl.com/connect#" <> address) |> EQRCode.encode(:m) |> EQRCode.png(width: 480)
    "data:image/png;base64," <> Base.encode64(png)
  end

  defp app_store(id) do
    if id && Regex.match?(~r/\A[1-9][0-9]{0,18}\z/, id), do: "https://apps.apple.com/app/id" <> id
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_actor={@current_actor}
      nav_counts={@nav_counts}
      current_path={@current_path}
      locale={@locale}
      theme={@theme}
      main_class="admMain"
    >
      <div class="admContent admSingle">
        <.page_header class="admPageHeader" title={@page_title} />
        <.adm_section id="mobile-connection" title={dgettext("settings", "Your instance")}>
          <div :if={!@enabled} id="mobile-disabled" class="stack">
            <p :if={!@server_enabled}>
              {dgettext("settings", "The server operator has disabled mobile apps for this server.")}
            </p>
            <p :if={@server_enabled}>
              {dgettext(
                "settings",
                "Mobile apps are disabled. Ask your workspace administrator to switch them on under Security."
              )}
            </p>
            <.link :if={@server_enabled && @current_actor.role == "admin"} class="link" href="/security#mobile-apps">
              {dgettext("settings", "Check mobile app settings")}
            </.link>
          </div>
          <p :if={@enabled && !@address} id="mobile-no-url">
            {dgettext(
              "settings",
              "Ask the server operator to set METRIOWL_BASE_URL to the public HTTPS address of this instance."
            )}
          </p>
          <div :if={@address} class="mobilePairing">
            <img id="mobile-qr" width="240" height="240" src={@qr} alt={dgettext("settings", "QR code for this instance")} />
            <div class="stack">
              <p>{dgettext("settings", "Scan the QR code with your phone’s camera or enter this address in the app:")}</p>
              <code id="mobile-address" dir="ltr">{@address}</code>
              <p>
                {dgettext(
                  "settings",
                  "Check the address in the app, then sign in using your browser. The QR code contains no sign-in details."
                )}
              </p>
            </div>
          </div>
        </.adm_section>
        <.adm_section :if={@enabled} id="mobile-stores" title={dgettext("settings", "Get the app")}>
          <div class="inline">
            <a :if={@ios} href={@ios} class="button secondary" rel="noreferrer">App Store</a>
            <span :if={!@ios} class="badge">{dgettext("settings", "App Store · Coming soon")}</span>
            <a
              :if={@android}
              href="https://play.google.com/store/apps/details?id=com.metriowl.app"
              class="button secondary"
              rel="noreferrer"
            >Google Play</a>
            <span :if={!@android} class="badge">{dgettext("settings", "Google Play · Coming soon")}</span>
          </div>
        </.adm_section>
      </div>
    </Layouts.app>
    """
  end
end
