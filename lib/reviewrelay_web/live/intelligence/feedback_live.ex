defmodule ReviewRelayWeb.FeedbackLive.Index do
  @moduledoc """
  `/feedback` – customer feedback inbox and feature requests (port of `src/app/feedback/page.tsx`). Tabs and filters
  are query params (`tab=features`, `status`, `source`, `state`, `all=1`); actions run through
  `ReviewRelayWeb.IntelligenceLive.Actions` with the role checks of `/api/feedback`.
  """
  use ReviewRelayWeb, :live_view

  import Ecto.Query
  import ReviewRelayWeb.FeedbackComponents

  alias ReviewRelay.Actor
  alias ReviewRelay.Intelligence.{Apps, FeedbackHub, Util}
  alias ReviewRelayWeb.IntelligenceLive.Actions

  @page 40

  @impl true
  def mount(_params, _session, socket) do
    {:ok, assign(socket, page_title: dgettext("intelligence", "Customer feedback"), params: %{})}
  end

  @impl true
  def handle_params(params, _uri, socket), do: {:noreply, socket |> assign(:params, params) |> load()}

  @impl true
  def handle_event("filter", params, socket) do
    query =
      [{"status", params["status"]}, {"source", params["source"]}]
      |> Enum.reject(fn {_k, v} -> v in [nil, ""] end)

    path = if query == [], do: "/feedback", else: "/feedback?" <> URI.encode_query(query)
    {:noreply, push_patch(socket, to: path)}
  end

  def handle_event("intel", params, socket) do
    result = Actions.run(params, socket.assigns.current_actor, socket.assigns.locale)
    # after a success the create forms (manual feedback, new source) are empty again
    socket =
      if match?({:ok, _}, result),
        do:
          socket
          |> ReviewRelayWeb.FormReset.reset("add-feedback-form")
          |> ReviewRelayWeb.FormReset.reset("add-source-form"),
        else: socket

    socket |> flash(result) |> load() |> noreply()
  end

  defp noreply(socket), do: {:noreply, socket}

  defp flash(socket, {:ok, message}), do: put_flash(socket, :info, message)
  defp flash(socket, {:error, message}), do: put_flash(socket, :error, message)

  defp one(params, key) do
    case params[key] do
      [first | _] when is_binary(first) -> first
      value when is_binary(value) -> value
      _ -> ""
    end
  end

  defp load(socket) do
    actor = socket.assigns.current_actor
    params = socket.assigns.params
    tenant_id = actor.tenant_id
    admin? = Actor.admin?(actor)
    tab = if one(params, "tab") == "features", do: "features", else: "inbox"

    app_rows = tenant_id |> Apps.list(actor) |> Enum.map(&%{id: &1.id, name: &1.name})
    ids = Enum.map(app_rows, & &1.id)
    names = Map.new(app_rows, &{&1.id, &1.name})
    visible? = fn app_id -> if app_id, do: app_id in ids, else: admin? end

    all_items =
      tenant_id |> FeedbackHub.inbox(300, if(admin?, do: nil, else: ids)) |> Enum.filter(&visible?.(&1.app_id))

    sources = tenant_id |> FeedbackHub.list_sources() |> Enum.filter(&visible?.(&1.app_id))
    features = load_features(tenant_id, ids)

    # Observed usage of linked product analytics features (interface of the product_analytics area).
    usage = ReviewRelay.ProductAnalytics.Signals.feature_request_usage_map(actor, Enum.map(features, & &1.id))
    features = Enum.map(features, &Map.put(&1, :usage, Map.get(usage, &1.id, [])))

    status_filter = if one(params, "status") in feedback_statuses(), do: one(params, "status"), else: ""
    source_filter = one(params, "source")
    show_all = one(params, "all") == "1"

    filtered =
      Enum.filter(all_items, fn x ->
        (status_filter == "" or x.status == status_filter) and (source_filter == "" or x.source_id == source_filter)
      end)

    state = if one(params, "state") in feature_states(), do: one(params, "state"), else: "open"

    feature_options =
      features
      |> Enum.reject(&(&1.status == "shipped"))
      |> Enum.take(150)
      |> Enum.map(&%{id: &1.id, title: &1.title, app_name: names[&1.app_id] || ""})

    assign(socket,
      tab: tab,
      is_admin: admin?,
      can_edit: Actor.editor?(actor),
      app_rows: app_rows,
      app_names: names,
      all_items: all_items,
      items: if(show_all, do: filtered, else: Enum.take(filtered, @page)),
      filtered_count: length(filtered),
      sources: sources,
      features: features,
      status_filter: status_filter,
      source_filter: source_filter,
      show_all: show_all,
      state: state,
      feature_options: feature_options,
      new_count: Enum.count(all_items, &(&1.status == "new")),
      open_features: open_feature_count(features)
    )
  end

  # Feature requests the user may see (app access applied in SQL before the limit), joined with their roadmap link.
  defp load_features(_tenant_id, []), do: []

  defp load_features(tenant_id, app_ids) do
    Util.all(
      tenant_id,
      from(f in "feature_requests",
        left_join: r in "feature_roadmap_links",
        on: r.feature_request_id == f.id,
        where: f.app_id in ^app_ids,
        order_by: [
          asc: fragment("CASE WHEN ? = 'shipped' THEN 1 ELSE 0 END", f.status),
          desc: f.demand_score,
          desc: f.review_count,
          desc: f.updated_at
        ],
        limit: 300,
        select: %{
          id: f.id,
          app_id: f.app_id,
          title: f.title,
          summary: f.summary,
          status: f.status,
          review_count: f.review_count,
          demand_score: f.demand_score,
          growth_score: f.growth_score,
          unique_territories: f.unique_territories,
          unique_versions: f.unique_versions,
          github_issue_number: f.github_issue_number,
          github_issue_url: f.github_issue_url,
          updated_at: f.updated_at,
          milestone: r.milestone,
          project_url: r.project_url,
          target_version: r.target_version,
          roadmap_status: r.roadmap_status
        }
      )
    )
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
      <div class="ixPage">
        <.page_header
          title={dgettext("intelligence", "Customer feedback")}
          description={
            if @tab == "features",
              do:
                dgettext(
                  "intelligence",
                  "Requests from reviews, grouped by topic and ranked by demand – with status, GitHub issue and roadmap in one place."
                ),
              else:
                dgettext(
                  "intelligence",
                  "Feedback from GitHub, support, website, beta and TestFlight – in one place next to your store reviews."
                )
          }
        >
          <:actions :if={@tab == "inbox" and @is_admin and @sources != []}>
            <form phx-submit="intel">
              <input type="hidden" name="endpoint" value="feedback" />
              <button class="button secondary" name="action" value="sync">
                {dgettext("intelligence", "Sync all sources")}
              </button>
            </form>
          </:actions>
        </.page_header>
        <.tabs
          label={dgettext("intelligence", "Customer feedback sections")}
          current={@tab}
          items={[
            %{
              key: "inbox",
              href: "/feedback",
              label: dgettext("intelligence", "Inbox"),
              count: @new_count,
              count_label: dgettext("intelligence", "%{count} new", count: @new_count)
            },
            %{
              key: "features",
              href: tab_href("/feedback", "features"),
              label: dgettext("intelligence", "Feature requests"),
              count: @open_features,
              count_label: dgettext("intelligence", "%{count} open", count: @open_features)
            }
          ]}
        />

        <.feature_requests
          :if={@tab == "features"}
          locale={@locale}
          is_admin={@is_admin}
          rows={@features}
          app_names={@app_names}
          state={@state}
          show_all={@show_all}
        />
        <.inbox
          :if={@tab == "inbox"}
          locale={@locale}
          is_admin={@is_admin}
          can_edit={@can_edit}
          app_rows={@app_rows}
          all_items={@all_items}
          items={@items}
          sources={@sources}
          status_filter={@status_filter}
          source_filter={@source_filter}
          show_all={@show_all}
          filtered_count={@filtered_count}
          page_size={40}
          feature_options={@feature_options}
        />
      </div>
    </Layouts.app>
    """
  end
end
