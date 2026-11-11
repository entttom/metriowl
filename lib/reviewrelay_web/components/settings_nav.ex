defmodule ReviewRelayWeb.SettingsNav do
  @moduledoc "Admin configuration areas for the settings hub and its sub-navigation (`src/lib/settings-nav.ts`)."
  use ReviewRelayWeb, :html

  import ReviewRelayWeb.I18n, only: [tr: 3]

  @groups [
    %{
      id: "workspace",
      label: {"Arbeitsbereich", "Workspace"},
      links: [
        %{
          href: "/apps",
          label: {"Apps", "Apps"},
          icon: "apps",
          description:
            {"Review-Verarbeitung, Freigaben und Eskalationen pro App.",
             "Review handling, approvals and escalations per app."}
        },
        %{
          href: "/users",
          label: {"Benutzer & Zugriffe", "Users & access"},
          icon: "users",
          description: {"Benutzer, Rollen und App-Zugriffe verwalten.", "Manage users, roles and app access."}
        },
        %{
          href: "/templates",
          label: {"Vorlagen & Labels", "Templates & labels"},
          icon: "templates",
          description:
            {"Antwortbausteine und Review-Kategorien pflegen.", "Maintain response templates and review categories."}
        }
      ]
    },
    %{
      id: "stores",
      label: {"Stores", "Stores"},
      links: [
        %{
          href: "/connections",
          label: {"App Store Connect", "App Store Connect"},
          icon: "store",
          description: {"Accounts verbinden und Apps synchronisieren.", "Connect accounts and sync apps."}
        },
        %{
          href: "/settings/google-play",
          label: {"Google Play", "Google Play"},
          icon: "play",
          matches: ["/platform"],
          description:
            {"Service-Account hinterlegen und Android-Apps abrufen.", "Add a service account and fetch Android apps."}
        },
        %{
          href: "/settings/sales",
          label: {"Verkaufsdaten", "Sales data"},
          icon: "revenue",
          matches: ["/settings/sales/alerts"],
          description:
            {"Berichtszugang, Synchronisation, Finanzzugriff und Umsatz-Warnungen.",
             "Report access, sync status, financial access and revenue alerts."}
        }
      ]
    },
    %{
      id: "ai",
      label: {"KI", "AI"},
      links: [
        %{
          href: "/openai",
          label: {"KI & OpenAI", "AI & OpenAI"},
          icon: "insights",
          description:
            {"API-Zugang, Modell, Kostenlimit, Datenschutz und Antwortstil.",
             "API access, model, cost limit, privacy and response style."}
        }
      ]
    },
    %{
      id: "notifications",
      label: {"Benachrichtigungen", "Notifications"},
      links: [
        %{
          href: "/settings/delivery",
          label: {"E-Mail & Push", "Email & push"},
          icon: "mail",
          description:
            {"SMTP, Testmail und Browser-Push für den Arbeitsbereich.",
             "SMTP, test email and browser push for the workspace."}
        },
        %{
          href: "/telegram",
          label: {"Telegram", "Telegram"},
          icon: "send",
          description: {"Bots und Chats für Hinweise und Freigaben.", "Bots and chats for alerts and approvals."}
        }
      ]
    },
    %{
      id: "integrations",
      label: {"Integrationen", "Integrations"},
      links: [
        %{
          href: "/github",
          label: {"GitHub", "GitHub"},
          icon: "github",
          description:
            {"GitHub App für Issues und Eskalationen verbinden.", "Connect a GitHub App for issues and escalations."}
        },
        %{
          href: "/settings/api",
          label: {"API & Webhooks", "API & webhooks"},
          icon: "code",
          description: {"API-Tokens, Webhooks und Team-Kanäle.", "API tokens, webhooks and team channels."}
        },
        %{
          href: "/settings/support",
          label: {"Tickets & Signalquellen", "Tickets & signal sources"},
          icon: "lifebuoy",
          description:
            {"Ticketsysteme, Telemetrie und Statusquellen anbinden.",
             "Connect ticket systems, telemetry and status sources."}
        }
      ]
    },
    %{
      id: "security",
      label: {"Sicherheit & Daten", "Security & data"},
      links: [
        %{
          href: "/settings/sso",
          label: {"Single Sign-On", "Single Sign-On"},
          icon: "key",
          description:
            {"Anmeldung über einen Identity-Provider (OIDC).", "Sign-in through an identity provider (OIDC)."}
        },
        %{
          href: "/settings/backups",
          label: {"Datensicherung", "Backups"},
          icon: "database",
          description:
            {"Backup herunterladen, externe Ziele und Wiederherstellungstest.",
             "Download backups, external targets and restore test."}
        }
      ]
    },
    %{
      id: "system",
      label: {"System", "System"},
      links: [
        %{
          href: "/onboarding",
          label: {"Einrichtung", "Setup"},
          icon: "setup",
          description: {"Geführte Ersteinrichtung Schritt für Schritt.", "Guided first-time setup, step by step."}
        },
        %{
          href: "/activity",
          label: {"Aktivitätsprotokoll", "Activity log"},
          icon: "activity",
          description: {"Zuletzt protokollierte Aktionen nachvollziehen.", "Trace the latest recorded actions."}
        },
        %{
          href: "/debug",
          label: {"Diagnose & Tests", "Diagnostics & tests"},
          icon: "wrench",
          description:
            {"Integrationen testen, ohne echt zu veröffentlichen.", "Test integrations without publishing for real."}
        }
      ]
    }
  ]

  @doc "Groups with labels and descriptions in the given locale."
  def groups(locale) do
    Enum.map(@groups, fn group ->
      %{
        id: group.id,
        label: localize(group.label, locale),
        links:
          Enum.map(group.links, fn link ->
            %{link | label: localize(link.label, locale), description: localize(link.description, locale)}
          end)
      }
    end)
  end

  @doc "Every route that belongs to the settings area."
  def hrefs, do: Enum.flat_map(@groups, fn g -> Enum.flat_map(g.links, &[&1.href | Map.get(&1, :matches, [])]) end)

  defp localize({de, en}, locale), do: tr(locale, de, en)

  attr :current_path, :string, required: true
  attr :locale, :string, default: "de"

  def subnav(assigns) do
    assigns = assign(assigns, :groups, groups(assigns.locale))

    ~H"""
    <nav
      id="settings-subnav"
      class="admSubnav"
      phx-hook="SubnavActive"
      aria-label={tr(@locale, "Einstellungen", "Settings")}
    >
      <ul class="admSubnavList">
        <li class="admSubnavGroup">
          <ul>
            <li>
              <.link
                navigate="/settings"
                class="admSubnavLink"
                aria-current={if @current_path == "/settings", do: "page"}
              >{tr(@locale, "Übersicht", "Overview")}</.link>
            </li>
          </ul>
        </li>
        <li :for={group <- @groups} class="admSubnavGroup">
          <span class="admSubnavLabel" aria-hidden="true">{group.label}</span>
          <ul aria-label={group.label}>
            <li :for={link <- group.links}>
              <.link
                navigate={link.href}
                class="admSubnavLink"
                aria-current={if active?(@current_path, link.href), do: "page"}
              >{link.label}</.link>
            </li>
          </ul>
        </li>
      </ul>
    </nav>
    """
  end

  defp active?(path, href), do: path == href or String.starts_with?(path || "", href <> "/")
end
