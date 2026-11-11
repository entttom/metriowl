defmodule ReviewRelayWeb.InsightsLive.Analytics do
  @moduledoc """
  Auswertung (`/analytics`, port of `src/app/analytics/page.tsx`): tabs Überblick (period 7/30/90 days), Berichte and
  Team & KI-Kosten (admins). Admins refresh the reports with `insights_run` (former `POST /api/platform`).
  """
  use ReviewRelayWeb, :live_view

  import ReviewRelayWeb.InsightsComponents

  alias ReviewRelay.Insights.{Analyst, AnalyticsData, InsightEngine, SQL}

  @periods [7, 30, 90]
  @day 86_400_000

  # Former /insights section anchors → the tab that now holds them.
  @legacy_hashes %{
    "this-week" => "/analytics?tab=overview#apps-compared",
    "fix-verification" => "/analytics?tab=reports",
    "feature-signals" => "/feedback?tab=features"
  }

  @impl true
  def mount(_params, _session, socket) do
    {:ok, assign(socket, page_title: dgettext("insights", "Analytics"), legacy_hashes: Jason.encode!(@legacy_hashes))}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    actor = socket.assigns.current_actor
    admin? = ReviewRelay.Actor.admin?(actor)
    period = params |> one("period") |> Integer.parse() |> period()
    raw_tab = one(params, "tab")
    tab = if raw_tab in ["overview", "reports", "team"] and (raw_tab != "team" or admin?), do: raw_tab, else: "overview"

    socket =
      socket
      |> assign(period: period, tab: tab, is_admin: admin?)
      |> load(tab)

    {:noreply, socket}
  end

  defp one(params, key) do
    case Map.get(params, key) do
      [value | _] when is_binary(value) -> value
      value when is_binary(value) -> value
      _ -> ""
    end
  end

  defp period({n, ""}) when n in @periods, do: n
  defp period(_), do: 30

  defp load(socket, "overview") do
    %{current_actor: actor, period: period, locale: locale, is_admin: admin?} = socket.assigns
    tenant_id = actor.tenant_id
    app_rows = apps(tenant_id, actor)
    ids = Enum.map(app_rows, & &1.id)
    visible = MapSet.new(ids)

    trends =
      tenant_id
      |> ReviewRelay.Intelligence.Analytics.detect_trends()
      |> Enum.filter(&MapSet.member?(visible, &1.app_id))
      |> Enum.sort_by(&if(&1.severity == "critical", do: 0, else: 1))
      |> Enum.map(
        &%{
          &1
          | title: ReviewRelayWeb.IntelI18n.text(&1.title, locale),
            detail: ReviewRelayWeb.IntelI18n.text(&1.detail, locale)
        }
      )

    bucket_days = if period == 7, do: 1, else: 7
    bucket_count = %{7 => 14, 30 => 12, 90 => 26}[period]
    end_ms = Date.utc_today() |> NaiveDateTime.new!(~T[23:59:59.999]) |> SQL.ms()

    buckets =
      for i <- 0..(bucket_count - 1) do
        to_ms = end_ms - (bucket_count - 1 - i) * bucket_days * @day
        from_ms = to_ms - bucket_days * @day
        %{from_ms: from_ms, to_ms: to_ms, from: naive(from_ms), to: naive(to_ms)}
      end

    # analyticsPageData belongs to Intelligence (`ReviewRelay.Intelligence.Analytics.page_data/4`, buckets in ms).
    data =
      ReviewRelay.Intelligence.Analytics.page_data(
        tenant_id,
        ids,
        period,
        Enum.map(buckets, &%{from: &1.from_ms, to: &1.to_ms})
      )

    %{weekly: weekly, incidents: incidents} = AnalyticsData.weekly_and_incidents(tenant_id, ids)

    assign(socket,
      ov: %{
        is_admin: admin?,
        period: period,
        app_rows: app_rows,
        trends: trends,
        data: data,
        buckets: buckets,
        bucket_days: bucket_days,
        bucket_count: bucket_count,
        weekly: weekly,
        incidents: incidents
      }
    )
  end

  defp load(socket, "reports") do
    actor = socket.assigns.current_actor
    app_rows = apps(actor.tenant_id, actor)
    ids = Enum.map(app_rows, & &1.id)

    assign(socket,
      rp: %{
        is_admin: socket.assigns.is_admin,
        app_rows: app_rows,
        issues: if(ids == [], do: [], else: AnalyticsData.fixed_known_issues(actor.tenant_id, ids)),
        reports: if(ids == [], do: [], else: InsightEngine.list_reports(actor.tenant_id, 200, ids))
      }
    )
  end

  defp load(socket, "team") do
    actor = socket.assigns.current_actor
    ids = actor.tenant_id |> apps(actor) |> Enum.map(& &1.id)

    report =
      if ids == [],
        do: nil,
        else: actor.tenant_id |> InsightEngine.list_reports(200, ids) |> Enum.find(&(&1["type"] == "team_quality"))

    # aiCostDashboard belongs to AI (`ReviewRelay.AI.Usage.cost_dashboard/1`, admin actor; the tab is admin-only).
    assign(socket, team: %{report: report, cost: ReviewRelay.AI.Usage.cost_dashboard(actor)})
  end

  defp naive(ms), do: ms |> DateTime.from_unix!(:millisecond) |> DateTime.to_naive()

  defp apps(tenant_id, actor) do
    ids = Analyst.allowed_app_ids(tenant_id, actor)

    SQL.run(tenant_id, fn ->
      ReviewRelay.Repo.query!("SELECT id,name FROM apps WHERE id=ANY($1) ORDER BY name,id", [ids])
      |> SQL.rows()
      |> Enum.map(&%{id: &1["id"], name: &1["name"]})
    end)
  end

  @impl true
  def handle_event("insights_run", _params, socket) do
    if socket.assigns.is_admin do
      InsightEngine.run(socket.assigns.current_actor.tenant_id)

      {:noreply,
       socket
       |> put_flash(:info, dgettext("insights", "Insights and reports recalculated."))
       |> push_patch(to: "/analytics?tab=reports")}
    else
      {:noreply, put_flash(socket, :error, dgettext("insights", "Admin permission required."))}
    end
  end

  defp tab_items(assigns) do
    keep = %{period: if(assigns.period == 30, do: nil, else: assigns.period)}

    [
      %{key: "overview", href: tab_href("/analytics", nil, keep), label: dgettext("insights", "Overview")},
      %{key: "reports", href: tab_href("/analytics", "reports", keep), label: dgettext("insights", "Reports")}
    ] ++
      if assigns.is_admin,
        do: [%{key: "team", href: tab_href("/analytics", "team", keep), label: dgettext("insights", "Team & AI cost")}],
        else: []
  end

  @impl true
  def render(assigns) do
    assigns = assign(assigns, tabs: tab_items(assigns), periods: @periods)

    ~H"""
    <Layouts.app
      flash={@flash}
      current_actor={@current_actor}
      nav_counts={@nav_counts}
      current_path={@current_path}
      locale={@locale}
      theme={@theme}
    >
      <div class="ixPage">
        <.page_header
          title={dgettext("insights", "Analytics")}
          description={
            dgettext(
              "insights",
              "Ratings, response performance, topics and reports – compared with the previous period."
            )
          }
        >
          <:actions :if={@tab == "overview"}>
            <nav class="segmented" aria-label={dgettext("insights", "Period")}>
              <.link
                :for={p <- @periods}
                patch={tab_href("/analytics", nil, %{period: if(p == 30, do: nil, else: p)})}
                aria-current={if p == @period, do: "page"}
              >
                {dgettext("insights", "%{count} days", count: p)}
              </.link>
            </nav>
          </:actions>
          <:actions :if={@tab == "reports" and @is_admin}>
            <button
              type="button"
              class="button secondary sm"
              phx-click="insights_run"
              phx-disable-with={dgettext("insights", "Refresh reports")}
            >
              {dgettext("insights", "Refresh reports")}
            </button>
          </:actions>
        </.page_header>
        <.tabs items={@tabs} current={@tab} label={dgettext("insights", "Analytics sections")} />
        <.overview :if={@tab == "overview"} ov={@ov} locale={@locale} />
        <.reports :if={@tab == "reports"} rp={@rp} locale={@locale} />
        <.team :if={@tab == "team"} team={@team} locale={@locale} />
        <div id="ix-legacy-hash" phx-hook="InsightsLegacyHashRedirect" data-map={@legacy_hashes} hidden></div>
      </div>
    </Layouts.app>
    """
  end
end
