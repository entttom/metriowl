defmodule MetriOwlWeb.DashboardLive do
  @moduledoc """
  Dashboard `/` (`src/app/page.tsx`): KPI tiles from the work-queue summary, "up next" (focus-mode order), active
  incidents, app health strip, admin backup reminder with the backup download and the admin "Fetch reviews" action
  (`/api/reviews/poll`).

  Onboarding (Settings area): admins are redirected to `/onboarding` once while required steps are open
  (`MetriOwl.Onboarding.claim_redirect/3`); without apps the full setup card replaces the overview, afterwards the
  compact strip sits on top. Editors and viewers get the personal welcome card until they dismiss it
  (`welcome_dismiss` → `MetriOwl.Onboarding.dismiss_welcome/2`). Admins also see the configuration warnings
  (`MetriOwl.Settings.ConfigStatus.warnings/2`).

  The overview is personal (`MetriOwl.Sales.HomeViews`): its blocks (`MetriOwl.Sales.DashboardLayout`, scope
  `:home`) can be moved, resized, collapsed and hidden in the customise mode, chart blocks added, configured, removed
  or pinned from `/sales`; team templates (admins publish them and mark one as the default for new members) and the
  built-in presets replace the arrangement. Financial actors also get the earnings, the monthly goal and the top apps
  (`MetriOwlWeb.SalesLive.HomeBlocks`), loaded in the background; the money mode (`amounts`) is part of the view.
  """
  use MetriOwlWeb, :live_view

  import MetriOwlWeb.ReviewComponents
  import MetriOwlWeb.ReviewsLive.Helpers
  import MetriOwlWeb.SalesComponents, only: [async_boundary: 1]

  alias MetriOwl.Auth.Access
  alias MetriOwl.Onboarding
  alias MetriOwl.Reviews.{Dashboard, Display, InboxZero, Poller, WorkQueue}
  alias MetriOwl.Sales
  alias MetriOwl.Sales.{Charts, DashboardLayout, HomeViews}
  alias MetriOwl.Tenancy
  alias MetriOwlWeb.{Format, I18n, UILabels}
  alias MetriOwlWeb.SalesLive.{Board, ChartBlock, HomeBlocks, State}

  @money_blocks ~w(earnings goal top_apps)

  @impl true
  def mount(_params, _session, socket) do
    actor = actor(socket)
    setup = if actor.role == "admin", do: Onboarding.summary(actor.tenant_id, actor.user_id)

    if setup && Onboarding.claim_redirect(actor.tenant_id, actor.user_id, setup) do
      {:ok, push_navigate(socket, to: "/onboarding")}
    else
      view = HomeViews.ensure(actor, socket.assigns.locale)

      {:ok,
       socket
       |> assign(page_title: MetriOwlWeb.I18n.tr(socket.assigns.locale, "Übersicht", "Overview"), polling: false)
       |> assign(
         view: view,
         home_layout: HomeViews.layout(view),
         amounts: HomeViews.amounts(view),
         home_templates: HomeViews.templates(actor),
         editing: false,
         financial?: Sales.Access.financial?(actor),
         target: Sales.Preferences.target_currency(actor),
         chart_ui: %{}
       )
       |> assign_new(:sales_data, fn -> Phoenix.LiveView.AsyncResult.ok(%{}) end)
       |> assign_new(:charts, fn -> Phoenix.LiveView.AsyncResult.ok(%{}) end)
       |> load()
       |> load_sales()}
    end
  end

  defp load(socket) do
    actor = actor(socket)
    admin = actor.role == "admin"
    can_edit = Access.can_edit_reviews?(actor)
    visible_apps = MetriOwl.Reviews.App |> Ash.read!(Tenancy.opts(actor))
    any_apps = admin or Ash.exists?(MetriOwl.Reviews.App, Tenancy.system_opts(actor.tenant_id))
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
        if(admin, do: MetriOwl.Settings.ConfigStatus.warnings(actor.tenant_id, socket.assigns.locale), else: []),
      step_up_active: admin and MetriOwl.Settings.Contracts.step_up_active?(actor),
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

  # The sales blocks and the chart blocks that are shown and open load in the background.
  defp load_sales(socket) do
    if socket.assigns.has_apps do
      socket |> load_money() |> load_charts()
    else
      socket
    end
  end

  defp load_money(socket) do
    actor = actor(socket)
    open = DashboardLayout.open_ids(socket.assigns.home_layout)
    on? = &(&1 in available(socket.assigns) and MapSet.member?(open, &1))
    opts = [amounts: socket.assigns.amounts, target: socket.assigns.target]

    if socket.assigns.financial? and Enum.any?(@money_blocks, on?) do
      assign_async(
        socket,
        :sales_data,
        fn ->
          last = Sales.Home.last_day(actor)
          opts = Keyword.put(opts, :last_day, last)

          {:ok,
           %{
             sales_data: %{
               today: MetriOwl.Notifications.Core.local_today(actor.tenant_id, actor.user_id),
               summary: if(on?.("earnings"), do: Sales.Home.summary(actor, opts)),
               top: if(on?.("top_apps"), do: Sales.Home.top_apps(actor, opts)),
               goal: if(on?.("goal"), do: Sales.Home.goal_progress(actor, opts))
             }
           }}
        end,
        reset: false
      )
    else
      socket
    end
  end

  defp load_charts(socket) do
    actor = actor(socket)
    target = socket.assigns.target
    amounts = socket.assigns.amounts
    ui = socket.assigns.chart_ui

    blocks =
      Enum.filter(socket.assigns.home_layout, &(DashboardLayout.chart?(&1.id) and not &1.hidden and not &1.collapsed))

    if blocks == [] do
      socket
    else
      assign_async(
        socket,
        :charts,
        fn ->
          {:ok,
           %{
             charts:
               Map.new(blocks, fn block ->
                 state = Map.get(ui, block.id, %{})

                 {block.id,
                  Charts.build(actor, chart_filters(actor, block, amounts), block.settings,
                    target: target,
                    currency: state[:currency],
                    hidden: state[:hidden] || []
                  )}
               end)
           }}
        end,
        reset: false
      )
    end
  end

  # A chart on the overview covers the last n days of its `period` setting, all accessible apps.
  defp chart_filters(actor, block, amounts) do
    period = DashboardLayout.setting(block, "period") || 30
    State.parse(%{"period" => Integer.to_string(period), "amounts" => amounts}, actor)
  end

  # Blocks that can be shown to this actor (money only for financial actors; "up next" only for editors).
  defp available(assigns) do
    Enum.reject(DashboardLayout.blocks(:home), fn id ->
      (id in @money_blocks and not assigns.financial?) or (id == "next" and not assigns.can_edit) or
        (id == "backup" and is_nil(assigns.backup)) or (id == "health" and assigns.health == [])
    end)
  end

  defp change_layout(socket, layout) do
    layout = DashboardLayout.normalize(layout, :home)

    socket =
      case socket.assigns.view do
        nil ->
          assign(socket, home_layout: layout)

        view ->
          case HomeViews.save_layout(actor(socket), view, layout) do
            {:ok, view} -> assign(socket, view: view, home_layout: layout)
            {:error, error} -> put_flash(socket, :error, I18n.error_message(error, socket.assigns.locale))
          end
      end

    load_sales(socket)
  end

  defp chart_state(socket, id, fun) do
    assign(socket, chart_ui: Map.update(socket.assigns.chart_ui, id, fun.(%{}), fun))
  end

  defp view_saved(socket, {:ok, view}, message) do
    socket
    |> assign(view: view, home_layout: HomeViews.layout(view), amounts: HomeViews.amounts(view), chart_ui: %{})
    |> put_flash(:info, message)
    |> load_sales()
  end

  defp view_saved(socket, {:error, error}, _message),
    do: put_flash(socket, :error, I18n.error_message(error, socket.assigns.locale))

  @impl true
  def handle_event("customize", _params, socket), do: {:noreply, assign(socket, editing: !socket.assigns.editing)}

  def handle_event("block_toggle", %{"id" => id}, socket) do
    block = DashboardLayout.get(socket.assigns.home_layout, id)

    {:noreply,
     change_layout(socket, DashboardLayout.update(socket.assigns.home_layout, id, %{collapsed: !block.collapsed}))}
  end

  def handle_event("block_width", %{"id" => id, "width" => width}, socket),
    do: {:noreply, change_layout(socket, DashboardLayout.update(socket.assigns.home_layout, id, %{width: width}))}

  def handle_event("block_hide", %{"id" => id}, socket),
    do: {:noreply, change_layout(socket, DashboardLayout.update(socket.assigns.home_layout, id, %{hidden: true}))}

  def handle_event("block_show", %{"id" => id}, socket) do
    layout = socket.assigns.home_layout

    if DashboardLayout.visible_count(layout, available(socket.assigns)) >= DashboardLayout.max_visible() do
      {:noreply, put_flash(socket, :error, I18n.error_message(HomeViews.limit_error(), socket.assigns.locale))}
    else
      {shown, rest} = Enum.split_with(layout, &(&1.id == id))
      {visible, hidden} = Enum.split_with(rest, &(not &1.hidden))
      shown = Enum.map(shown, &%{&1 | hidden: false, collapsed: false})
      {:noreply, change_layout(socket, visible ++ shown ++ hidden)}
    end
  end

  def handle_event("block_move", %{"id" => id, "dir" => dir}, socket) when dir in ["up", "down"] do
    direction = if dir == "up", do: :up, else: :down
    layout = DashboardLayout.move(socket.assigns.home_layout, id, direction, available(socket.assigns))
    {:noreply, change_layout(socket, layout)}
  end

  def handle_event("block_order", %{"ids" => ids}, socket) when is_list(ids),
    do: {:noreply, change_layout(socket, DashboardLayout.reorder(socket.assigns.home_layout, ids))}

  def handle_event("block_setting", %{"block" => id} = params, socket) do
    settings = params |> Map.take(Map.keys(DashboardLayout.settings_spec(id))) |> Map.new()
    {:noreply, change_layout(socket, DashboardLayout.update(socket.assigns.home_layout, id, %{settings: settings}))}
  end

  def handle_event("block_remove", %{"id" => id}, socket) do
    {:noreply,
     socket
     |> assign(chart_ui: Map.delete(socket.assigns.chart_ui, id))
     |> change_layout(DashboardLayout.remove(socket.assigns.home_layout, id))}
  end

  def handle_event("chart_add", _params, socket) do
    settings = %{"metric" => if(socket.assigns.financial?, do: "earnings", else: "downloads"), "period" => 30}

    case DashboardLayout.add_chart(socket.assigns.home_layout, settings, available(socket.assigns)) do
      {:ok, layout, id} ->
        {:noreply, socket |> change_layout(layout) |> push_event("board_scroll_to", %{id: "home-block-#{id}"})}

      {:error, :limit} ->
        {:noreply, put_flash(socket, :error, I18n.error_message(HomeViews.limit_error(), socket.assigns.locale))}
    end
  end

  def handle_event("layout_reset", _params, socket) do
    socket = assign(socket, chart_ui: %{})
    {:noreply, change_layout(socket, DashboardLayout.home_preset("all").layout)}
  end

  def handle_event("chart_toggle", %{"block" => id, "key" => key}, socket) when is_binary(key) do
    socket =
      chart_state(socket, id, fn state ->
        hidden = state[:hidden] || []
        Map.put(state, :hidden, if(key in hidden, do: List.delete(hidden, key), else: [key | hidden]))
      end)

    {:noreply, load_charts(socket)}
  end

  def handle_event("chart_currency", %{"block" => id, "currency" => currency}, socket) when is_binary(currency),
    do: {:noreply, socket |> chart_state(id, &Map.put(&1, :currency, currency)) |> load_charts()}

  def handle_event("chart_day", %{"block" => id, "index" => index}, socket) when is_integer(index) do
    with %{ok?: true, result: charts} <- socket.assigns.charts,
         %{buckets: buckets} <- Map.get(charts, id),
         %{date: _} = bucket <- Enum.at(buckets, index) do
      block = DashboardLayout.get(socket.assigns.home_layout, id)
      actor = actor(socket)

      detail =
        Charts.detail(actor, chart_filters(actor, block, socket.assigns.amounts), block.settings, bucket,
          target: socket.assigns.target
        )

      {:noreply, chart_state(socket, id, &Map.put(&1, :detail, detail))}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("chart_day", _params, socket), do: {:noreply, socket}

  def handle_event("chart_day_close", %{"block" => id}, socket),
    do: {:noreply, chart_state(socket, id, &Map.delete(&1, :detail))}

  def handle_event("home_amounts", %{"amounts" => amounts}, socket) do
    case socket.assigns.view && HomeViews.save_amounts(actor(socket), socket.assigns.view, amounts) do
      {:ok, view} ->
        {:noreply, socket |> assign(view: view, amounts: HomeViews.amounts(view)) |> load_sales()}

      {:error, error} ->
        {:noreply, put_flash(socket, :error, I18n.error_message(error, socket.assigns.locale))}

      nil ->
        {:noreply, socket}
    end
  end

  def handle_event("home_use", %{"from" => from}, socket) when is_binary(from) do
    source =
      case from do
        "preset:" <> key -> {:preset, key}
        "template:" <> id -> {:template, id}
        _ -> nil
      end

    case socket.assigns.view && source && HomeViews.use_template(actor(socket), socket.assigns.view, source) do
      result when is_tuple(result) ->
        {:noreply, view_saved(socket, result, tx("Übersicht übernommen.", "Overview applied."))}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("home_publish", %{"name" => name}, socket) do
    case socket.assigns.view && HomeViews.publish_template(actor(socket), socket.assigns.view, name) do
      {:ok, template} ->
        {:noreply,
         socket
         |> assign(home_templates: HomeViews.templates(actor(socket)))
         |> put_flash(
           :info,
           tx("„%{name}“ ist jetzt eine Team-Vorlage.", "“%{name}” is now a team template.", name: template.name)
         )}

      {:error, error} ->
        {:noreply, put_flash(socket, :error, I18n.error_message(error, socket.assigns.locale))}

      nil ->
        {:noreply, socket}
    end
  end

  def handle_event("home_template_delete", %{"id" => id}, socket) do
    case HomeViews.delete_template(actor(socket), id) do
      :ok ->
        {:noreply,
         socket
         |> assign(home_templates: HomeViews.templates(actor(socket)))
         |> put_flash(:info, tx("Team-Vorlage gelöscht.", "Team template deleted."))}

      {:error, error} ->
        {:noreply, put_flash(socket, :error, I18n.error_message(error, socket.assigns.locale))}
    end
  end

  def handle_event("home_default", %{"id" => id}, socket) do
    case HomeViews.set_default(actor(socket), if(id == "", do: nil, else: id)) do
      :ok ->
        {:noreply,
         socket
         |> assign(home_templates: HomeViews.templates(actor(socket)))
         |> put_flash(
           :info,
           tx("Neue Mitglieder starten mit dieser Übersicht.", "New members start with this overview.")
         )}

      {:error, error} ->
        {:noreply, put_flash(socket, :error, I18n.error_message(error, socket.assigns.locale))}
    end
  end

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
    t = fn de, en -> MetriOwlWeb.I18n.tr(l, de, en) end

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
    available = available(assigns)

    visible =
      Enum.filter(assigns.home_layout, &((&1.id in available or DashboardLayout.chart?(&1.id)) and not &1.hidden))

    assigns =
      assign(assigns,
        tiles: tiles(assigns),
        available: available,
        visible: visible,
        first_id: visible |> List.first() |> then(&(&1 && &1.id)),
        last_id: visible |> List.last() |> then(&(&1 && &1.id))
      )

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

      <MetriOwlWeb.SettingsComponents.welcome_card
        :if={@welcome}
        name={first_name(@current_user)}
        role={if @current_actor.role == "editor", do: "editor", else: "viewer"}
        secured={@welcome.secured}
        has_apps={@has_apps}
        tenant_has_apps={@tenant_has_apps}
      />

      <%= if @setup && @setup_active && !@has_apps do %>
        <MetriOwlWeb.SettingsComponents.setup_card summary={@setup} />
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
        <MetriOwlWeb.SettingsComponents.setup_strip :if={@setup && Onboarding.visible?(@setup)} summary={@setup} />

        <.home_bar
          :if={@view}
          editing={@editing}
          admin={@admin}
          templates={@home_templates}
          financial={@financial?}
          amounts={@amounts}
          target={@target}
          locale={@locale}
        />

        <Board.customize_panel
          :if={@editing}
          id="home-customize-panel"
          layout={@home_layout}
          available={@available}
          titles={&home_title/1}
        />

        <div
          class={["sxBoard dbBoard", @editing && "sxBoardEditing"]}
          id="home-board"
          phx-hook="SalesBoard"
          data-editing={to_string(@editing)}
        >
          <Board.block
            :for={block <- @visible}
            block={block}
            editing={@editing}
            first={block.id == @first_id}
            last={block.id == @last_id}
            titles={&home_title/1}
            id_prefix="home-block"
            financial={@financial?}
            amounts={@amounts}
            home
          >
            <.home_block block={block} {assigns} />
          </Board.block>
        </div>
      <% end %>
    </Layouts.app>
    """
  end

  # ------------------------------------------------------------------------------------------------ blocks

  @doc false
  def home_title("kpis"), do: tx("Kennzahlen", "Key figures")
  def home_title("next"), do: tx("Als Nächstes", "Up next")
  def home_title("incidents"), do: tx("Aktive Probleme", "Active issues")
  def home_title("health"), do: tx("Zustand deiner Apps", "App health")
  def home_title("backup"), do: tx("Datensicherung", "Backup")
  def home_title(id) when id in @money_blocks, do: HomeBlocks.title(id)
  def home_title(other), do: other

  attr :editing, :boolean, required: true
  attr :admin, :boolean, required: true
  attr :templates, :list, required: true
  attr :financial, :boolean, required: true
  attr :amounts, :string, default: nil
  attr :target, :string, required: true
  attr :locale, :string, required: true

  defp home_bar(assigns) do
    ~H"""
    <div class="sxBoardBar dbBoardBar" id="home-bar">
      <form :if={@financial} id="home-amounts" class="dbAmounts" phx-change="home_amounts">
        <label class="sxField">
          <span>{tx("Beträge", "Amounts")}</span>
          <select name="amounts">
            <option value="">{tx("Pro Währung", "Per currency")}</option>
            <option value="converted" selected={@amounts == "converted"}>
              {tx("Umgerechnet in %{currency}", "Converted into %{currency}", currency: @target)}
            </option>
            <option value="payouts" selected={@amounts == "payouts"}>
              {tx("Tatsächliche Auszahlungen", "Actual payouts")}
            </option>
          </select>
        </label>
      </form>
      <div class="sxBoardActions">
        <details class="sxMenu sxMenuEnd" id="home-templates" phx-mounted={JS.ignore_attributes(["open"])}>
          <summary class="button ghost sm">{tx("Vorlagen", "Templates")}</summary>
          <div class="sxMenuPanel">
            <form id="home-use" phx-submit="home_use" class="sxMenuForm">
              <label class="sxField">
                <span>{tx("Übersicht ersetzen durch", "Replace the overview with")}</span>
                <select name="from">
                  <optgroup label={tx("Vorlagen", "Templates")}>
                    <option :for={preset <- DashboardLayout.home_presets()} value={"preset:" <> preset.key}>
                      {HomeViews.preset_name(preset.key, @locale)}
                    </option>
                  </optgroup>
                  <optgroup :if={@templates != []} label={tx("Team-Vorlagen", "Team templates")}>
                    <option :for={t <- @templates} value={"template:" <> t.id}>{t.name}</option>
                  </optgroup>
                </select>
              </label>
              <button
                type="submit"
                class="button secondary sm"
                data-confirm={
                  tx("Die aktuelle Anordnung wird ersetzt. Fortfahren?", "The current arrangement is replaced. Continue?")
                }
              >
                {tx("Übernehmen", "Apply")}
              </button>
            </form>
            <form :if={@admin} id="home-publish" phx-submit="home_publish" class="sxMenuForm sxMenuSection">
              <label class="sxField">
                <span>{tx("Als Team-Vorlage veröffentlichen", "Publish as team template")}</span>
                <input type="text" name="name" maxlength="60" required autocomplete="off" />
              </label>
              <button type="submit" class="button secondary sm">{tx("Veröffentlichen", "Publish")}</button>
            </form>
            <div :if={@admin and @templates != []} class="sxMenuSection">
              <p class="sxFieldLabel">{tx("Team-Vorlagen", "Team templates")}</p>
              <ul class="sxPlainList">
                <li :for={t <- @templates} data-template={t.id}>
                  <span>{t.name}<small :if={t.default_template} class="muted"> · {tx(
                    "Standard für neue Mitglieder",
                    "Default for new members"
                  )}</small></span>
                  <button
                    :if={!t.default_template}
                    type="button"
                    class="button ghost sm"
                    phx-click="home_default"
                    phx-value-id={t.id}
                  >
                    {tx("Als Standard", "Make default")}
                  </button>
                  <button
                    :if={t.default_template}
                    type="button"
                    class="button ghost sm"
                    phx-click="home_default"
                    phx-value-id=""
                  >
                    {tx("Kein Standard", "No default")}
                  </button>
                  <button
                    type="button"
                    class="button ghost sm sxDanger"
                    phx-click="home_template_delete"
                    phx-value-id={t.id}
                    data-confirm={
                      tx("Team-Vorlage „%{name}“ löschen?", "Delete the team template “%{name}”?", name: t.name)
                    }
                  >
                    {tx("Löschen", "Delete")}
                  </button>
                </li>
              </ul>
            </div>
          </div>
        </details>
        <button
          type="button"
          class={["button sm", if(@editing, do: "", else: "secondary")]}
          phx-click="customize"
          aria-pressed={to_string(@editing)}
          id="home-customize"
        >
          <.icon name={if @editing, do: "check", else: "settings"} />
          {if @editing, do: tx("Fertig", "Done"), else: tx("Anpassen", "Customise")}
        </button>
      </div>
    </div>
    """
  end

  defp home_block(%{block: %{id: "kpis"}} = assigns) do
    ~H"""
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
    """
  end

  defp home_block(%{block: %{id: "next"}} = assigns) do
    ~H"""
    <section class="card flush dbPanel" aria-labelledby="next-title">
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
    """
  end

  defp home_block(%{block: %{id: "incidents"}} = assigns) do
    ~H"""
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
              <span class="dbItemSide"><.status_pill tone={if incident.severity == "critical", do: "bad", else: "warn"}>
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
              "MetriOwl meldet hier gehäufte Beschwerden zu einem Thema oder einer Version.",
              "MetriOwl reports clusters of complaints about one topic or version here."
            )
          }
        />
      <% end %>
    </section>
    """
  end

  defp home_block(%{block: %{id: "health"}} = assigns) do
    ~H"""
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
    """
  end

  defp home_block(%{block: %{id: "backup"}} = assigns) do
    ~H"""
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
        <MetriOwlWeb.SettingsComponents.backup_button
          step_up={!@step_up_active}
          username={@current_user && (@current_user.email || @current_user.username)}
        />
      </div>
    </section>
    """
  end

  defp home_block(%{block: %{id: "earnings"}} = assigns) do
    ~H"""
    <.async_boundary :let={data} result={@sales_data}>
      <HomeBlocks.earnings
        :if={data[:summary]}
        summary={data.summary}
        today={data.today}
        locale={@locale}
      />
    </.async_boundary>
    """
  end

  defp home_block(%{block: %{id: "goal"}} = assigns) do
    ~H"""
    <.async_boundary :let={data} result={@sales_data}>
      <HomeBlocks.goal :if={data[:goal]} progress={data.goal} locale={@locale} can_admin={@admin} />
    </.async_boundary>
    """
  end

  defp home_block(%{block: %{id: "top_apps"}} = assigns) do
    ~H"""
    <.async_boundary :let={data} result={@sales_data}>
      <HomeBlocks.top_apps :if={data[:top]} top={data.top} locale={@locale} />
    </.async_boundary>
    """
  end

  defp home_block(%{block: %{id: "chart-" <> _}} = assigns) do
    ~H"""
    <.async_boundary :let={charts} result={@charts}>
      <ChartBlock.chart_block
        :if={Map.get(charts, @block.id)}
        id={"home-chart-#{@block.id}"}
        block_id={@block.id}
        data={Map.get(charts, @block.id)}
        locale={@locale}
        href="/sales"
        detail={@chart_ui |> Map.get(@block.id, %{}) |> Map.get(:detail)}
      />
    </.async_boundary>
    """
  end

  defp home_block(assigns) do
    ~H""
  end

  defp first_name(user) do
    (user.display_name || to_string(user.username)) |> String.split(~r/\s+/, trim: true) |> List.first() || ""
  end

  defp review_count(count), do: tx("%{count} Reviews", "%{count} reviews", count: count)
  defp open_count(count), do: tx("%{count} offen", "%{count} open", count: count)
end
