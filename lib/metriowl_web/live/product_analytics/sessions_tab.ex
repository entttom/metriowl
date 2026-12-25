defmodule MetriOwlWeb.ProductAnalyticsLive.SessionsTab do
  @moduledoc """
  Tab *Sessions* of `/usage` (`?tab=sessions`): past sessions of the range (`MetriOwl.ProductAnalytics.Sessions`),
  newest first, 50 per page, with the dashboard filters (country, device, browser, event …), and the timeline of one
  session (`?session=…&session_app=…`): every event with the time since the previous one, its properties and the
  error reports of the session.
  """
  use MetriOwlWeb, :html

  import MetriOwlWeb.ProductAnalyticsComponents
  import MetriOwlWeb.InsightsComponents, only: [section_head: 1, ix_empty: 1]

  alias MetriOwl.ProductAnalytics.Sessions
  alias MetriOwlWeb.ProductAnalyticsLive.ErrorsTab

  @doc "Data of the tab."
  def fetch(actor, filters, session, params) do
    page = ErrorsTab.page(params["page"])

    list = Sessions.list(actor, filters, page: page)

    %{
      overview: if(list, do: %{}, else: nil),
      sessions: list,
      timeline: session && Sessions.timeline(actor, elem(session, 0), elem(session, 1))
    }
  end

  attr :data, :map, required: true
  attr :filters, :map, required: true
  attr :query, :map, required: true
  attr :locale, :string, required: true
  attr :app_names, :map, default: %{}
  attr :show_app, :boolean, default: false, doc: "name the app of each row (several apps)"

  def render(assigns) do
    assigns = assign(assigns, list: assigns.data.sessions, t: assigns.data.timeline)

    ~H"""
    <section :if={@t} class="sxSection" aria-labelledby="usage-session-head">
      <.section_head
        id="usage-session-head"
        title={dgettext("product_analytics", "Session …%{id}", id: @t.session.session)}
        description={session_summary(@t.session, @show_app && app_name(@app_names, @t.session.app_id), @locale)}
      >
        <:actions>
          <.link patch={href("/usage", @query, %{"tab" => "sessions"})} class="button ghost sm">
            {dgettext("product_analytics", "Close")}
          </.link>
        </:actions>
      </.section_head>
      <ol class="paTimeline" aria-label={dgettext("product_analytics", "Events of the session")}>
        <li :for={e <- @t.events} class="paTimelineItem">
          <span :if={e.gap_s && e.gap_s > 0} class="paGap">+{duration(e.gap_s)}</span>
          <div class="paTimelineEvent">
            <span class="paMono muted">{clock(e.event_at)}</span>
            <strong class="paMono">{e.name}</strong>
            <span class="paMono paProps">{props_text(e.props)}</span>
          </div>
        </li>
      </ol>
      <div :if={@t.errors != []} class="sxCard flush">
        <h3>{dgettext("product_analytics", "Error reports in this session")}</h3>
        <div class="tableWrap sxTableWrap">
          <table class="compact">
            <caption class="srOnly">{dgettext("product_analytics", "Error reports in this session")}</caption>
            <tbody>
              <tr :for={r <- @t.errors}>
                <td class="paMono paNowrap">{clock(r.occurred_at)}</td>
                <th scope="row">
                  <.link navigate={
                    href("/usage", @query, %{
                      "tab" => "errors",
                      "fp" => r.fingerprint,
                      "error" => r.id,
                      "error_app" => r.app_id
                    })
                  }>
                    <span class="paMono">{r.error_type}</span>
                  </.link>
                  <small class="muted">{ErrorsTab.severity_label(r.severity)}</small>
                </th>
                <td class="paErrorCell">{r.message}</td>
              </tr>
            </tbody>
          </table>
        </div>
      </div>
    </section>

    <section class="sxSection" aria-labelledby="usage-sessions-head">
      <.section_head
        id="usage-sessions-head"
        title={dgettext("product_analytics", "Sessions")}
        description={
          dgettext("product_analytics", "%{n} sessions started in the period, newest first.",
            n: count(@list.total, @locale)
          )
        }
      />
      <.ix_empty :if={@list.sessions == []} compact title={dgettext("product_analytics", "No sessions in this period")} />
      <div :if={@list.sessions != []} class="sxCard flush">
        <div class="tableWrap sxTableWrap">
          <table class="compact">
            <caption class="srOnly">{dgettext("product_analytics", "Sessions")}</caption>
            <thead>
              <tr>
                <th scope="col">{dgettext("product_analytics", "Started (UTC)")}</th>
                <th :if={@show_app} scope="col">{dgettext("product_analytics", "App")}</th>
                <th scope="col" class="num">{dgettext("product_analytics", "Duration")}</th>
                <th scope="col" class="num">{dgettext("product_analytics", "Events")}</th>
                <th scope="col">{dgettext("product_analytics", "Version")}</th>
                <th scope="col">{dgettext("product_analytics", "Operating system")}</th>
                <th scope="col">{dgettext("product_analytics", "Device")}</th>
                <th scope="col">{dgettext("product_analytics", "Country")}</th>
              </tr>
            </thead>
            <tbody>
              <tr :for={s <- @list.sessions}>
                <th scope="row" class="paNowrap">
                  <.link
                    patch={
                      href("/usage", @query, %{"tab" => "sessions", "session" => s.session_id, "session_app" => s.app_id})
                    }
                    class="paMono"
                  >
                    {stamp(s.started_at)}
                  </.link>
                  <small :if={s.is_debug} class="muted">debug</small>
                </th>
                <td :if={@show_app}>{app_name(@app_names, s.app_id)}</td>
                <td class="num">{duration(s.duration_s)}</td>
                <td class="num">{count(s.event_count, @locale)}</td>
                <td>{value_label(s.app_version)}</td>
                <td>{value_label(String.trim("#{s.os_name} #{s.os_version}"))}</td>
                <td>{value_label(device(s))}</td>
                <td>{if s.country_code == "", do: dash(), else: country_name(s.country_code)}</td>
              </tr>
            </tbody>
          </table>
        </div>
      </div>
      <nav :if={@list.pages > 1} class="paPager" aria-label={dgettext("product_analytics", "Pages")}>
        <.link
          :if={@list.page > 1}
          patch={href("/usage", @query, %{"tab" => "sessions", "page" => @list.page - 1})}
          class="button ghost sm"
        >
          {dgettext("product_analytics", "Previous")}
        </.link>
        <span>{dgettext("product_analytics", "Page %{page} of %{pages}", page: @list.page, pages: @list.pages)}</span>
        <.link
          :if={@list.page < @list.pages}
          patch={href("/usage", @query, %{"tab" => "sessions", "page" => @list.page + 1})}
          class="button ghost sm"
        >
          {dgettext("product_analytics", "Next")}
        </.link>
      </nav>
    </section>
    """
  end

  defp session_summary(s, app, locale) do
    [
      app,
      platform_name(s.platform),
      value_label(s.app_version),
      String.trim("#{s.os_name} #{s.os_version}"),
      device(s),
      if(s.country_code != "", do: country_name(s.country_code)),
      dgettext("product_analytics", "%{n} events", n: count(s.event_count, locale)),
      duration(s.duration_s)
    ]
    |> Enum.reject(&(&1 in [nil, false, ""]))
    |> Enum.join(" · ")
  end

  defp device(%{engine_name: engine, device_model: ""}) when engine != "", do: engine
  defp device(%{device_model: model}), do: model

  @doc "Duration in seconds as `1 h 2 min`, `3 min 4 s` or `5 s`."
  def duration(nil), do: dash()

  def duration(s) when s >= 3600, do: "#{div(s, 3600)} h #{div(rem(s, 3600), 60)} min"
  def duration(s) when s >= 60, do: "#{div(s, 60)} min #{rem(s, 60)} s"
  def duration(s), do: "#{s} s"

  defp clock(%NaiveDateTime{} = at), do: Calendar.strftime(at, "%H:%M:%S")
  defp clock(_), do: dash()

  defp stamp(%NaiveDateTime{} = at), do: Calendar.strftime(at, "%Y-%m-%d %H:%M")
  defp stamp(_), do: dash()

  defp props_text(props) when map_size(props) == 0, do: ""
  defp props_text(props), do: Enum.map_join(Enum.sort(props), ", ", fn {k, v} -> "#{k}=#{v}" end)
end
