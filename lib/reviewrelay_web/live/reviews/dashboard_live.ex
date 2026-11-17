defmodule ReviewRelayWeb.DashboardLive do
  @moduledoc """
  Dashboard `/` (`src/app/page.tsx`): KPI tiles from the work-queue summary, "up next" (focus-mode order), active
  incidents, app health strip, admin backup reminder with the backup download and the admin "Fetch reviews" action
  (`/api/reviews/poll`).

  Onboarding (Settings area): admins are redirected to `/onboarding` once while required steps are open
  (`ReviewRelay.Onboarding.claim_redirect/3`); without apps the full setup card replaces the overview, afterwards the
  compact strip sits on top. Editors and viewers get the personal welcome card until they dismiss it
  (`welcome_dismiss` → `ReviewRelay.Onboarding.dismiss_welcome/2`). Admins also see the configuration warnings
  (`ReviewRelay.Settings.ConfigStatus.warnings/2`).
  """
  use ReviewRelayWeb, :live_view

  import ReviewRelayWeb.ReviewComponents
  import ReviewRelayWeb.ReviewsLive.Helpers

  alias ReviewRelay.Auth.Access
  alias ReviewRelay.Onboarding
  alias ReviewRelay.Reviews.{Dashboard, Display, InboxZero, Poller, WorkQueue}
  alias ReviewRelay.Tenancy
  alias ReviewRelayWeb.{Format, UILabels}

  @impl true
  def mount(_params, _session, socket) do
    actor = actor(socket)
    setup = if actor.role == "admin", do: Onboarding.summary(actor.tenant_id, actor.user_id)

    if setup && Onboarding.claim_redirect(actor.tenant_id, actor.user_id, setup) do
      {:ok, push_navigate(socket, to: "/onboarding")}
    else
      {:ok,
       socket
       |> assign(page_title: ReviewRelayWeb.I18n.tr(socket.assigns.locale, "Übersicht", "Overview"), polling: false)
       |> load()}
    end
  end

  defp load(socket) do
    actor = actor(socket)
    admin = actor.role == "admin"
    can_edit = Access.can_edit_reviews?(actor)
    visible_apps = ReviewRelay.Reviews.App |> Ash.read!(Tenancy.opts(actor))
    any_apps = admin or Ash.exists?(ReviewRelay.Reviews.App, Tenancy.system_opts(actor.tenant_id))
    has_apps = visible_apps != []

    setup = if admin, do: Onboarding.summary(actor.tenant_id, actor.user_id)

    welcome =
      if not admin and not Onboarding.welcome_dismissed?(actor.tenant_id, actor.user_id),
        do: %{secured: Onboarding.user_account_secured?(actor.tenant_id, actor.user_id)}

    assign(socket,
      admin: admin,
      can_edit: can_edit,
      setup: setup,
      setup_active: setup != nil and not setup.dismissed and not setup.required_complete,
      store_connected: is_nil(setup) or match?([%{done: true} | _], setup.steps),
      welcome: welcome,
      warnings:
        if(admin, do: ReviewRelay.Settings.ConfigStatus.warnings(actor.tenant_id, socket.assigns.locale), else: []),
      step_up_active: admin and ReviewRelay.Settings.Contracts.step_up_active?(actor),
      has_apps: has_apps,
      tenant_has_apps: any_apps,
      summary: WorkQueue.summary(actor),
      up_next: if(can_edit and has_apps, do: InboxZero.queue(actor, 5), else: []),
      incidents: if(has_apps, do: Dashboard.active_incidents(actor, 3), else: %{rows: [], total: 0}),
      health: if(has_apps, do: Dashboard.app_health(actor), else: []),
      backup: if(admin and has_apps, do: Dashboard.backup_reminder(actor.tenant_id), else: nil),
      now: DateTime.utc_now()
    )
  end

  @impl true
  def handle_event("welcome_dismiss", _params, socket) do
    actor = actor(socket)
    Onboarding.dismiss_welcome(actor.tenant_id, actor.user_id)
    {:noreply, assign(socket, welcome: nil)}
  end

  def handle_event("poll_now", _params, socket) do
    if socket.assigns.admin do
      tenant_id = tenant_id(socket)

      {:noreply,
       socket |> assign(polling: true) |> start_async(:poll, fn -> Poller.poll_tenant(tenant_id, manual: true) end)}
    else
      {:noreply, socket}
    end
  end

  @impl true
  def handle_async(:poll, {:ok, {:ok, %{app_store: %{failed: apple}, google_play: %{failed: google}}}}, socket)
      when apple > 0 or google > 0 do
    stores =
      [apple > 0 && "App Store (#{apple})", google > 0 && "Google Play (#{google})"]
      |> Enum.filter(& &1)
      |> Enum.join(", ")

    {:noreply,
     socket
     |> assign(polling: false)
     |> flash(
       :error,
       {"Nicht alle Apps konnten abgefragt werden: #{stores}.", "Not all apps could be fetched: #{stores}."},
       {"Details stehen unter Store-Konten beim jeweiligen Konto und auf der Seite der App.",
        "See the affected account under Store accounts and the app's page for details."}
     )
     |> load()}
  end

  def handle_async(:poll, {:ok, {:ok, %{skipped: :locked}}}, socket) do
    {:noreply,
     socket
     |> assign(polling: false)
     |> flash(:info, {"Ein Abruf läuft bereits.", "A fetch is already running."})}
  end

  def handle_async(:poll, {:ok, _}, socket) do
    {:noreply,
     socket
     |> assign(polling: false)
     |> flash(:info, {"Alle Stores wurden auf neue Reviews geprüft.", "All stores were checked for new reviews."})
     |> load()}
  end

  def handle_async(:poll, {:exit, _}, socket) do
    {:noreply,
     socket
     |> assign(polling: false)
     |> flash(
       :error,
       # The pass covers both stores and the publish reconciliation: no store is named.
       {"Der Abruf neuer Reviews ist fehlgeschlagen. Bitte später erneut versuchen.",
        "Fetching new reviews failed. Please try again later."}
     )}
  end

  defp overdue_tone(%{overdue: overdue}) when overdue > 0, do: "bad"
  defp overdue_tone(%{due_soon: soon}) when soon > 0, do: "warn"
  defp overdue_tone(_), do: "default"

  defp health_tone(nil), do: "neutral"
  defp health_tone(score) when score >= 75, do: "good"
  defp health_tone(score) when score >= 50, do: "warn"
  defp health_tone(_), do: "bad"

  defp tiles(assigns) do
    s = assigns.summary
    l = assigns.locale
    t = fn de, en -> ReviewRelayWeb.I18n.tr(l, de, en) end

    [
      %{
        key: "open",
        label: t.("Offen", "Open"),
        value: s.open,
        hint:
          if(s.new > 0,
            do: t.("davon #{s.new} neu", "#{s.new} of them new"),
            else: t.("Keine neuen Reviews", "No new reviews")
          ),
        href: "/reviews?scope=open",
        tone: "default"
      },
      %{
        key: "overdue",
        label: t.("Überfällig (SLA)", "Overdue (SLA)"),
        value: s.overdue,
        hint:
          cond do
            s.due_soon > 0 -> t.("#{s.due_soon} in den nächsten 2 Std. fällig", "#{s.due_soon} due within 2 h")
            s.overdue > 0 -> t.("Zuerst bearbeiten", "Handle these first")
            true -> t.("Alles im Zeitplan", "Everything on track")
          end,
        href: "/reviews?scope=overdue",
        tone: overdue_tone(s)
      },
      if(assigns.can_edit,
        do: %{
          key: "mine",
          label: t.("Mir zugewiesen", "Assigned to me"),
          value: s.mine,
          hint:
            if(s.unassigned > 0,
              do: t.("#{s.unassigned} noch nicht zugewiesen", "#{s.unassigned} still unassigned"),
              else: t.("Offene Reviews mit dir als Zuständige:r", "Open reviews you own")
            ),
          href: "/reviews?scope=mine",
          tone: if(s.mine > 0, do: "accent", else: "default")
        },
        else: %{
          key: "unassigned",
          label: t.("Nicht zugewiesen", "Unassigned"),
          value: s.unassigned,
          hint: t.("Noch ohne Zuständige:n", "Nobody owns these yet"),
          href: "/reviews?scope=unassigned",
          tone: "default"
        }
      ),
      if(assigns.admin,
        do: %{
          key: "approval",
          label: t.("Warten auf Freigabe", "Awaiting approval"),
          value: s.awaiting_approval,
          hint:
            if(s.awaiting_approval > 0,
              do: t.("Auf deine Entscheidung wartend", "Waiting for your decision"),
              else: t.("Nichts zu prüfen", "Nothing to review")
            ),
          href: "/approvals",
          tone: if(s.awaiting_approval > 0, do: "warn", else: "default")
        },
        else: %{
          key: "published",
          label: t.("Veröffentlicht", "Published"),
          value: s.published,
          hint:
            if(s.pending_publish > 0,
              do: t.("#{s.pending_publish} werden gerade gesendet", "#{s.pending_publish} being sent"),
              else: t.("Beantwortete Reviews", "Answered reviews")
            ),
          href: "/reviews?scope=all&status=published",
          tone: "default"
        }
      )
    ]
  end

  @impl true
  def render(assigns) do
    assigns = assign(assigns, tiles: tiles(assigns))

    ~H"""
    <Layouts.app
      flash={@flash}
      current_actor={@current_actor}
      nav_counts={@nav_counts}
      current_path={@current_path}
      locale={@locale}
      theme={@theme}
      main_class="dbPage"
    >
      <.page_header
        title={tx("Übersicht", "Overview")}
        description={
          if @current_actor.role == "viewer",
            do:
              tx(
                "Lage deiner Apps auf einen Blick – offene Reviews, Fristen und aktive Probleme.",
                "Your apps at a glance – open reviews, deadlines and active issues."
              ),
            else:
              tx(
                "Was heute ansteht: offene Reviews, Fristen und Auffälligkeiten deiner Apps.",
                "What needs doing today: open reviews, deadlines and issues across your apps."
              )
        }
      >
        <:actions :if={@has_apps}>
          <button :if={@admin and @store_connected} class="button secondary" phx-click="poll_now" disabled={@polling}>{tx(
            "Reviews abrufen",
            "Fetch reviews"
          )}</button>
          <.link :if={@can_edit and @summary.open > 0} class="button" navigate="/reviews/inbox-zero">{tx(
            "Fokusmodus starten",
            "Start focus mode"
          )}</.link>
        </:actions>
      </.page_header>

      <details :if={@warnings != []} class="dbConfig">
        <summary>
          <span aria-hidden="true">⚠</span>{if length(@warnings) == 1,
            do: tx("1 Konfigurationshinweis", "1 configuration notice"),
            else: tx("%{count} Konfigurationshinweise", "%{count} configuration notices", count: length(@warnings))}
        </summary>
        <div class="dbConfigBody">
          <p>
            {tx(
              "Diese Einstellungen können zu Fehlern oder Datenverlust führen.",
              "These settings may cause errors or data loss."
            )}
          </p>
          <div :for={warning <- @warnings}><strong>{warning.title}</strong><span>{warning.detail}</span></div>
        </div>
      </details>

      <ReviewRelayWeb.SettingsComponents.welcome_card
        :if={@welcome}
        name={first_name(@current_user)}
        role={if @current_actor.role == "editor", do: "editor", else: "viewer"}
        secured={@welcome.secured}
        has_apps={@has_apps}
        tenant_has_apps={@tenant_has_apps}
      />

      <%= if @setup && @setup_active && !@has_apps do %>
        <ReviewRelayWeb.SettingsComponents.setup_card summary={@setup} />
      <% end %>

      <%= if !@has_apps and !(@setup && @setup_active) do %>
        <div class="card">
          <%= if @admin do %>
            <.empty_state
              icon="store"
              title={tx("Noch keine App verbunden", "No app connected yet")}
              text={
                tx(
                  "Verbinde App Store Connect oder Google Play und übernimm deine Apps – danach erscheinen hier offene Reviews, Fristen und Probleme.",
                  "Connect App Store Connect or Google Play and import your apps – open reviews, deadlines and issues then appear here."
                )
              }
            >
              <:action>
                <.link class="button" navigate="/onboarding">{tx("Store verbinden", "Connect a store")}</.link>
              </:action>
            </.empty_state>
          <% else %>
            <.empty_state
              icon="apps"
              title={tx("Noch keine Apps für dich freigegeben", "No apps shared with you yet")}
              text={
                if @tenant_has_apps,
                  do:
                    tx(
                      "Bitte einen Administrator, dir unter Benutzer & Zugriffe Apps zuzuweisen. Danach siehst du hier deine Arbeit.",
                      "Ask an administrator to assign apps to you under Users & access. Your work then shows up here."
                    ),
                  else:
                    tx(
                      "Es ist noch kein Store verbunden. Sobald ein Administrator die Einrichtung abgeschlossen hat, erscheinen hier die Reviews.",
                      "No store is connected yet. Reviews appear here once an administrator has completed the setup."
                    )
              }
            />
          <% end %>
        </div>
      <% end %>

      <%= if @has_apps do %>
        <ReviewRelayWeb.SettingsComponents.setup_strip :if={@setup && Onboarding.visible?(@setup)} summary={@setup} />

        <section aria-labelledby="kpi-title" class="dbKpis">
          <h2 id="kpi-title" class="srOnly">{tx("Kennzahlen", "Key figures")}</h2>
          <.stat_grid>
            <.stat_tile
              :for={tile <- @tiles}
              label={tile.label}
              value={tile.value}
              hint={tile.hint}
              href={tile.href}
              tone={tile.tone}
            />
          </.stat_grid>
        </section>

        <div class={["dbColumns", !@can_edit && "dbSingle"]}>
          <section :if={@can_edit} class="card flush dbPanel" aria-labelledby="next-title">
            <div class="dbPanelHead">
              <h2 id="next-title">{tx("Als Nächstes", "Up next")}</h2>
              <.link :if={@up_next != []} navigate="/reviews/inbox-zero">{tx(
                "Im Fokusmodus bearbeiten",
                "Work in focus mode"
              )} →</.link>
            </div>
            <%= if @up_next != [] do %>
              <ol class="dbList">
                <li :for={review <- @up_next} class="dbItem">
                  <.link navigate={"/reviews/#{review.id}"}>
                    <span class="dbItemText"><.stars rating={review.rating} locale={@locale} /><span>{case Display.excerpt(
                                                                                                             review,
                                                                                                             120
                                                                                                           ) do
                      "" -> tx("Review ohne Text", "Review without text")
                      text -> text
                    end}</span></span>
                    <span class="dbItemSide">
                      <.sla_tag status={review.status} sla_due_at={review.sla_due_at} locale={@locale} now={@now} />
                      <.review_status status={review.status} locale={@locale} />
                    </span>
                    <span class="dbItemMeta">
                      {review.app && review.app.name} · {Display.review_store_name(review)}{if review.territory,
                        do: " · #{review.territory}"} ·
                      <.rel_time value={review.apple_created_at || review.created_at} locale={@locale} now={@now} />{cond do
                        review.assigned_user_id == @current_actor.user_id ->
                          " · " <> tx("dir zugewiesen", "assigned to you")

                        review.assigned_user_id ->
                          " · " <> tx("zugewiesen", "assigned")

                        true ->
                          ""
                      end}
                    </span>
                  </.link>
                </li>
              </ol>
            <% else %>
              <.empty_state
                compact
                icon="check"
                title={
                  if @summary.all > 0,
                    do: tx("Alles erledigt", "All caught up"),
                    else: tx("Noch keine Reviews", "No reviews yet")
                }
                text={
                  cond do
                    @summary.all > 0 ->
                      tx(
                        "Gerade wartet kein offener Review auf eine Entscheidung.",
                        "No open review is waiting for a decision right now."
                      )

                    @admin ->
                      tx(
                        "Rufe die ersten Reviews ab, sobald deine Apps übernommen sind.",
                        "Fetch the first reviews once your apps are imported."
                      )

                    true ->
                      tx(
                        "Sobald neue Reviews eingehen, erscheinen sie hier.",
                        "New reviews will appear here as they come in."
                      )
                  end
                }
              >
                <:action :if={@summary.all > 0}>
                  <.link class="button secondary sm" navigate="/reviews?scope=all">{tx(
                    "Alle Reviews ansehen",
                    "View all reviews"
                  )}</.link>
                </:action>
              </.empty_state>
            <% end %>
          </section>

          <section class="card flush dbPanel" aria-labelledby="incidents-title">
            <div class="dbPanelHead">
              <h2 id="incidents-title">
                {tx("Aktive Probleme", "Active issues")}<span :if={@incidents.total > 0} class="count dbCount">{@incidents.total}</span>
              </h2>
              <.link :if={@incidents.total > 0} navigate="/intelligence">{tx("Alle Probleme", "All issues")} →</.link>
            </div>
            <%= if @incidents.rows != [] do %>
              <ul class="dbList">
                <li :for={incident <- @incidents.rows} class="dbItem">
                  <.link navigate={"/intelligence/incidents/#{incident.id}"}>
                    <span class="dbItemText"><span>{incident.title}</span></span>
                    <span class="dbItemSide"><.status_pill tone={
                      if incident.severity == "critical", do: "bad", else: "warn"
                    }>
                      {UILabels.severity_label(incident.severity, @locale)}
                    </.status_pill></span>
                    <span class="dbItemMeta">
                      {incident.app && incident.app.name}{if incident.app_version, do: " · v#{incident.app_version}"} · {review_count(
                        incident.review_count
                      )} · {UILabels.workflow_state_label(
                        incident.status,
                        @locale
                      )} · <.rel_time value={incident.updated_at} locale={@locale} now={@now} />
                    </span>
                  </.link>
                </li>
              </ul>
            <% else %>
              <.empty_state
                compact
                icon="check"
                title={tx("Keine aktiven Probleme", "No active issues")}
                text={
                  tx(
                    "ReviewRelay meldet hier gehäufte Beschwerden zu einem Thema oder einer Version.",
                    "ReviewRelay reports clusters of complaints about one topic or version here."
                  )
                }
              />
            <% end %>
          </section>
        </div>

        <section :if={@health != []} class="dbHealth" aria-labelledby="health-title">
          <div class="dbSectionHead">
            <h2 id="health-title">{tx("Zustand deiner Apps", "App health")}</h2>
            <p>
              {tx(
                "Gesundheitswert aus Bewertungen, Beschwerden, Problemen und SLA der letzten 30 Tage (0–100).",
                "Health score from ratings, complaints, issues and SLA over the last 30 days (0–100)."
              )}
            </p>
          </div>
          <ul class="dbHealthList">
            <li :for={app <- @health}>
              <.link
                class={"card dbHealthItem dbHealth-#{health_tone(app.score)}"}
                navigate={"/reviews?app=#{URI.encode_www_form(app.app_id)}"}
              >
                <span class="dbHealthName">{app.name}</span>
                <span class="dbHealthScore"><strong>{app.score || "—"}</strong><small :if={app.score}>/100</small></span>
                <span class="dbHealthBar" aria-hidden="true"><span style={"width: #{app.score || 0}%"}></span></span>
                <span class="dbHealthMeta">
                  {if is_nil(app.score), do: tx("Wird noch berechnet", "Not calculated yet") <> " · "}{open_count(
                    app.open_reviews
                  )}{if app.active_incidents > 0,
                    do:
                      " · " <>
                        if(app.active_incidents == 1,
                          do: tx("1 Problem", "1 issue"),
                          else: tx("%{count} Probleme", "%{count} issues", count: app.active_incidents)
                        )}
                </span>
              </.link>
            </li>
          </ul>
        </section>

        <section :if={@backup} class="card dbBackup" aria-labelledby="backup-title">
          <div class="dbBackupText">
            <h2 id="backup-title">
              {if @backup.kind == :external_error,
                do: tx("Externe Datensicherung fehlgeschlagen", "External backup failed"),
                else: tx("Datensicherung empfohlen", "Backup recommended")}
            </h2>
            <p>
              {case @backup.kind do
                :external_error ->
                  tx(
                    "Die letzte automatische Sicherung konnte nicht abgelegt werden. Prüfe das Sicherungsziel.",
                    "The last automatic backup could not be stored. Check the backup target."
                  )

                :external_stale ->
                  tx(
                    "Die automatische Sicherung ist älter als drei Tage.",
                    "The automatic backup is older than three days."
                  )

                _ ->
                  tx(
                    "In den letzten 30 Tagen wurde keine Sicherung heruntergeladen und kein automatisches Sicherungsziel ist eingerichtet.",
                    "No backup was downloaded in the last 30 days and no automatic backup target is set up."
                  )
              end}{if @backup.last_backup_at,
                do: " #{tx("Letzte Sicherung", "Last backup")}: #{Format.date_time(@backup.last_backup_at, @locale)}."}
            </p>
            <.link navigate="/settings/backups">{tx("Sicherungseinstellungen öffnen", "Open backup settings")} →</.link>
          </div>
          <div class="dbBackupAction">
            <ReviewRelayWeb.SettingsComponents.backup_button
              step_up={!@step_up_active}
              username={@current_user && (@current_user.email || @current_user.username)}
            />
          </div>
        </section>
      <% end %>
    </Layouts.app>
    """
  end

  defp first_name(user) do
    (user.display_name || to_string(user.username)) |> String.split(~r/\s+/, trim: true) |> List.first() || ""
  end

  defp review_count(count), do: tx("%{count} Reviews", "%{count} reviews", count: count)
  defp open_count(count), do: tx("%{count} offen", "%{count} open", count: count)
end
