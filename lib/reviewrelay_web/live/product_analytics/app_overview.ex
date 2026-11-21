defmodule ReviewRelayWeb.ProductAnalyticsLive.AppOverview do
  @moduledoc """
  `/usage/apps/:id`: one shared view of an app – reviews, downloads and revenue (sales area, money only for financial
  actors), active installations and feature adoption (this area) – plus a release analysis: for the newest versions,
  usage before and after the version first appeared, its adoption, new events, and the review figures and topics of
  the same windows. Data from other areas comes only through their interfaces (`ReviewRelay.Public.API.analytics/1`,
  `ReviewRelay.Sales.Metrics.overview/3`, `ReviewRelay.Sales.ReleaseImpact.compare/3`,
  `ReviewRelay.Reviews.Labels.label_counts/4`). Figures that move together are described as such, never as cause and
  effect. An app the actor may not access is a 404.
  """
  use ReviewRelayWeb, :live_view

  import ReviewRelayWeb.ProductAnalyticsComponents
  import ReviewRelayWeb.SalesComponents, only: [async_boundary: 1, money_chips: 1]
  import ReviewRelayWeb.InsightsComponents, only: [section_head: 1, kpi_row: 1, ix_empty: 1]

  alias ReviewRelay.Actor
  alias ReviewRelay.ProductAnalytics.{Query, Signals}
  alias ReviewRelay.Sales.{Access, Metrics, ReleaseImpact}

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    actor = socket.assigns.current_actor

    case Query.accessible_app(actor, id) do
      nil ->
        raise ReviewRelayWeb.ReviewsLive.NotFoundError

      app ->
        {:ok,
         socket
         |> assign(app: app, page_title: app.name, financial?: Access.financial?(actor), is_admin: Actor.admin?(actor))
         |> assign_async(:data, fn -> {:ok, %{data: load(actor, app)}} end)}
    end
  end

  defp load(actor, app) do
    reviews = Enum.find(safe(fn -> ReviewRelay.Public.API.analytics(actor) end, []), &(&1.appId == app.id))

    sales =
      safe(
        fn ->
          filters = Metrics.normalize_filters(%{"apps" => app.id, "period" => "30"}, allowed_app_ids: [app.id])
          Metrics.overview(actor, filters)
        end,
        nil
      )

    releases = releases(actor, app)

    %{
      reviews: reviews,
      sales: sales,
      usage: Signals.app_summary(actor, app.id),
      releases: releases
    }
  end

  # Store releases (release notes) and versions first seen by analytics, newest first, at most 5.
  defp releases(actor, app) do
    store =
      safe(fn -> ReleaseImpact.compare(actor, app.id, window_days: 14, limit: 5) end, [])
      |> Map.new(&{&1.release.version, &1})

    usage_versions = Signals.versions(actor, app.id)

    versions =
      (Map.keys(store) ++ Enum.map(usage_versions, & &1.version))
      |> Enum.uniq()
      |> Enum.map(fn version ->
        usage = Signals.release_usage(actor, app.id, version)
        impact = store[version]
        day = (usage && usage.first_seen) || (impact && impact.release_day)
        %{version: version, day: day, usage: usage, impact: impact}
      end)
      |> Enum.reject(&is_nil(&1.day))
      |> Enum.sort_by(& &1.day, {:desc, Date})
      |> Enum.take(5)

    Enum.map(versions, fn r ->
      Map.put(r, :topics, topics(actor, app.id, r.day))
    end)
  end

  defp topics(actor, app_id, day) do
    before = ReviewRelay.Reviews.Labels.label_counts(actor, app_id, Date.add(day, -14), Date.add(day, -1))
    aft = ReviewRelay.Reviews.Labels.label_counts(actor, app_id, day, Date.add(day, 13))
    before_by = Map.new(before, &{&1.label_id, &1.count})

    aft
    |> Enum.take(5)
    |> Enum.map(fn t -> %{name: t.name, after: t.count, before: Map.get(before_by, t.label_id, 0)} end)
  end

  defp safe(fun, fallback) do
    fun.()
  rescue
    _ -> fallback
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
    >
      <div class="ixPage sxPage paPage">
        <.page_header
          title={@app.name}
          back={%{href: "/usage", label: dgettext("product_analytics", "Product analytics")}}
          description={
            dgettext(
              "product_analytics",
              "Reviews, downloads, revenue and actual usage of this app in one view. Last 30 days."
            )
          }
        >
          <:actions>
            <.link navigate={"/usage?app=#{@app.id}"} class="button ghost sm">{dgettext(
              "product_analytics",
              "Usage details"
            )}</.link>
            <.link navigate={"/reviews?app=#{@app.id}"} class="button ghost sm">{dgettext("product_analytics", "Reviews")}</.link>
            <.link navigate={"/sales/apps/#{@app.id}"} class="button ghost sm">{dgettext("product_analytics", "Sales")}</.link>
          </:actions>
        </.page_header>

        <.async_boundary :let={data} result={@data}>
          <.kpi_row label={dgettext("product_analytics", "This app at a glance")}>
            <.tile
              id="app-rating"
              label={dgettext("product_analytics", "Average rating")}
              value={
                if data.reviews && data.reviews.reviewCount > 0,
                  do: ReviewRelayWeb.Format.num(data.reviews.averageRating, @locale, 2),
                  else: dash()
              }
              locale={@locale}
            >
              <:foot :if={data.reviews}>
                {dgettext("product_analytics", "%{count} reviews in total", count: count(data.reviews.reviewCount, @locale))}
              </:foot>
            </.tile>
            <.tile
              id="app-downloads"
              label={dgettext("product_analytics", "Downloads (30 days)")}
              value={count(data.sales && data.sales.kpis.current[:downloads], @locale)}
              locale={@locale}
            >
              <:foot :if={data.sales && data.sales.kpis.current[:installs]}>
                {dgettext("product_analytics", "%{count} Google Play installs",
                  count: count(data.sales.kpis.current[:installs], @locale)
                )}
              </:foot>
            </.tile>
            <div :if={@financial? and data.sales} class="ixKpi sxTile" id="app-proceeds">
              <span class="ixKpiLabel">{dgettext("product_analytics", "Proceeds (30 days)")}</span>
              <.money_chips money={data.sales.kpis.current[:proceeds]} locale={@locale} />
            </div>
            <.tile
              id="app-active"
              label={dgettext("product_analytics", "Active installations (30 days)")}
              value={count(data.usage && data.usage.active_installations.d30, @locale)}
              term={:active_installations}
              locale={@locale}
            >
              <:foot :if={data.usage}>
                {dgettext("product_analytics", "%{count} in the last 7 days",
                  count: count(data.usage.active_installations.d7, @locale)
                )}
              </:foot>
            </.tile>
            <.tile
              id="app-sessions"
              label={dgettext("product_analytics", "Sessions (30 days)")}
              value={count(data.usage && data.usage.sessions_30d, @locale)}
              term={:sessions}
              locale={@locale}
            />
          </.kpi_row>

          <section class="sxSection" aria-labelledby="app-features-title">
            <.section_head
              id="app-features-title"
              title={dgettext("product_analytics", "Feature adoption")}
              description={definition_text(:feature_share)}
            >
              <:actions>
                <.link navigate={"/usage?tab=features&app=#{@app.id}"} class="button ghost sm">{dgettext(
                  "product_analytics",
                  "Details"
                )}</.link>
              </:actions>
            </.section_head>
            <.ix_empty
              :if={!data.usage or data.usage.features == []}
              compact
              title={dgettext("product_analytics", "No features defined or reported")}
            />
            <div :if={data.usage && data.usage.features != []} class="sxCard">
              <ul class="paBars">
                <li :for={f <- data.usage.features}>
                  <span class="paBarLabel">{f.label}</span>
                  <.share_cell value={f.share_reporting} label={f.label} locale={@locale} />
                  <span class="muted">{dgettext("product_analytics", "%{enabled} of %{reporting}",
                    enabled: count(f.enabled, @locale),
                    reporting: count(f.reporting, @locale)
                  )}</span>
                </li>
              </ul>
            </div>
          </section>

          <section class="sxSection" aria-labelledby="app-releases-title">
            <.section_head
              id="app-releases-title"
              title={dgettext("product_analytics", "Release analysis")}
              description={
                dgettext(
                  "product_analytics",
                  "14 days before and after the first day a version was seen. Figures that change at the same time coincide with the release; they do not prove that it caused the change."
                )
              }
            />
            <.ix_empty
              :if={data.releases == []}
              compact
              title={dgettext("product_analytics", "No releases or app versions known yet")}
            />
            <article :for={r <- data.releases} class="sxCard paRelease" id={"release-#{r.version}"}>
              <h3>
                {dgettext("product_analytics", "Version %{version}", version: r.version)}
                <span class="muted">· {day(r.day, @locale)}</span>
                <span :if={r.usage && !r.usage.window_complete} class="muted">· {dgettext(
                  "product_analytics",
                  "after-window not complete yet"
                )}</span>
              </h3>
              <div class="tableWrap sxTableWrap">
                <table class="compact">
                  <caption class="srOnly">
                    {dgettext("product_analytics", "Before and after version %{version}", version: r.version)}
                  </caption>
                  <thead>
                    <tr>
                      <th scope="col">{dgettext("product_analytics", "Figure")}</th>
                      <th scope="col" class="num">{dgettext("product_analytics", "Before")}</th>
                      <th scope="col" class="num">{dgettext("product_analytics", "After")}</th>
                    </tr>
                  </thead>
                  <tbody>
                    <tr>
                      <th scope="row">{dgettext("product_analytics", "Daily active installations (average)")}</th>
                      <td class="num">{ratio(r.usage && r.usage.before.avg_daily_active, @locale)}</td>
                      <td class="num">{ratio(r.usage && r.usage.after.avg_daily_active, @locale)}</td>
                    </tr>
                    <tr>
                      <th scope="row">{dgettext("product_analytics", "Events per day (average)")}</th>
                      <td class="num">{ratio(r.usage && r.usage.before.avg_daily_events, @locale)}</td>
                      <td class="num">{ratio(r.usage && r.usage.after.avg_daily_events, @locale)}</td>
                    </tr>
                    <tr :if={r.impact}>
                      <th scope="row">{dgettext("product_analytics", "Reviews")}</th>
                      <td class="num">{count(r.impact.reviews.before.count, @locale)}</td>
                      <td class="num">{count(r.impact.reviews.after.count, @locale)}</td>
                    </tr>
                    <tr :if={r.impact}>
                      <th scope="row">{dgettext("product_analytics", "Average rating")}</th>
                      <td class="num">{ratio(r.impact.reviews.before.avg_rating, @locale)}</td>
                      <td class="num">{ratio(r.impact.reviews.after.avg_rating, @locale)}</td>
                    </tr>
                    <tr :if={r.impact}>
                      <th scope="row">{dgettext("product_analytics", "Downloads")}</th>
                      <td class="num">{count(r.impact.before[:downloads] || r.impact.before[:installs], @locale)}</td>
                      <td class="num">{count(r.impact.after[:downloads] || r.impact.after[:installs], @locale)}</td>
                    </tr>
                  </tbody>
                </table>
              </div>
              <p :if={r.usage && r.usage.adoption} class="fieldHint">
                {dgettext(
                  "product_analytics",
                  "On the last day of the after-window %{share} of the active installations used this version.",
                  share: share(r.usage.adoption, @locale)
                )}
              </p>
              <p :if={r.usage && r.usage.new_events not in [nil, []]} class="fieldHint">
                {dgettext("product_analytics", "Events seen for the first time:")}
                <span :for={e <- r.usage.new_events} class="paChip paMono">{e.name} · {count(e.events, @locale)}</span>
              </p>
              <p :if={r.topics != []} class="fieldHint">
                {dgettext("product_analytics", "Frequent review topics after the release (before → after):")}
                <span :for={t <- r.topics} class="paChip">{t.name} {t.before} → {t.after}</span>
              </p>
            </article>
          </section>
        </.async_boundary>
      </div>
    </Layouts.app>
    """
  end
end
