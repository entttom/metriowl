defmodule ReviewRelayWeb.Layouts do
  @moduledoc """
  Page shells (port of `src/app/layout.tsx`, `src/components/Nav*.tsx`, `ServerNav.tsx` and `SettingsLayout`).

    * `root/1` – `<html>` with the CSP nonce on scripts, theme/locale attributes and the PWA metadata
    * `app/1` – tenant shell: sidebar navigation + `<main class="main …">` (in a demo sandbox with the demo banner,
      `ReviewRelayWeb.DemoComponents.banner/1`)
    * `settings/1` – tenant shell with the settings sub-navigation (admin pages)
    * `server/1` – server-admin shell
    * `auth/1` – bare page for login, setup and public pages
  """
  use ReviewRelayWeb, :html

  alias ReviewRelayWeb.{Nav, SettingsNav}

  def root(assigns) do
    ~H"""
    <!DOCTYPE html>
    <html lang={assigns[:locale] || "de"} data-theme={assigns[:theme] || "system"}>
      <head>
        <meta charset="utf-8" />
        <meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover" />
        <meta name="csrf-token" content={get_csrf_token()} />
        <meta
          name="theme-color"
          media="(prefers-color-scheme: light)"
          content={if assigns[:theme] == "dark", do: "#0e1016", else: "#fbfbfc"}
        />
        <meta
          name="theme-color"
          media="(prefers-color-scheme: dark)"
          content={if assigns[:theme] == "light", do: "#fbfbfc", else: "#0e1016"}
        />
        <meta name="application-name" content="ReviewRelay" />
        <meta name="mobile-web-app-capable" content="yes" />
        <meta name="apple-mobile-web-app-capable" content="yes" />
        <meta name="apple-mobile-web-app-title" content="ReviewRelay" />
        <meta name="format-detection" content="telephone=no" />
        <meta name="description" content="Self-hosted App Store & Google Play review and product-feedback workspace" />
        <.live_title default="ReviewRelay" suffix=" · ReviewRelay">{assigns[:page_title]}</.live_title>
        <link rel="manifest" href="/manifest.webmanifest" />
        <link rel="icon" href="/icon.svg" type="image/svg+xml" />
        <link rel="icon" href="/icon-192.png" sizes="192x192" type="image/png" />
        <link rel="apple-touch-icon" href="/apple-touch-icon.png" sizes="180x180" />
        <link phx-track-static rel="stylesheet" href={~p"/assets/css/app.css"} />
        <script defer phx-track-static type="text/javascript" nonce={assigns[:csp_nonce]} src={~p"/assets/js/app.js"}>
        </script>
      </head>
      <body>
        <a class="skipLink" href="#main-content">
          {if assigns[:locale] == "en", do: "Skip to content", else: "Zum Inhalt springen"}
        </a>
        {@inner_content}
      </body>
    </html>
    """
  end

  @doc "Tenant shell with the main navigation."
  attr :flash, :map, required: true
  attr :current_actor, :any, required: true
  attr :current_path, :string, default: "/"
  attr :locale, :string, default: "de"
  attr :theme, :string, default: "system"
  attr :main_class, :string, default: nil
  attr :nav_counts, :map, default: nil, doc: "badge counts kept live by `ReviewRelayWeb.LiveHooks` (nil: computed here)"
  slot :inner_block, required: true

  def app(assigns) do
    ~H"""
    <div class="shell">
      <Nav.tenant_nav
        actor={@current_actor}
        current_path={@current_path}
        locale={@locale}
        theme={@theme}
        counts={@nav_counts}
      />
      <main class={["main", @main_class]} id="main-content" tabindex="-1">
        <ReviewRelayWeb.DemoComponents.banner actor={@current_actor} locale={@locale} />
        {render_slot(@inner_block)}
      </main>
    </div>
    <.flash_group flash={@flash} locale={@locale} />
    """
  end

  @doc "Admin settings page: tenant shell + settings sub-navigation + page header."
  attr :flash, :map, required: true
  attr :current_actor, :any, required: true
  attr :current_path, :string, default: "/settings"
  attr :locale, :string, default: "de"
  attr :theme, :string, default: "system"
  attr :title, :string, required: true
  attr :description, :string, default: nil
  attr :wide, :boolean, default: false
  attr :back, :map, default: nil, doc: "subpage of a settings list: %{href: ..., label: ...} (slides the list back in)"
  attr :nav_counts, :map, default: nil, doc: "badge counts kept live by `ReviewRelayWeb.LiveHooks` (nil: computed here)"
  slot :actions
  slot :inner_block, required: true

  def settings(assigns) do
    ~H"""
    <div class="shell">
      <Nav.tenant_nav
        actor={@current_actor}
        current_path={@current_path}
        locale={@locale}
        theme={@theme}
        counts={@nav_counts}
      />
      <main class="main admMain" id="main-content" tabindex="-1">
        <ReviewRelayWeb.DemoComponents.banner actor={@current_actor} locale={@locale} />
        <div class="admLayout">
          <SettingsNav.subnav current_path={@current_path} locale={@locale} />
          <div class={["admContent", @wide && "admContentWide"]}>
            <ReviewRelayWeb.SettingsComponents.setup_return_bar summary={@nav_counts && @nav_counts.setup} />
            <.page_header
              class="admPageHeader"
              title={@title}
              description={@description}
              back={@back && Map.put(@back, :transition, "back")}
            >
              <:actions :if={@actions != []}>{render_slot(@actions)}</:actions>
            </.page_header>
            {render_slot(@inner_block)}
          </div>
        </div>
      </main>
    </div>
    <.flash_group flash={@flash} locale={@locale} />
    """
  end

  @doc "Server-admin shell."
  attr :flash, :map, required: true
  attr :current_actor, :any, required: true
  attr :current_path, :string, default: "/server/tenants"
  attr :locale, :string, default: "de"
  attr :theme, :string, default: "system"
  attr :main_class, :string, default: nil
  slot :inner_block, required: true

  def server(assigns) do
    ~H"""
    <div class="shell">
      <Nav.server_nav actor={@current_actor} current_path={@current_path} locale={@locale} theme={@theme} />
      <main class={["main", @main_class]} id="main-content" tabindex="-1">
        {render_slot(@inner_block)}
      </main>
    </div>
    <.flash_group flash={@flash} locale={@locale} />
    """
  end

  @doc "Bare page (login, setup, public help/share pages)."
  attr :flash, :map, default: %{}
  attr :locale, :string, default: "de"
  attr :class, :string, default: "authPage"
  attr :show_flash, :boolean, default: true
  slot :inner_block, required: true

  def auth(assigns) do
    ~H"""
    <main class={@class} id="main-content" tabindex="-1">
      {render_slot(@inner_block)}
    </main>
    <.flash_group :if={@show_flash} flash={@flash} locale={@locale} />
    """
  end

  attr :flash, :map, required: true
  attr :locale, :string, default: "de"

  def flash_group(assigns) do
    ~H"""
    <div id="flash-group" aria-live="polite">
      <.flash kind={:info} flash={@flash} locale={@locale} />
      <.flash kind={:error} flash={@flash} locale={@locale} />
      <div id="network-status" phx-hook="NetworkStatus" phx-update="ignore" hidden>
        <div class="networkBanner offline" role="status" aria-live="polite" data-offline>
          <span class="networkDot" aria-hidden="true"></span>
          <strong>{if @locale == "en", do: "You're offline", else: "Offline"}</strong>
          <span>
            {if @locale == "en",
              do: "Manual drafts and internal notes are queued locally. AI and publishing need a connection.",
              else:
                "Manuelle Entwürfe und interne Notizen werden lokal vorgemerkt. KI und Veröffentlichen benötigen eine Verbindung."}
          </span>
        </div>
        <div class="networkBanner online" role="status" aria-live="polite" data-online hidden>
          <span class="networkDot" aria-hidden="true"></span>
          <strong>{if @locale == "en", do: "Back online", else: "Wieder online"}</strong>
          <span>{if @locale == "en", do: "Syncing local changes.", else: "Lokale Änderungen werden synchronisiert."}</span>
        </div>
      </div>
    </div>
    """
  end
end
