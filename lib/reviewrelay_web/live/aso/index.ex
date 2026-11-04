defmodule ReviewRelayWeb.AsoLive.Index do
  @moduledoc """
  `/aso`: store listing overview of all accessible apps: score of the latest rule analysis per store, last sync,
  number of locales, open issues and open suggestions. ASO here is rule-based advice plus AI proposals for review;
  nothing is ever written to a store listing.
  """
  use ReviewRelayWeb, :live_view

  import ReviewRelayWeb.AsoComponents, only: [store_name: 1, score_meter: 1]
  import ReviewRelayWeb.InsightsComponents, only: [section_head: 1]
  import ReviewRelayWeb.SalesComponents, only: [async_boundary: 1, dash: 0]

  alias ReviewRelay.ASO.{Analyses, Listings, Suggestions}
  alias ReviewRelayWeb.{Format, SalesLive.State}

  @impl true
  def mount(_params, _session, socket) do
    actor = socket.assigns.current_actor
    apps = State.accessible_apps(actor)

    {:ok,
     socket
     |> assign(page_title: "ASO", apps: apps)
     |> assign_async(:rows, fn -> {:ok, %{rows: Enum.map(apps, &row(actor, &1))}} end)}
  end

  defp row(actor, app) do
    listings = Listings.list(actor, app.id)
    analyses = Analyses.latest(actor, app.id)
    open = Suggestions.list(actor, app.id, status: "proposed")

    scores =
      for store <- listings |> Enum.map(& &1.store) |> Enum.uniq() |> Enum.sort() do
        overall = Enum.find(analyses, &(&1.store == store and is_nil(&1.locale)))
        {store, overall && overall.score}
      end

    issues =
      analyses |> Enum.flat_map(& &1.findings) |> Enum.count(&(&1.severity in ["error", "warning"]))

    %{
      app: app,
      scores: scores,
      last_sync: listings |> Enum.map(& &1.fetched_at) |> Enum.reject(&is_nil/1) |> Enum.max(DateTime, fn -> nil end),
      locales: listings |> Enum.map(& &1.locale) |> Enum.uniq() |> length(),
      listings: length(listings),
      issues: issues,
      open_suggestions: length(open)
    }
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
      <div class="ixPage aoPage">
        <.page_header
          title="ASO"
          description={
            dgettext(
              "aso",
              "Check your store listings against the store rules and get suggestions to review. Nothing is published automatically."
            )
          }
        />

        <div class="notice info aoNotice" role="note">
          <strong>{dgettext("aso", "Suggestions are not published automatically")}</strong>
          <p>
            {dgettext(
              "aso",
              "ReviewRelay reads your listings and shows advice. You apply changes yourself in App Store Connect or the Google Play Console. There are no search volumes or rankings here – only rules and what customers write in reviews."
            )}
          </p>
        </div>

        <.empty_state
          :if={@apps == []}
          icon="tag"
          title={dgettext("aso", "No apps yet")}
          text={dgettext("aso", "Add an app first. ASO checks the store listing of each app.")}
        />

        <section :if={@apps != []} aria-labelledby="aso-apps-title" class="aoSection">
          <.section_head id="aso-apps-title" title={dgettext("aso", "Apps")} />
          <.async_boundary :let={rows} result={@rows}>
            <div class="sxCard flush">
              <div class="tableWrap">
                <table id="aso-apps">
                  <caption class="srOnly">{dgettext("aso", "Store listing status per app")}</caption>
                  <thead>
                    <tr>
                      <th scope="col">{dgettext("aso", "App")}</th>
                      <th scope="col">{dgettext("aso", "Score")}</th>
                      <th scope="col">{dgettext("aso", "Last sync")}</th>
                      <th scope="col" class="num">{dgettext("aso", "Locales")}</th>
                      <th scope="col" class="num">{dgettext("aso", "Issues")}</th>
                      <th scope="col" class="num">{dgettext("aso", "Open suggestions")}</th>
                    </tr>
                  </thead>
                  <tbody>
                    <tr :for={row <- rows}>
                      <th scope="row">
                        <.link navigate={"/aso/apps/#{row.app.id}"}>{row.app.name}</.link>
                      </th>
                      <td>
                        <p :if={row.listings == 0} class="muted">
                          {dgettext("aso", "No listing data yet")}
                        </p>
                        <div :if={row.listings > 0} class="aoScoreCell">
                          <div :for={{store, score} <- row.scores}>
                            <small class="muted">{store_name(store)}</small>
                            <.score_meter score={score} label={store_name(store)} />
                          </div>
                        </div>
                      </td>
                      <td>{if row.last_sync, do: Format.relative(row.last_sync, @locale), else: dash()}</td>
                      <td class="num">{if row.listings == 0, do: dash(), else: row.locales}</td>
                      <td class="num">{if row.listings == 0, do: dash(), else: row.issues}</td>
                      <td class="num">{row.open_suggestions}</td>
                    </tr>
                  </tbody>
                </table>
              </div>
            </div>
          </.async_boundary>
        </section>
      </div>
    </Layouts.app>
    """
  end
end
