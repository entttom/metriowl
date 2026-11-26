defmodule MetriOwlWeb.ProductAnalyticsLive.ExportTab do
  @moduledoc """
  Tab *Export* of `/usage` (`?tab=export`): events per month and build mode (`MetriOwl.ProductAnalytics.MonthlyExport`)
  with downloads per month – raw events as CSV or JSON Lines for admins (while the raw data exists), aggregated
  daily figures for everyone – and a note on tools (spreadsheets, Python/pandas, DuckDB, Power BI).
  """
  use MetriOwlWeb, :html

  import MetriOwlWeb.ProductAnalyticsComponents
  import MetriOwlWeb.InsightsComponents, only: [section_head: 1, ix_empty: 1]

  alias MetriOwl.ProductAnalytics.MonthlyExport

  @doc "Data of the tab."
  def fetch(actor, filters) do
    months = MonthlyExport.months(actor, filters.app_id)
    %{overview: if(months, do: %{}, else: nil), months: months}
  end

  attr :data, :map, required: true
  attr :filters, :map, required: true
  attr :query, :map, required: true
  attr :locale, :string, required: true
  attr :is_admin, :boolean, default: false

  def render(assigns) do
    assigns = assign(assigns, base: Map.take(assigns.query, ["app"]))

    ~H"""
    <section class="sxSection" aria-labelledby="usage-export-head">
      <.section_head
        id="usage-export-head"
        title={dgettext("product_analytics", "Export by month")}
        description={
          dgettext(
            "product_analytics",
            "Events per UTC month. Raw events (with session and installation ids) can be downloaded while they are kept; older months only as daily figures."
          )
        }
      />
      <.ix_empty :if={@data.months == []} compact title={dgettext("product_analytics", "No data to export yet")} />
      <div :if={@data.months != []} class="sxCard flush">
        <div class="tableWrap sxTableWrap">
          <table class="compact">
            <caption class="srOnly">{dgettext("product_analytics", "Export by month")}</caption>
            <thead>
              <tr>
                <th scope="col">{dgettext("product_analytics", "Month")}</th>
                <th scope="col" class="num">{dgettext("product_analytics", "Release builds")}</th>
                <th scope="col" class="num">{dgettext("product_analytics", "Debug builds")}</th>
                <th scope="col">{dgettext("product_analytics", "Download")}</th>
              </tr>
            </thead>
            <tbody>
              <tr :for={m <- @data.months}>
                <th scope="row">{MetriOwlWeb.SalesComponents.month_label(m.month, @locale)}</th>
                <td class="num">{count(m.release, @locale)}</td>
                <td class="num">{count(m.debug, @locale)}</td>
                <td class="paNowrap">
                  <a href={href("/api/usage/export", month_query(@base, m), %{"kind" => "daily"})} download>
                    {dgettext("product_analytics", "Daily figures (CSV)")}
                  </a>
                  <span :if={@is_admin and m.raw != :none}>
                    ·
                    <a href={href("/api/usage/export/raw", month_query(@base, m), %{"format" => "csv"})} download>
                      {dgettext("product_analytics", "Raw CSV")}
                    </a>
                    ·
                    <a href={href("/api/usage/export/raw", month_query(@base, m), %{"format" => "json"})} download>
                      {dgettext("product_analytics", "Raw JSON Lines")}
                    </a>
                    <span :if={m.debug > 0}>
                      ·
                      <a
                        href={
                          href("/api/usage/export/raw", Map.put(month_query(@base, m), "debug", "only"), %{
                            "format" => "csv"
                          })
                        }
                        download
                      >{dgettext("product_analytics", "Debug builds (CSV)")}</a>
                    </span>
                    <small :if={m.raw == :partial} class="muted">{dgettext("product_analytics", "(partly)")}</small>
                  </span>
                </td>
              </tr>
            </tbody>
          </table>
        </div>
      </div>
      <p class="sxFootnote">
        {dgettext(
          "product_analytics",
          "CSV opens in Excel, Numbers and LibreOffice and loads into pandas, R, Power BI or DuckDB. To get Parquet, convert with DuckDB: COPY (SELECT * FROM 'export.csv') TO 'export.parquet'."
        )}
      </p>
    </section>
    """
  end

  defp month_query(base, m),
    do: Map.merge(base, %{"range" => "custom", "from" => Date.to_iso8601(m.month), "to" => Date.to_iso8601(m.last)})
end
