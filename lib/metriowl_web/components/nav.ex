defmodule MetriOwlWeb.Nav do
  @moduledoc """
  Sidebar / mobile navigation (port of `Nav.tsx`, `NavClient.tsx`, `ServerNav.tsx`).
  Counts for badges come from `MetriOwlWeb.NavData`.
  """
  use MetriOwlWeb, :html

  import MetriOwlWeb.I18n, only: [tr: 3]
  alias MetriOwl.Actor

  attr :actor, :any, required: true
  attr :current_path, :string, default: "/"
  attr :locale, :string, default: "de"
  attr :theme, :string, default: "system"
  attr :counts, :map, default: nil, doc: "`MetriOwlWeb.NavData.counts/1` (live from `MetriOwlWeb.LiveHooks`)"

  def tenant_nav(assigns) do
    actor = assigns.actor
    l = assigns.locale
    t = fn de, en -> tr(l, de, en) end
    admin = Actor.admin?(actor)
    counts = assigns.counts || MetriOwlWeb.NavData.counts(actor)
    setup = if admin, do: counts.setup, else: nil

    work =
      [
        setup && setup.visible &&
          %{
            href: "/onboarding",
            label: t.("Einrichtung", "Setup"),
            icon: "setup",
            badge: "#{setup.settled}/#{setup.total}",
            badge_label: t.("#{setup.settled} von #{setup.total} erledigt", "#{setup.settled} of #{setup.total} done")
          },
        %{href: "/", label: t.("Übersicht", "Overview"), icon: "dashboard"},
        %{href: "/reviews", label: "Reviews", icon: "reviews", matches: ["/reviews/inbox-zero", "/reviews/views"]},
        admin &&
          %{
            href: "/approvals",
            label: t.("Freigaben", "Approvals"),
            icon: "approvals",
            count: counts.approvals,
            count_label: t.("#{counts.approvals} warten auf Freigabe", "#{counts.approvals} awaiting approval")
          },
        %{href: "/feedback", label: t.("Kundenfeedback", "Customer feedback"), icon: "feedback"},
        %{href: "/support", label: "Support", icon: "lifebuoy"}
      ]
      |> Enum.filter(& &1)

    sections =
      [
        %{label: t.("Arbeit", "Work"), items: work},
        %{
          label: t.("Erkenntnisse", "Insights"),
          items: [
            %{href: "/analytics", label: t.("Auswertung", "Analytics"), icon: "analytics", matches: ["/insights"]},
            %{
              href: "/intelligence",
              label: t.("Probleme & Releases", "Issues & releases"),
              icon: "issues",
              matches: ["/intelligence/advanced", "/intelligence/incidents", "/operations"]
            },
            %{href: "/intelligence/analyst", label: "Analyst", icon: "analyst"}
          ]
        },
        %{
          label: t.("Umsatz & Store", "Revenue & store"),
          items: [
            %{
              href: "/sales",
              label: t.("Verkäufe & Umsatz", "Sales & revenue"),
              icon: "revenue",
              matches: ["/sales/apps", "/sales/reports", "/sales/payouts"]
            },
            %{href: "/sales/insights", label: t.("Performance-Insights", "Performance insights"), icon: "trend"},
            %{href: "/aso", label: "ASO", icon: "tag", matches: ["/aso/apps"]},
            %{
              href: "/usage",
              label: t.("Nutzungsanalyse", "Product analytics"),
              icon: "activity",
              matches: ["/usage/apps"]
            }
          ]
        },
        admin &&
          %{
            label: t.("Verwaltung", "Admin"),
            items: [
              %{href: "/intelligence/automation", label: t.("Automatisierung", "Automation"), icon: "automation"},
              %{
                href: "/settings",
                label: t.("Einstellungen", "Settings"),
                icon: "settings",
                matches: MetriOwlWeb.SettingsNav.hrefs()
              }
            ]
          }
      ]
      |> Enum.filter(& &1)

    user = actor && actor.user

    role_label =
      case actor && actor.role do
        "admin" -> "Admin"
        "editor" -> t.("Bearbeiter", "Editor")
        _ -> t.("Leser", "Viewer")
      end

    unread = counts.unread

    assigns =
      assign(assigns,
        sections: sections,
        brand_href: "/",
        user: user && %{display_name: user.display_name, username: user.username, role_label: role_label},
        account_links: [
          %{href: "/settings/mobile", label: t.("Mobile App verbinden", "Connect mobile app"), icon: "apps"},
          %{href: "/security", label: t.("Sicherheit", "Security"), icon: "security"},
          %{
            href: "/notification-settings",
            label: t.("Meine Benachrichtigungen", "My notifications"),
            icon: "notifications"
          }
        ],
        account_menu_label: t.("Mein Konto", "My account"),
        navigation_label: t.("Hauptnavigation", "Main navigation"),
        notifications:
          user &&
            %{
              href: "/notifications",
              label: t.("Benachrichtigungen", "Notifications"),
              count: unread,
              aria_label:
                if(unread > 0,
                  do: t.("Benachrichtigungen, #{unread} ungelesen", "Notifications, #{unread} unread"),
                  else: t.("Benachrichtigungen, keine ungelesen", "Notifications, none unread")
                )
            }
      )

    shell(assigns)
  end

  attr :actor, :any, required: true
  attr :current_path, :string, default: "/server/tenants"
  attr :locale, :string, default: "de"
  attr :theme, :string, default: "system"

  def server_nav(assigns) do
    l = assigns.locale
    t = fn de, en -> tr(l, de, en) end
    admin = assigns.actor && assigns.actor.server_admin

    assigns =
      assign(assigns,
        sections: [
          %{
            label: "Server",
            items:
              [
                %{href: "/server/tenants", label: t.("Mandanten", "Tenants"), icon: "tenants"},
                %{href: "/runtime", label: t.("Laufzeit", "Runtime"), icon: "runtime"},
                %{href: "/server/ai", label: t.("KI-Zugang", "AI access"), icon: "key"},
                %{href: "/server/security", label: t.("Sicherheit / 2FA", "Security / 2FA"), icon: "security"},
                MetriOwl.DemoMode.enabled?() &&
                  %{href: "/server/demo-stats", label: t.("Demo-Statistik", "Demo statistics"), icon: "analytics"}
              ]
              |> Enum.filter(& &1)
          }
        ],
        brand_href: "/server/tenants",
        user:
          admin &&
            %{
              display_name: admin.display_name,
              username: to_string(admin.username),
              role_label: t.("Server-Administrator", "Server administrator")
            },
        account_links: [],
        account_menu_label: t.("Konto", "Account"),
        navigation_label: t.("Server-Navigation", "Server navigation"),
        notifications: nil
      )

    shell(assigns)
  end

  defp shell(assigns) do
    items = Enum.flat_map(assigns.sections, & &1.items)

    active =
      items
      |> Enum.map(fn item -> {item, match_score(assigns.current_path, item)} end)
      |> Enum.filter(fn {_, score} -> score > 0 end)
      |> Enum.max_by(fn {_, score} -> score end, fn -> {nil, 0} end)
      |> elem(0)

    active_account =
      if active, do: nil, else: Enum.find(assigns.account_links, &href_matches?(assigns.current_path, &1.href))

    notifications_active =
      assigns.notifications != nil and is_nil(active) and
        href_matches?(assigns.current_path, assigns.notifications.href)

    page_title =
      (active && active.label) || (active_account && active_account.label) ||
        (notifications_active && assigns.notifications.label) || "MetriOwl"

    assigns =
      assign(assigns,
        active_href: active && active.href,
        active_account_href: active_account && active_account.href,
        notifications_active: notifications_active,
        page_title: page_title
      )

    ~H"""
    <aside class="sidebar desktopSidebar">
      <div class="sidebarHeader">
        <.brand href={@brand_href} />
        <.bell :if={@notifications} notifications={@notifications} active={@notifications_active} />
      </div>
      <.section_navigation sections={@sections} active_href={@active_href} label={@navigation_label} />
      <.account_menu id="account-menu-desktop" {account_props(assigns)} />
    </aside>

    <header class="mobileTopbar">
      <.brand href={@brand_href} compact />
      <div class="mobilePageTitle" aria-live="polite">{@page_title}</div>
      <%= if @notifications do %>
        <.bell notifications={@notifications} active={@notifications_active} />
      <% else %>
        <span aria-hidden="true"></span>
      <% end %>
      <button
        type="button"
        class="menuButton"
        aria-controls="mobile-navigation"
        aria-expanded="false"
        aria-label={tr(@locale, "Navigation", "Navigation")}
        phx-click={
          JS.toggle(to: "#mobile-drawer", display: "block")
          |> JS.toggle_class("open")
          |> JS.toggle_attribute({"aria-expanded", "true", "false"})
          |> JS.focus_first(to: "#mobile-navigation")
        }
      >
        <span></span><span></span><span></span>
      </button>
    </header>

    <div id="mobile-drawer" class="mobileDrawerBackdrop" style="display: none" phx-click={close_drawer()}>
      <aside
        id="mobile-navigation"
        class="mobileDrawer"
        role="dialog"
        aria-modal="true"
        aria-label={tr(@locale, "Navigation", "Navigation")}
        phx-window-keydown={close_drawer()}
        phx-key="Escape"
      >
        <.section_navigation sections={@sections} active_href={@active_href} label={@navigation_label} />
        <%!-- Clicks in the account menu (open it, switch theme) must not reach the backdrop's close handler. --%>
        <div phx-click={%JS{}}>
          <.account_menu id="account-menu-mobile" {account_props(assigns)} />
        </div>
      </aside>
    </div>
    """
  end

  defp close_drawer do
    JS.hide(to: "#mobile-drawer")
    |> JS.remove_class("open", to: ".menuButton")
    |> JS.set_attribute({"aria-expanded", "false"}, to: ".menuButton")
  end

  defp account_props(assigns) do
    Map.take(assigns, [:user, :locale, :theme, :account_menu_label, :account_links, :active_account_href])
  end

  attr :href, :string, required: true
  attr :compact, :boolean, default: false

  defp brand(assigns) do
    ~H"""
    <.link navigate={@href} class={["brand brandLink", @compact && "brandCompact"]} aria-label="MetriOwl">
      <div class="brandMark"><img src="/icon.svg" alt="" width="30" height="30" aria-hidden="true" /></div>
      <div class="brandText"><strong>MetriOwl</strong><span>self-hosted</span></div>
    </.link>
    """
  end

  attr :notifications, :map, required: true
  attr :active, :boolean, default: false

  defp bell(assigns) do
    ~H"""
    <.link
      navigate={@notifications.href}
      class={["navBell", @active && "active"]}
      aria-label={@notifications.aria_label}
      aria-current={if @active, do: "page"}
      title={@notifications.label}
    >
      <.icon name="notifications" size={18} />
      <span :if={@notifications.count > 0} class="navBellBadge" aria-hidden="true">
        {if @notifications.count > 99, do: "99+", else: @notifications.count}
      </span>
    </.link>
    """
  end

  attr :sections, :list, required: true
  attr :active_href, :string, default: nil
  attr :label, :string, required: true

  defp section_navigation(assigns) do
    ~H"""
    <nav class="sidebarNav" aria-label={@label}>
      <div :for={section <- @sections} class="navSection">
        <div class="navSectionTitle">{section.label}</div>
        <div class="navSectionLinks">
          <.link
            :for={item <- section.items}
            navigate={item.href}
            class={["navLink", @active_href == item.href && "active"]}
            aria-current={if @active_href == item.href, do: "page"}
          >
            <.icon :if={item[:icon]} name={item.icon} class="navIcon" />
            <span class="navLinkLabel">{item.label}</span>
            <span :if={(item[:count] || 0) > 0} class="navBadge attention">
              <span aria-hidden="true">{if item.count > 99, do: "99+", else: item.count}</span>
              <span class="srOnly">({item[:count_label] || item.count})</span>
            </span>
            <span :if={(item[:count] || 0) == 0 && item[:badge]} class="navBadge navBadgeProgress">
              <span aria-hidden="true">{item.badge}</span>
              <span class="srOnly">({item[:badge_label] || item.badge})</span>
            </span>
          </.link>
        </div>
      </div>
    </nav>
    """
  end

  attr :id, :string, required: true
  attr :user, :map, default: nil
  attr :locale, :string, default: "de"
  attr :theme, :string, default: "system"
  attr :account_menu_label, :string, required: true
  attr :account_links, :list, default: []
  attr :active_account_href, :string, default: nil

  defp account_menu(assigns) do
    name = (assigns.user && (assigns.user.display_name || assigns.user.username)) || "MetriOwl"
    assigns = assign(assigns, name: name, initials: initials(name))

    ~H"""
    <div class="sidebarBottom">
      <details class="userMenu" id={@id} phx-hook="AccountMenu" phx-update="ignore">
        <summary
          class={["userMenuTrigger", @active_account_href && "active"]}
          aria-label={"#{@account_menu_label}: #{@name}"}
        >
          <span class="avatar" aria-hidden="true">{@initials}</span>
          <span class="userMenuIdentity">
            <strong>{@name}</strong>
            <span :if={@user}>{@user.role_label}</span>
          </span>
          <.icon name="chevronUp" class="userMenuChevron" />
        </summary>
        <div class="userMenuPanel">
          <div :if={@user} class="userMenuHeader">
            <strong>{@user.display_name}</strong><span>@{@user.username} · {@user.role_label}</span>
          </div>
          <div :if={@account_links != []} class="userMenuLinks">
            <.link
              :for={link <- @account_links}
              navigate={link.href}
              class={["menuItem", @active_account_href == link.href && "active"]}
              aria-current={if @active_account_href == link.href, do: "page"}
            ><.icon name={link[:icon] || "security"} />{link.label}</.link>
          </div>
          <div class="userMenuSection">
            <.preferences locale={@locale} theme={@theme} id={"#{@id}-prefs"} />
          </div>
          <form action="/api/auth/logout" method="post" class="logoutForm">
            <input type="hidden" name="_csrf_token" value={Phoenix.Controller.get_csrf_token()} />
            <button class="menuItem" type="submit"><.icon name="logout" />{tr(@locale, "Abmelden", "Sign out")}</button>
          </form>
        </div>
      </details>
    </div>
    """
  end

  @doc "Language + appearance controls (PreferencesControls.tsx, menu variant)."
  attr :locale, :string, default: "de"
  attr :theme, :string, default: "system"
  attr :id, :string, required: true
  attr :variant, :string, default: "menu"

  def preferences(%{variant: "select"} = assigns) do
    ~H"""
    <div class="preferences" id={@id} phx-hook="Preferences">
      <label class="compactField">
        <span>{tr(@locale, "Sprache", "Language")}</span>
        <select data-pref="locale">
          <option value="de" selected={@locale == "de"}>Deutsch</option>
          <option value="en" selected={@locale == "en"}>English</option>
        </select>
      </label>
      <label class="compactField">
        <span>{tr(@locale, "Darstellung", "Appearance")}</span>
        <select data-pref="theme">
          <option :for={{value, label, _} <- themes(@locale)} value={value} selected={@theme == value}>{label}</option>
        </select>
      </label>
    </div>
    """
  end

  def preferences(assigns) do
    ~H"""
    <div class="preferences" id={@id} phx-hook="Preferences">
      <div class="prefRow">
        <span id={"#{@id}-language"}>{tr(@locale, "Sprache", "Language")}</span>
        <div class="segmented" role="group" aria-labelledby={"#{@id}-language"}>
          <button
            :for={value <- ["de", "en"]}
            type="button"
            data-pref="locale"
            data-value={value}
            aria-pressed={to_string(@locale == value)}
            lang={value}
            title={if value == "de", do: "Deutsch", else: "English"}
          >{String.upcase(value)}</button>
        </div>
      </div>
      <div class="prefRow">
        <span id={"#{@id}-theme"}>{tr(@locale, "Darstellung", "Appearance")}</span>
        <div class="segmented" role="group" aria-labelledby={"#{@id}-theme"}>
          <button
            :for={{value, label, icon} <- themes(@locale)}
            type="button"
            data-pref="theme"
            data-value={value}
            aria-pressed={to_string(@theme == value)}
            title={label}
            aria-label={label}
          ><.icon name={icon} size={14} /></button>
        </div>
      </div>
    </div>
    """
  end

  defp themes(locale),
    do: [
      {"system", tr(locale, "Automatisch", "Automatic"), "monitor"},
      {"light", tr(locale, "Hell", "Light"), "sun"},
      {"dark", tr(locale, "Dunkel", "Dark"), "moon"}
    ]

  def href_matches?(path, "/"), do: path == "/"
  def href_matches?(path, href), do: path == href or String.starts_with?(path, href <> "/")

  defp match_score(path, item) do
    [item.href | item[:matches] || []]
    |> Enum.filter(&href_matches?(path || "/", &1))
    |> Enum.map(&String.length/1)
    |> Enum.max(fn -> 0 end)
  end

  defp initials(name) do
    parts = name |> String.trim() |> String.split(~r/[\s._-]+/, trim: true)

    case parts do
      [] -> "?"
      [one] -> one |> String.slice(0, 2) |> String.upcase()
      _ -> (String.first(hd(parts)) <> String.first(List.last(parts))) |> String.upcase()
    end
  end
end
