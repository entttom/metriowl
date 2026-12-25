defmodule MetriOwlWeb.ProductAnalyticsLive.ErrorsTab do
  @moduledoc """
  Tab *Errors* of `/usage` (`?tab=errors`): error reports of the MetriOwl and Aptabase SDKs (`MetriOwl.ProductAnalytics.Errors`),
  grouped by fingerprint, with filters for type, severity and kind, the reports of one group (paged) and one report
  with its stack trace. Tab parameters: `etype`, `severity`, `kind`, `fp` (group), `page`, `error`/`error_app`
  (one report).
  """
  use MetriOwlWeb, :html

  import MetriOwlWeb.ProductAnalyticsComponents
  import MetriOwlWeb.SalesComponents, only: [chart: 1]
  import MetriOwlWeb.InsightsComponents, only: [section_head: 1, kpi_row: 1, ix_empty: 1]

  alias MetriOwl.ProductAnalytics.Errors

  @page 50

  @doc "Tab parameters kept in links of this tab."
  def param_keys, do: ~w(etype severity kind fp gpage page error error_app)

  @doc "Data of the tab."
  def fetch(actor, filters, params) do
    opts = [
      error_type: params["etype"],
      severity: params["severity"],
      kind: params["kind"],
      fingerprint: params["fp"]
    ]

    gpage = page(params["gpage"])
    page = page(params["page"])
    groups = Errors.groups(actor, filters, opts ++ [limit: @page, offset: (gpage - 1) * @page])

    %{
      overview: if(groups, do: %{}, else: nil),
      groups: groups,
      daily: Errors.daily(actor, filters, opts),
      types: Errors.types(actor, filters, opts),
      reports: params["fp"] && Errors.list(actor, filters, opts ++ [limit: @page, offset: (page - 1) * @page]),
      report: params["error"] && params["error_app"] && Errors.get(actor, params["error_app"], params["error"]),
      params: Map.take(params, param_keys()),
      gpage: gpage,
      page: page
    }
  end

  @doc "A page number from a parameter (1 for anything else)."
  def page(value) when is_binary(value) do
    case Integer.parse(value) do
      {n, ""} when n >= 1 and n <= 1000 -> n
      _ -> 1
    end
  end

  def page(_value), do: 1

  attr :data, :map, required: true
  attr :filters, :map, required: true
  attr :query, :map, required: true
  attr :locale, :string, required: true
  attr :app_names, :map, default: %{}
  attr :show_app, :boolean, default: false, doc: "name the app of each row (several apps)"

  def render(assigns) do
    d = assigns.data

    assigns =
      assign(assigns,
        d: d,
        base: Map.merge(assigns.query, Map.merge(Map.take(d.params, ~w(etype severity kind)), %{"tab" => "errors"})),
        total_reports: d.daily |> Enum.map(& &1.errors) |> Enum.sum()
      )

    ~H"""
    <.kpi_row label={dgettext("product_analytics", "Errors")}>
      <.tile
        id="errors-reports"
        label={dgettext("product_analytics", "Error reports")}
        value={count(@total_reports, @locale)}
        locale={@locale}
      />
      <.tile
        id="errors-groups"
        label={dgettext("product_analytics", "Distinct errors")}
        value={count(@d.groups.total, @locale)}
        locale={@locale}
      />
    </.kpi_row>

    <form
      id="error-filters"
      class="sxFilters"
      phx-change="error_filter"
      aria-label={dgettext("product_analytics", "Error filters")}
    >
      <div class="sxFilterGrid">
        <label class="sxField">
          <span>{dgettext("product_analytics", "Error type")}</span>
          <select name="etype">
            <option value="">{dgettext("product_analytics", "All")}</option>
            <option :for={t <- @d.types} value={t.error_type} selected={@d.params["etype"] == t.error_type}>
              {t.error_type} ({count(t.count, @locale)})
            </option>
          </select>
        </label>
        <label class="sxField">
          <span>{dgettext("product_analytics", "Severity")}</span>
          <select name="severity">
            <option value="">{dgettext("product_analytics", "All")}</option>
            <option :for={s <- Errors.severities()} value={s} selected={@d.params["severity"] == s}>
              {severity_label(s)}
            </option>
          </select>
        </label>
        <label class="sxField">
          <span>{dgettext("product_analytics", "Kind")}</span>
          <select name="kind">
            <option value="">{dgettext("product_analytics", "All")}</option>
            <option :for={k <- Errors.kinds()} value={k} selected={@d.params["kind"] == k}>{kind_label(k)}</option>
          </select>
        </label>
      </div>
    </form>

    <div class="sxCard">
      <.chart
        id="usage-errors-daily"
        kind={:bars}
        height={140}
        title={dgettext("product_analytics", "Error reports per day")}
        buckets={day_buckets(@d.daily)}
        locale={@locale}
        series={[
          %{
            key: "errors",
            label: dgettext("product_analytics", "Error reports"),
            color: 6,
            format: :int,
            values: Enum.map(@d.daily, & &1.errors)
          }
        ]}
      />
    </div>

    <section :if={@d.report} class="sxSection" aria-labelledby="usage-error-detail">
      <.section_head
        id="usage-error-detail"
        title={@d.report.error_type}
        description={dgettext("product_analytics", "%{time} UTC", time: stamp(@d.report.occurred_at))}
      >
        <:actions>
          <.link
            patch={href("/usage", Map.drop(@base, ["error", "error_app"]), Map.take(@d.params, ["fp"]))}
            class="button ghost sm"
          >
            {dgettext("product_analytics", "Close")}
          </.link>
        </:actions>
      </.section_head>
      <div class="sxCard">
        <p class="paErrorMessage">{@d.report.message}</p>
        <dl class="paFacts">
          <div :if={@show_app}>
            <dt>{dgettext("product_analytics", "App")}</dt><dd>{app_name(@app_names, @d.report.app_id)}</dd>
          </div>
          <div>
            <dt>{dgettext("product_analytics", "Severity")}</dt><dd>{severity_label(@d.report.severity)}</dd>
          </div>
          <div>
            <dt>{dgettext("product_analytics", "Kind")}</dt><dd>{kind_label(@d.report.kind)}</dd>
          </div>
          <div>
            <dt>{dgettext("product_analytics", "App version")}</dt><dd>{value_label(@d.report.app_version)}</dd>
          </div>
          <div>
            <dt>{dgettext("product_analytics", "Operating system")}</dt>
            <dd>{value_label(String.trim("#{@d.report.os_name} #{@d.report.os_version}"))}</dd>
          </div>
          <div>
            <dt>SDK</dt><dd>{value_label(@d.report.sdk_version)}</dd>
          </div>
          <div :if={@d.report.country_code != ""}>
            <dt>{dgettext("product_analytics", "Country")}</dt>
            <dd>{country_name(@d.report.country_code)}</dd>
          </div>
          <div :if={@d.report.session_id != ""}>
            <dt>{dgettext("product_analytics", "Session")}</dt>
            <dd>
              <.link
                navigate={
                  href("/usage", @query, %{
                    "tab" => "sessions",
                    "session" => @d.report.session_id,
                    "session_app" => @d.report.app_id
                  })
                }
                class="paMono"
              >…{String.slice(@d.report.session_id, -8, 8)}</.link>
            </dd>
          </div>
        </dl>
        <h3>{dgettext("product_analytics", "Stack trace")}</h3>
        <pre :if={@d.report.stack_trace != ""} class="paStack">{@d.report.stack_trace}</pre>
        <p :if={@d.report.stack_trace == ""} class="sxChartEmpty">
          {dgettext("product_analytics", "No stack trace sent.")}
        </p>
      </div>
    </section>

    <section :if={@d.reports} class="sxSection" aria-labelledby="usage-error-reports">
      <.section_head
        id="usage-error-reports"
        title={dgettext("product_analytics", "Reports of this error")}
        description={dgettext("product_analytics", "%{n} reports, newest first.", n: count(@d.reports.total, @locale))}
      >
        <:actions>
          <.link patch={href("/usage", @base)} class="button ghost sm">{dgettext("product_analytics", "All errors")}</.link>
        </:actions>
      </.section_head>
      <div class="sxCard flush">
        <div class="tableWrap sxTableWrap">
          <table class="compact">
            <caption class="srOnly">{dgettext("product_analytics", "Reports of this error")}</caption>
            <thead>
              <tr>
                <th scope="col">{dgettext("product_analytics", "Time (UTC)")}</th>
                <th :if={@show_app} scope="col">{dgettext("product_analytics", "App")}</th>
                <th scope="col">{dgettext("product_analytics", "Message")}</th>
                <th scope="col">{dgettext("product_analytics", "Version")}</th>
                <th scope="col">{dgettext("product_analytics", "Operating system")}</th>
              </tr>
            </thead>
            <tbody>
              <tr :for={r <- @d.reports.errors}>
                <td class="paMono paNowrap">
                  <.link patch={href("/usage", @base, %{"fp" => r.fingerprint, "error" => r.id, "error_app" => r.app_id})}>
                    {stamp(r.occurred_at)}
                  </.link>
                  <small :if={r.is_debug} class="muted">debug</small>
                </td>
                <td :if={@show_app}>{app_name(@app_names, r.app_id)}</td>
                <td class="paErrorCell">{r.message}</td>
                <td>{value_label(r.app_version)}</td>
                <td>{value_label(String.trim("#{r.os_name} #{r.os_version}"))}</td>
              </tr>
            </tbody>
          </table>
        </div>
      </div>
      <.pager page={@d.page} total={@d.reports.total} base={Map.put(@base, "fp", @d.params["fp"])} />
    </section>

    <section :if={!@d.reports} class="sxSection" aria-labelledby="usage-error-groups">
      <.section_head
        id="usage-error-groups"
        title={dgettext("product_analytics", "Errors")}
        description={
          dgettext(
            "product_analytics",
            "Reports grouped by type and the first stack frames. Messages and stack traces are cleaned of personal data before they are stored."
          )
        }
      />
      <.ix_empty
        :if={@d.groups.groups == []}
        compact
        title={dgettext("product_analytics", "No error reports in this period")}
        body={dgettext("product_analytics", "Apps send them with the SDK's trackError (POST /api/v0/error).")}
      />
      <div :if={@d.groups.groups != []} class="sxCard flush">
        <div class="tableWrap sxTableWrap">
          <table class="compact">
            <caption class="srOnly">{dgettext("product_analytics", "Errors")}</caption>
            <thead>
              <tr>
                <th scope="col">{dgettext("product_analytics", "Error")}</th>
                <th :if={@show_app} scope="col">{dgettext("product_analytics", "App")}</th>
                <th scope="col" class="num">{dgettext("product_analytics", "Reports")}</th>
                <th scope="col" class="num">{dgettext("product_analytics", "Sessions")}</th>
                <th scope="col" class="num">{dgettext("product_analytics", "Users")}</th>
                <th scope="col">{dgettext("product_analytics", "Versions")}</th>
                <th scope="col">{dgettext("product_analytics", "Last seen (UTC)")}</th>
              </tr>
            </thead>
            <tbody>
              <tr :for={g <- @d.groups.groups}>
                <th scope="row" class="paErrorCell">
                  <.link patch={href("/usage", @base, %{"fp" => g.fingerprint})}>
                    <strong class="paMono">{g.error_type}</strong>
                  </.link>
                  <.status_pill :if={g.severity == "fatal"} tone="bad">{severity_label("fatal")}</.status_pill>
                  <small class="muted">{String.slice(g.message, 0, 160)}</small>
                </th>
                <td :if={@show_app}>{app_name(@app_names, g.app_id)}</td>
                <td class="num">{count(g.count, @locale)}</td>
                <td class="num">{count(g.sessions, @locale)}</td>
                <td class="num">{count(g.users, @locale)}</td>
                <td>{g.versions |> Enum.take(3) |> Enum.join(", ") |> value_label()}</td>
                <td class="paMono paNowrap">{stamp(g.last_seen)}</td>
              </tr>
            </tbody>
          </table>
        </div>
      </div>
      <.pager page={@d.gpage} total={@d.groups.total} base={@base} param="gpage" />
    </section>
    """
  end

  attr :page, :integer, required: true
  attr :total, :integer, required: true
  attr :base, :map, required: true
  attr :param, :string, default: "page"

  defp pager(assigns) do
    assigns = assign(assigns, pages: max(div(assigns.total + 49, 50), 1))

    ~H"""
    <nav :if={@pages > 1} class="paPager" aria-label={dgettext("product_analytics", "Pages")}>
      <.link :if={@page > 1} patch={href("/usage", @base, %{@param => @page - 1})} class="button ghost sm">
        {dgettext("product_analytics", "Previous")}
      </.link>
      <span>{dgettext("product_analytics", "Page %{page} of %{pages}", page: @page, pages: @pages)}</span>
      <.link :if={@page < @pages} patch={href("/usage", @base, %{@param => @page + 1})} class="button ghost sm">
        {dgettext("product_analytics", "Next")}
      </.link>
    </nav>
    """
  end

  def severity_label("fatal"), do: dgettext("product_analytics", "Fatal")
  def severity_label("error"), do: dgettext("product_analytics", "Error")
  def severity_label(_), do: dash()

  def kind_label("crash"), do: dgettext("product_analytics", "Crash")
  def kind_label("unhandled"), do: dgettext("product_analytics", "Unhandled")
  def kind_label("taskException"), do: dgettext("product_analytics", "Task exception")
  def kind_label("handled"), do: dgettext("product_analytics", "Handled")
  def kind_label(_), do: dash()

  defp stamp(%NaiveDateTime{} = at), do: Calendar.strftime(at, "%Y-%m-%d %H:%M:%S")
  defp stamp(_), do: dash()
end
