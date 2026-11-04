defmodule ReviewRelayWeb.SalesLive.Insights do
  @moduledoc """
  `/sales/insights`: detected changes (`ReviewRelay.Sales.Insights`) as cards with observed vs. baseline figures,
  confidence, caveats and evidence links. Editors and admins acknowledge or resolve; an optional AI explanation
  (`Sales.AISummary`, on request, evidence-bound, clearly marked as AI) never runs automatically.

  Insights describe changes and coincidences in time, never causes. Insights about money are only delivered to
  financial actors by the domain; this page additionally refuses to render money for anybody else.
  """
  use ReviewRelayWeb, :live_view

  import ReviewRelayWeb.SalesComponents

  alias ReviewRelay.{Actor, UserError}
  alias ReviewRelay.AI.OpenAI
  alias ReviewRelay.Sales.{Access, AISummary}
  alias ReviewRelay.Sales.Insights, as: SalesInsights
  alias ReviewRelayWeb.{Format, I18n}
  alias ReviewRelayWeb.SalesLive.State

  @severities ~w(info warning critical)
  @states ~w(open resolved all)
  @limit 50

  @impl true
  def mount(_params, _session, socket) do
    actor = socket.assigns.current_actor

    {:ok,
     assign(socket,
       page_title: dgettext("sales", "Performance insights"),
       apps: State.accessible_apps(actor),
       editor?: Actor.editor?(actor),
       admin?: Actor.admin?(actor),
       financial?: Access.financial?(actor),
       ai_configured?: ai_configured?(actor),
       explaining: MapSet.new()
     )}
  end

  defp ai_configured?(actor) do
    OpenAI.configured?(actor.tenant_id)
  rescue
    _ -> false
  end

  @impl true
  def handle_params(params, _uri, socket) do
    actor = socket.assigns.current_actor
    filters = parse(params, socket.assigns.apps)

    {:noreply,
     socket
     |> assign(filters: filters)
     |> assign_async(:insights, fn -> {:ok, %{insights: list(actor, filters)}} end, reset: false)}
  end

  defp parse(params, apps) do
    app_ids = Enum.map(apps, & &1.id)

    %{
      severity: if(params["severity"] in @severities, do: params["severity"], else: ""),
      kind: if(params["kind"] in SalesInsights.kinds(), do: params["kind"], else: ""),
      state: if(params["state"] in @states, do: params["state"], else: "open"),
      app: if(params["app"] in app_ids, do: params["app"], else: ""),
      store: if(params["store"] in ~w(apple google_play all), do: params["store"], else: "")
    }
  end

  defp list(actor, filters) do
    opts =
      [limit: @limit, state: state_filter(filters.state)] ++
        for {key, value} <- [severity: filters.severity, kind: filters.kind, app_id: filters.app],
            value != "",
            do: {key, value}

    items = SalesInsights.list(actor, opts)

    # The store of an insight lives in its evidence: filtered after the read.
    if filters.store == "" do
      %{items: items, total: SalesInsights.count(actor, opts)}
    else
      matching = Enum.filter(items, &(&1.store == filters.store))
      %{items: matching, total: length(matching)}
    end
  end

  defp state_filter("open"), do: ["open", "acknowledged"]
  defp state_filter("resolved"), do: ["resolved"]
  defp state_filter(_), do: ["open", "acknowledged", "resolved"]

  @impl true
  def handle_event("filter", params, socket) do
    query =
      params
      |> Map.take(~w(severity kind state app store))
      |> Enum.reject(fn {k, v} -> v == "" or (k == "state" and v == "open") end)
      |> Map.new()

    {:noreply, push_patch(socket, to: State.href("/sales/insights", query))}
  end

  def handle_event(action, %{"id" => _id}, %{assigns: %{editor?: false}} = socket)
      when action in ["acknowledge", "resolve"] do
    {:noreply, put_flash(socket, :error, dgettext("sales", "Only editors and admins can change insights."))}
  end

  def handle_event(action, %{"id" => id}, socket) when action in ["acknowledge", "resolve"] do
    actor = socket.assigns.current_actor

    result =
      case action do
        "acknowledge" -> SalesInsights.acknowledge(actor, id)
        "resolve" -> SalesInsights.resolve(actor, id)
      end

    {:noreply, socket |> flash_result(result, action) |> reload()}
  end

  def handle_event("explain", %{"id" => id}, socket) do
    actor = socket.assigns.current_actor
    locale = socket.assigns.locale

    cond do
      not socket.assigns.editor? ->
        {:noreply, put_flash(socket, :error, dgettext("sales", "Only editors and admins can request explanations."))}

      not socket.assigns.ai_configured? ->
        {:noreply,
         put_flash(
           socket,
           :error,
           dgettext("sales", "AI is not configured. An administrator can set it up under AI settings.")
         )}

      MapSet.member?(socket.assigns.explaining, id) ->
        {:noreply, socket}

      true ->
        {:noreply,
         socket
         |> update(:explaining, &MapSet.put(&1, id))
         |> start_async({:explain, id}, fn -> AISummary.explain(actor, {:insight, id}, locale: locale) end)}
    end
  end

  @impl true
  def handle_async({:explain, id}, {:ok, result}, socket) do
    socket = update(socket, :explaining, &MapSet.delete(&1, id))

    socket =
      case result do
        {:ok, _text} -> put_flash(socket, :info, dgettext("sales", "The AI explanation was created."))
        {:error, %UserError{} = error} -> put_flash(socket, :error, I18n.error_message(error, socket.assigns.locale))
        _ -> put_flash(socket, :error, dgettext("sales", "The AI explanation could not be created."))
      end

    {:noreply, reload(socket)}
  end

  def handle_async({:explain, id}, {:exit, _reason}, socket) do
    {:noreply,
     socket
     |> update(:explaining, &MapSet.delete(&1, id))
     |> put_flash(:error, dgettext("sales", "The AI explanation could not be created."))}
  end

  defp flash_result(socket, {:ok, _insight}, "acknowledge"),
    do: put_flash(socket, :info, dgettext("sales", "Marked as acknowledged."))

  defp flash_result(socket, {:ok, _insight}, "resolve"),
    do: put_flash(socket, :info, dgettext("sales", "Marked as resolved."))

  defp flash_result(socket, {:error, %UserError{} = error}, _action),
    do: put_flash(socket, :error, I18n.error_message(error, socket.assigns.locale))

  defp flash_result(socket, _other, _action), do: put_flash(socket, :error, dgettext("sales", "The action failed."))

  defp reload(socket) do
    actor = socket.assigns.current_actor
    filters = socket.assigns.filters
    assign_async(socket, :insights, fn -> {:ok, %{insights: list(actor, filters)}} end, reset: false)
  end

  # ------------------------------------------------------------------------------------------------ figures

  defp figure(insight, value, locale, financial?) do
    cond do
      value == nil -> dash()
      insight.financial and not financial? -> dash()
      insight.financial and insight.currency -> money(value, locale, insight.currency)
      insight.kind == "conversion_decline" -> ratio(to_number(value), locale)
      insight.kind == "rating_drop_after_release" -> fmt(value, :rating, locale)
      true -> number(value, locale)
    end
  end

  # Readable name of the measure an insight is about (the stored key is an internal identifier).
  defp metric_label("downloads"), do: dgettext("sales", "Downloads")
  defp metric_label("installs"), do: dgettext("sales", "Installs (users)")
  defp metric_label("units_sold"), do: dgettext("sales", "Units sold")
  defp metric_label("proceeds"), do: dgettext("sales", "Proceeds")
  defp metric_label("customer_billing"), do: dgettext("sales", "Customer billing (incl. taxes)")
  defp metric_label("avg_rating"), do: dgettext("sales", "Average rating")
  defp metric_label("download_rate"), do: dgettext("sales", "Download rate")
  defp metric_label(other), do: other |> to_string() |> String.replace("_", " ")

  defp number(value, locale) do
    n = to_number(value)
    if is_float(n) and n != Float.round(n, 0), do: Format.num(n, locale, 1), else: Format.int(n, locale)
  end

  defp evidence_links(insight) do
    app = insight.app_id

    range =
      %{"from" => Date.to_iso8601(Date.add(insight.period_start, -14)), "to" => Date.to_iso8601(insight.period_end)}

    cond do
      insight.kind == "sync_failure" ->
        [%{href: "/settings/sales", label: dgettext("sales", "Check sync status"), admin: true}]

      app ->
        [
          %{href: State.href("/sales/apps/#{app}", range), label: dgettext("sales", "Sales of the app")},
          %{href: "/reviews?app=#{app}", label: dgettext("sales", "Reviews of the app")}
        ] ++
          if insight.release_version,
            do: [
              %{
                href: State.href("/sales/apps/#{app}", %{"tab" => "releases"}),
                label: dgettext("sales", "Release comparison")
              }
            ],
            else: []

      true ->
        [%{href: State.href("/sales", range), label: dgettext("sales", "Sales overview")}]
    end
  end

  # ------------------------------------------------------------------------------------------------ render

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
      <div class="ixPage sxPage">
        <.page_header
          title={dgettext("sales", "Performance insights")}
          description={
            dgettext(
              "sales",
              "Changes in downloads and sales that are large enough to matter. Insights show what happened in the same period, not why."
            )
          }
        >
          <:actions>
            <.link navigate="/sales" class="button ghost sm">{dgettext("sales", "Sales & revenue")}</.link>
            <.link :if={@admin?} navigate="/settings/sales/alerts" class="button ghost sm">
              {dgettext("sales", "Alert rules")}
            </.link>
          </:actions>
        </.page_header>

        <form
          id="insight-filters"
          class="sxFilters"
          phx-change="filter"
          phx-submit="filter"
          aria-label={dgettext("sales", "Filters")}
        >
          <div class="sxFilterGrid">
            <label class="sxField">
              <span>{dgettext("sales", "Minimum severity")}</span>
              <select name="severity">
                <option value="">{dgettext("sales", "All")}</option>
                <option value="info" selected={@filters.severity == "info"}>{dgettext("sales", "Notice")}</option>
                <option value="warning" selected={@filters.severity == "warning"}>{dgettext("sales", "Warning")}</option>
                <option value="critical" selected={@filters.severity == "critical"}>{dgettext("sales", "Critical")}</option>
              </select>
            </label>
            <label class="sxField">
              <span>{dgettext("sales", "Type")}</span>
              <select name="kind">
                <option value="">{dgettext("sales", "All")}</option>
                <option :for={kind <- SalesInsights.kinds()} value={kind} selected={@filters.kind == kind}>
                  {insight_kind(kind)}
                </option>
              </select>
            </label>
            <label class="sxField">
              <span>{dgettext("sales", "Status")}</span>
              <select name="state">
                <option value="open" selected={@filters.state == "open"}>
                  {dgettext("sales", "Open and acknowledged")}
                </option>
                <option value="resolved" selected={@filters.state == "resolved"}>{dgettext("sales", "Resolved")}</option>
                <option value="all" selected={@filters.state == "all"}>{dgettext("sales", "All")}</option>
              </select>
            </label>
            <label class="sxField">
              <span>{dgettext("sales", "Store")}</span>
              <select name="store">
                <option value="">{dgettext("sales", "All stores")}</option>
                <option value="apple" selected={@filters.store == "apple"}>{dgettext("sales", "App Store")}</option>
                <option value="google_play" selected={@filters.store == "google_play"}>
                  {dgettext("sales", "Google Play")}
                </option>
                <option value="all" selected={@filters.store == "all"}>
                  {dgettext("sales", "Both stores combined")}
                </option>
              </select>
            </label>
            <label class="sxField">
              <span>{dgettext("sales", "App")}</span>
              <select name="app">
                <option value="">{dgettext("sales", "All apps")}</option>
                <option :for={app <- @apps} value={app.id} selected={@filters.app == app.id}>{app.name}</option>
              </select>
            </label>
          </div>
          <div class="sxFilterActions">
            <button type="submit" class="button secondary sm">{dgettext("sales", "Apply")}</button>
            <.link patch="/sales/insights" class="button ghost sm">{dgettext("sales", "Reset")}</.link>
          </div>
        </form>

        <p class="sxCorrelation">
          <.icon name="alert" size={14} /> {dgettext(
            "sales",
            "Events in the same period – a coincidence in time is not evidence of a cause."
          )}
        </p>

        <.async_boundary :let={data} result={@insights}>
          <.empty_state
            :if={data.items == []}
            icon="trend"
            title={dgettext("sales", "No insights match")}
            text={
              dgettext(
                "sales",
                "Insights appear after an import when there is enough data for a reliable comparison. Small samples and incomplete days are left out on purpose."
              )
            }
          />
          <p :if={data.items != []} class="muted" role="status">
            {dgettext("sales", "%{shown} of %{total} insights", shown: length(data.items), total: data.total)}
          </p>
          <div class="sxInsightList">
            <.insight_card
              :for={insight <- data.items}
              insight={insight}
              locale={@locale}
              editor={@editor?}
              admin={@admin?}
              financial={@financial?}
              ai_configured={@ai_configured?}
              explaining={MapSet.member?(@explaining, insight.id)}
            />
          </div>
        </.async_boundary>
      </div>
    </Layouts.app>
    """
  end

  attr :insight, :map, required: true
  attr :locale, :string, required: true
  attr :editor, :boolean, required: true
  attr :admin, :boolean, required: true
  attr :financial, :boolean, required: true
  attr :ai_configured, :boolean, required: true
  attr :explaining, :boolean, default: false

  def insight_card(assigns) do
    i = assigns.insight
    hidden_money? = i.financial and not assigns.financial

    assigns =
      assign(assigns,
        observed: figure(i, i.observed_value, assigns.locale, assigns.financial),
        baseline: figure(i, i.baseline_value, assigns.locale, assigns.financial),
        links: evidence_links(i),
        hidden_money: hidden_money?
      )

    ~H"""
    <article class="sxCard sxInsight" id={"insight-#{@insight.id}"} aria-labelledby={"insight-#{@insight.id}-title"}>
      <header class="sxInsightHead">
        <div class="sxInsightPills">
          <.severity_pill severity={@insight.severity} />
          <.state_pill state={@insight.state} />
          <.confidence_pill confidence={@insight.confidence} />
          <.store_badge :if={Map.get(@insight, :store) in ["apple", "google_play", "all"]} store={@insight.store} />
        </div>
        <h3 id={"insight-#{@insight.id}-title"}>{insight_kind(@insight.kind)}</h3>
        <p class="muted">
          <.link :if={@insight.app_id} navigate={"/sales/apps/#{@insight.app_id}"}>{@insight.app_name}</.link>
          <span :if={!@insight.app_id}>{dgettext("sales", "All apps")}</span>
          · {range_label(@insight.period_start, @insight.period_end, @locale)}
          <span :if={@insight.release_version}>· {dgettext("sales", "Version %{version}", version: @insight.release_version)}</span>
        </p>
      </header>

      <dl class="sxFactGrid sxInsightFigures">
        <div>
          <dt>{dgettext("sales", "Observed")}</dt>
          <dd>{@observed}</dd>
        </div>
        <div>
          <dt>{dgettext("sales", "Baseline")}</dt>
          <dd>{@baseline}</dd>
        </div>
        <div>
          <dt>{dgettext("sales", "Change")}</dt>
          <dd>{if @hidden_money, do: dash(), else: signed_pct(@insight.change_pct, @locale)}</dd>
        </div>
        <div>
          <dt>{dgettext("sales", "Sample size")}</dt>
          <dd>{count(@insight.sample_size, @locale)}</dd>
        </div>
      </dl>
      <p :if={@insight.metric} class="muted">
        {dgettext("sales", "Measure: %{metric}", metric: metric_label(@insight.metric))}
      </p>

      <.caveat_list caveats={@insight.caveats} locale={@locale} />

      <div :if={@insight.ai_summary} class="sxAiBox">
        <p class="sxAiLabel">
          <.icon name="insights" size={14} /> {dgettext(
            "sales",
            "AI explanation (generated, based only on the stored evidence)"
          )}
        </p>
        <p>{@insight.ai_summary}</p>
        <small :if={@insight.ai_model} class="muted">{dgettext("sales", "Model: %{model}", model: @insight.ai_model)}</small>
      </div>

      <footer class="sxInsightActions">
        <span :for={link <- @links} :if={!Map.get(link, :admin) or @admin}>
          <.link navigate={link.href} class="button ghost sm">{link.label}</.link>
        </span>
        <button
          :if={@editor and @insight.state == "open"}
          type="button"
          class="button secondary sm"
          phx-click="acknowledge"
          phx-value-id={@insight.id}
        >{dgettext("sales", "Acknowledge")}</button>
        <button
          :if={@editor and @insight.state != "resolved"}
          type="button"
          class="button secondary sm"
          phx-click="resolve"
          phx-value-id={@insight.id}
          data-confirm={dgettext("sales", "Mark this insight as resolved?")}
        >{dgettext("sales", "Resolve")}</button>
        <button
          :if={@editor and !@insight.ai_summary}
          type="button"
          class="button ghost sm"
          phx-click="explain"
          phx-value-id={@insight.id}
          disabled={@explaining or not @ai_configured}
          aria-describedby={if !@ai_configured, do: "ai-hint-#{@insight.id}"}
        >
          <.icon name="insights" size={14} />
          {if @explaining, do: dgettext("sales", "Explaining …"), else: dgettext("sales", "Explain with AI")}
        </button>
        <small :if={@editor and !@ai_configured and !@insight.ai_summary} id={"ai-hint-#{@insight.id}"} class="muted">
          {dgettext("sales", "AI is not configured.")}
        </small>
      </footer>
    </article>
    """
  end
end
