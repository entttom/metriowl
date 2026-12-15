defmodule MetriOwlWeb.SettingsLive.Index do
  @moduledoc """
  Settings hub (port of `src/app/settings/page.tsx`): the groups of `MetriOwlWeb.SettingsNav` with a status pill
  per area (connected / not configured / counts / errors) and the onboarding progress. Old `/platform#anchor`
  links are forwarded by the `LegacyPlatformHash` hook.
  """
  use MetriOwlWeb, :live_view

  require Ash.Query
  alias MetriOwl.Accounts.{ApiToken, OidcSetting, User}
  alias MetriOwl.Notifications.{SmtpSetting, TelegramBot, WebhookEndpoint, WebPushSetting}
  alias MetriOwl.Public.TelemetryIntegration
  alias MetriOwl.Reviews.{App, AppStoreConnection, GooglePlayConnection, ResponseTemplate}

  alias MetriOwl.Settings.{
    ExternalBackup,
    GithubApp,
    IssueIntegration,
    RestoreDrills,
    ServiceStatusIntegration,
    SupportIntegration
  }

  alias MetriOwl.Tenancy

  @impl true
  def mount(_params, _session, socket) do
    actor = socket.assigns.current_actor
    tenant_id = actor.tenant_id
    opts = Tenancy.opts(actor)
    count = fn q -> Ash.count!(q, opts) end
    exists = fn q -> Ash.exists?(q, opts) end
    now = DateTime.utc_now()
    summary = MetriOwl.Onboarding.summary(tenant_id, actor.user_id)

    tokens =
      ApiToken
      |> Ash.Query.filter(enabled == true and is_nil(revoked_at) and (is_nil(expires_at) or expires_at > ^now))
      |> count.()

    oidc = OidcSetting |> Ash.Query.limit(1) |> Ash.read_one!(opts)

    facts = %{
      apps: count.(App),
      users: count.(User),
      templates: count.(ResponseTemplate),
      # Like Google Play: a disabled App Store Connect account does not count as connected.
      connections: count.(AppStoreConnection |> Ash.Query.filter(enabled == true)),
      google: count.(GooglePlayConnection |> Ash.Query.filter(enabled == true)),
      openai: MetriOwl.AI.OpenAI.configured?(tenant_id),
      smtp: exists.(SmtpSetting |> Ash.Query.filter(enabled == true)),
      push: exists.(WebPushSetting |> Ash.Query.filter(enabled == true)),
      bots: count.(TelegramBot),
      github: GithubApp.get_config(tenant_id) != nil,
      tokens: tokens,
      webhooks: count.(WebhookEndpoint |> Ash.Query.filter(enabled == true)),
      # The card stands for all four areas of "Tickets & signal sources".
      support:
        Enum.sum(
          for resource <- [SupportIntegration, IssueIntegration, TelemetryIntegration, ServiceStatusIntegration] do
            count.(resource |> Ash.Query.filter(enabled == true))
          end
        ),
      oidc: oidc != nil and oidc.enabled and oidc.issuer not in [nil, ""] and oidc.client_id not in [nil, ""],
      backup: ExternalBackup.get(tenant_id),
      last_drill: tenant_id |> RestoreDrills.list(1) |> List.first(),
      warnings: length(MetriOwl.Settings.ConfigStatus.warnings(tenant_id, socket.assigns.locale)),
      summary: summary
    }

    {:ok,
     assign(socket,
       page_title: dgettext("settings", "Settings"),
       groups: MetriOwlWeb.SettingsNav.groups(socket.assigns.locale),
       status: status(facts),
       summary: summary
     )}
  end

  defp status(f) do
    connected = %{tone: "good", label: dgettext("settings", "Connected")}
    off = %{tone: "neutral", label: dgettext("settings", "Not configured")}

    %{
      "/apps" => %{
        tone: if(f.apps > 0, do: "info", else: "neutral"),
        label: dngettext("settings", "1 app", "%{count} apps", f.apps)
      },
      "/users" => %{tone: "info", label: dngettext("settings", "1 user", "%{count} users", f.users)},
      "/templates" =>
        if(f.templates > 0,
          do: %{tone: "info", label: dngettext("settings", "1 template", "%{count} templates", f.templates)}
        ),
      "/stores" => if(f.connections + f.google > 0, do: connected, else: off),
      "/openai" => if(f.openai, do: connected, else: off),
      "/settings/delivery" => delivery_status(f, off),
      "/telegram" => if(f.bots > 0, do: connected, else: off),
      "/github" => if(f.github, do: connected, else: off),
      "/settings/api" => api_status(f, off),
      "/settings/support" =>
        if(f.support > 0,
          do: %{tone: "good", label: dngettext("settings", "1 source", "%{count} sources", f.support)},
          else: off
        ),
      "/settings/sso" =>
        if(f.oidc,
          do: %{tone: "good", label: dgettext("settings", "Active")},
          else: %{tone: "neutral", label: dgettext("settings", "Not active")}
        ),
      "/settings/backups" => backup_status(f),
      "/onboarding" =>
        if(MetriOwl.Onboarding.visible?(f.summary),
          do: %{
            tone: "warn",
            label: dgettext("settings", "%{done} of %{total}", done: f.summary.settled, total: f.summary.total)
          },
          else: %{tone: "good", label: dgettext("settings", "Complete")}
        ),
      "/debug" =>
        if(f.warnings > 0, do: %{tone: "warn", label: dngettext("settings", "1 issue", "%{count} issues", f.warnings)})
    }
  end

  defp delivery_status(f, off) do
    cond do
      f.smtp and f.push -> %{tone: "good", label: dgettext("settings", "Email & push active")}
      f.smtp -> %{tone: "good", label: dgettext("settings", "Email active")}
      f.push -> %{tone: "good", label: dgettext("settings", "Push active")}
      true -> off
    end
  end

  defp api_status(%{tokens: 0, webhooks: 0}, off), do: off

  defp api_status(f, _off) do
    label =
      [
        f.tokens > 0 && dngettext("settings", "1 token", "%{count} tokens", f.tokens),
        f.webhooks > 0 && dngettext("settings", "1 webhook", "%{count} webhooks", f.webhooks)
      ]
      |> Enum.filter(& &1)
      |> Enum.join(" · ")

    %{tone: "good", label: label}
  end

  defp backup_status(f) do
    cond do
      f.backup && f.backup.enabled && f.backup.last_error -> %{tone: "bad", label: dgettext("settings", "Backup error")}
      f.backup && f.backup.enabled -> %{tone: "good", label: dgettext("settings", "Backed up externally")}
      f.last_drill && f.last_drill.status == "failed" -> %{tone: "bad", label: dgettext("settings", "Check failed")}
      true -> %{tone: "warn", label: dgettext("settings", "Manual only")}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.settings
      flash={@flash}
      current_actor={@current_actor}
      nav_counts={@nav_counts}
      current_path={@current_path}
      locale={@locale}
      theme={@theme}
      title={dgettext("settings", "Settings")}
      description={
        dgettext(
          "settings",
          "Integrations, access and system tools for this workspace. Personal settings live in the account menu."
        )
      }
    >
      <div id="legacy-platform-hash" phx-hook="LegacyPlatformHash" hidden></div>
      <div class="admHub">
        <section :for={group <- @groups} class="admHubGroup" aria-labelledby={"hub-#{group.id}"}>
          <h2 id={"hub-#{group.id}"}>{group.label}</h2>
          <div class="admHubGrid">
            <.link :for={link <- group.links} class="admHubCard" navigate={link.href}>
              <span class="admHubCardTop">
                <span class="admHubCardTitle">
                  <span :if={link.icon} class="admHubIcon" aria-hidden="true"><.icon name={link.icon} /></span>
                  <strong>{link.label}</strong>
                </span>
                <%= if state = @status[link.href] do %>
                  <.status_pill tone={state.tone}>{state.label}</.status_pill>
                <% else %>
                  <span class="admHubArrow" aria-hidden="true">→</span>
                <% end %>
              </span>
              <span class="admHubDesc">{link.description}</span>
            </.link>
          </div>
        </section>
      </div>
      <p class="fieldHint admHubFoot">
        {dgettext("settings", "Your password, two-factor and personal notifications:")}
        <.link class="link" navigate="/security">{dgettext("settings", "Security")}</.link>
        · <.link class="link" navigate="/settings/mobile">{dgettext("settings", "Connect mobile app")}</.link>
        · <.link class="link" navigate="/notification-settings">{dgettext("settings", "My notifications")}</.link>
      </p>
    </Layouts.settings>
    """
  end
end
