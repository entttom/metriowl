defmodule ReviewRelayWeb.AsoLive.App do
  @moduledoc """
  `/aso/apps/:id`: store listing work for one app. Tabs (`?tab=`): listing (read store texts, sync, enter by hand,
  change history), analysis (rule findings and score), suggestions (AI proposals with rule checks, accept/dismiss),
  keywords (ideas from reviews), localizations and conversion around listing changes.

  Nothing here writes to a store: "accept" means "I will apply it myself". An app the user may not access is a 404.
  """
  use ReviewRelayWeb, :live_view

  import ReviewRelayWeb.ReviewsLive.Helpers, only: [result: 2]
  import ReviewRelayWeb.SalesComponents, only: [filter_bar: 1, async_boundary: 1]

  alias ReviewRelay.{Actor, UserError}
  alias ReviewRelay.AI.OpenAI
  alias ReviewRelay.ASO.{Analyses, Conversion, KeywordIdeas, Listings, Localization, MetadataSync, Rules, Suggestions}
  alias ReviewRelayWeb.AsoLive.Tabs
  alias ReviewRelayWeb.{I18n, SalesLive.State}

  @tabs ~w(listing analysis suggestions keywords localizations conversion)
  @stores ~w(apple google_play)
  @locale_pattern ~r/\A[A-Za-z]{2,3}([_-][A-Za-z0-9]{2,8})*\z/

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    actor = socket.assigns.current_actor

    case State.fetch_app(actor, id) do
      nil ->
        raise ReviewRelayWeb.ReviewsLive.NotFoundError

      app ->
        {:ok,
         assign(socket,
           app: app,
           page_title: "ASO · #{app.name}",
           editor?: Actor.editor?(actor),
           admin?: Actor.admin?(actor),
           ai_configured?: ai_configured?(actor),
           busy: MapSet.new(),
           report: Phoenix.LiveView.AsyncResult.loading(),
           sync_summary: nil,
           tab: "listing"
         )}
    end
  end

  defp ai_configured?(actor) do
    OpenAI.configured?(actor.tenant_id)
  rescue
    _ -> false
  end

  @impl true
  def handle_params(params, _uri, socket) do
    actor = socket.assigns.current_actor
    app = socket.assigns.app
    listings = Listings.list(actor, app.id)
    tab = if params["tab"] in @tabs, do: params["tab"], else: "listing"
    store = pick_store(params["store"], listings, app)
    store_locales = listings |> Enum.filter(&(&1.store == store)) |> Enum.map(& &1.locale) |> Enum.uniq()
    locale = pick_locale(params["locale"], store_locales, app)

    socket =
      socket
      |> assign(
        tab: tab,
        listings: listings,
        store: store,
        store_locales: store_locales,
        sel_locale: locale,
        status: params["status"] || default_status(tab),
        category: params["category"] || "",
        filters: State.parse(params, actor, app_id: app.id)
      )
      |> load_tab(tab)

    {:noreply, socket}
  end

  defp default_status("suggestions"), do: "proposed"
  defp default_status(_), do: ""

  defp pick_store(store, _listings, _app) when store in @stores, do: store

  defp pick_store(_store, listings, app) do
    cond do
      listings != [] -> listings |> Enum.map(& &1.store) |> Enum.sort() |> List.first()
      app.apple_id not in [nil, ""] -> "apple"
      app.google_play_enabled -> "google_play"
      true -> "apple"
    end
  end

  defp pick_locale(requested, store_locales, app) do
    cond do
      is_binary(requested) and requested != "" -> requested
      app.primary_locale in store_locales -> app.primary_locale
      store_locales != [] -> List.first(store_locales)
      true -> app.primary_locale
    end
  end

  defp load_tab(socket, "listing") do
    %{current_actor: actor, app: app, listings: listings, store: store, sel_locale: locale} = socket.assigns
    listing = Enum.find(listings, &(&1.store == store and &1.locale == locale))
    history = if listing, do: Listings.history(actor, app.id, store, locale), else: []
    assign(socket, listing: listing, history: history)
  end

  defp load_tab(socket, "analysis"),
    do: assign(socket, analyses: Analyses.latest(socket.assigns.current_actor, socket.assigns.app.id))

  defp load_tab(socket, "suggestions") do
    opts = if socket.assigns.status == "proposed", do: [status: "proposed"], else: []
    assign(socket, suggestions: Suggestions.list(socket.assigns.current_actor, socket.assigns.app.id, opts))
  end

  defp load_tab(socket, "keywords") do
    opts =
      for {key, value} <- [category: socket.assigns.category, status: socket.assigns.status],
          value != "",
          do: {key, value}

    assign(socket, ideas: KeywordIdeas.list(socket.assigns.current_actor, socket.assigns.app.id, opts))
  end

  defp load_tab(socket, "localizations"),
    do: assign(socket, overview: Localization.overview(socket.assigns.current_actor, socket.assigns.app.id))

  defp load_tab(socket, "conversion") do
    %{current_actor: actor, app: app, filters: filters} = socket.assigns
    assign_async(socket, :report, fn -> {:ok, %{report: Conversion.report(actor, app.id, filters)}} end, reset: false)
  end

  defp reload(socket),
    do:
      socket
      |> assign(listings: Listings.list(socket.assigns.current_actor, socket.assigns.app.id))
      |> load_tab(socket.assigns.tab)

  # ------------------------------------------------------------------------------------------------ events

  @impl true
  def handle_event(event, params, socket), do: dispatch(event, clean(params), socket)

  # Event payloads are client controlled: nested values other than strings, string lists and flat string maps (the
  # listing form) are dropped, so the handlers below only ever see the shapes the forms send.
  @scalar_keys ~w(tab store locale category status id decision from_locale to_locale from to granularity compare country platform currency)

  defp clean(params) when is_map(params) do
    Map.new(params, fn
      {key, value} when key in @scalar_keys -> {key, if(is_binary(value), do: value, else: clean_scalar(value))}
      {key, value} -> {key, clean_value(value)}
    end)
  end

  defp clean(_params), do: %{}

  defp clean_scalar(value) when is_number(value) or is_boolean(value), do: to_string(value)
  defp clean_scalar(_value), do: ""

  defp clean_value(value) when is_binary(value), do: value
  defp clean_value(value) when is_number(value) or is_boolean(value), do: to_string(value)
  defp clean_value(list) when is_list(list), do: Enum.filter(list, &is_binary/1)

  defp clean_value(%{} = map) when not is_struct(map),
    do: map |> Enum.filter(fn {key, value} -> is_binary(key) and is_binary(value) end) |> Map.new()

  defp clean_value(_value), do: ""

  defp dispatch("select", params, socket) do
    {:noreply,
     push_patch(socket,
       to: aso_href(socket.assigns.app, params["tab"] || "listing", store: params["store"], locale: params["locale"])
     )}
  end

  defp dispatch("filter", params, socket) do
    query =
      State.form_query(params, socket.assigns.filters, socket.assigns.current_actor,
        apps: false,
        drop: ["apps"],
        app_id: socket.assigns.app.id
      )

    {:noreply,
     push_patch(socket, to: State.href("/aso/apps/#{socket.assigns.app.id}", query, %{"tab" => "conversion"}))}
  end

  defp dispatch("keyword_filter", params, socket) do
    {:noreply,
     push_patch(socket,
       to: aso_href(socket.assigns.app, "keywords", category: params["category"], status: params["status"])
     )}
  end

  defp dispatch(event, params, socket)
       when event in ~w(sync save_listing analyze generate decide generate_keywords keyword_status localize) do
    if socket.assigns.editor? do
      mutate(event, params, socket)
    else
      {:noreply, put_flash(socket, :error, dgettext("aso", "Only editors and admins can change data here."))}
    end
  end

  defp dispatch(_event, _params, socket), do: {:noreply, socket}

  defp mutate("sync", _params, socket) do
    actor = socket.assigns.current_actor
    app_id = socket.assigns.app.id
    {:noreply, run_async(socket, :sync, fn -> MetadataSync.sync_app(actor, app_id) end)}
  end

  defp mutate("save_listing", params, socket) do
    store = params["store"]
    locale = String.trim(params["locale"] || "")

    cond do
      store not in @stores ->
        {:noreply, put_flash(socket, :error, dgettext("aso", "Choose a store."))}

      not Regex.match?(@locale_pattern, locale) ->
        {:noreply, put_flash(socket, :error, dgettext("aso", "Enter a valid locale such as de-DE or en-US."))}

      true ->
        attrs =
          for field <- Rules.fields(store), into: %{}, do: {field, to_string(get_in(params, ["listing", field]) || "")}

        case Listings.save_manual(socket.assigns.current_actor, socket.assigns.app.id, store, locale, attrs) do
          {:ok, _listing} ->
            {:noreply,
             socket
             |> put_flash(:info, dgettext("aso", "Listing saved."))
             |> push_patch(to: aso_href(socket.assigns.app, "listing", store: store, locale: locale))}

          error ->
            {:noreply, result(socket, error)}
        end
    end
  end

  defp mutate("analyze", _params, socket) do
    case Analyses.run(socket.assigns.current_actor, socket.assigns.app.id, force: true) do
      {:ok, []} ->
        {:noreply,
         socket
         |> put_flash(:info, dgettext("aso", "Nothing to analyse yet. Sync or enter a listing first."))
         |> reload()}

      {:ok, _analyses} ->
        {:noreply, socket |> put_flash(:info, dgettext("aso", "Analysis updated.")) |> reload()}

      error ->
        {:noreply, result(socket, error)}
    end
  end

  defp mutate("generate", params, socket) do
    %{current_actor: actor, app: app} = socket.assigns
    store = params["store"]
    locale = params["locale"]
    fields = params |> Map.get("fields", []) |> List.wrap() |> Enum.filter(&(&1 in Rules.fields(store || "")))

    cond do
      not socket.assigns.ai_configured? ->
        {:noreply,
         put_flash(
           socket,
           :error,
           dgettext("aso", "AI is not configured. An administrator can set it up under AI settings.")
         )}

      store not in @stores or locale in [nil, ""] ->
        {:noreply, put_flash(socket, :error, dgettext("aso", "Choose a store and a locale with a listing."))}

      fields == [] ->
        {:noreply, put_flash(socket, :error, dgettext("aso", "Choose at least one field."))}

      true ->
        {:noreply, run_async(socket, :generate, fn -> Suggestions.generate(actor, app.id, store, locale, fields) end)}
    end
  end

  defp mutate("decide", %{"id" => id, "decision" => decision}, socket) when decision in ["accepted", "dismissed"] do
    case Suggestions.decide(socket.assigns.current_actor, id, String.to_existing_atom(decision)) do
      {:ok, _} ->
        message =
          if decision == "accepted",
            do: dgettext("aso", "Marked as accepted. Apply the text yourself in the store."),
            else: dgettext("aso", "Suggestion dismissed.")

        {:noreply, socket |> put_flash(:info, message) |> reload()}

      error ->
        {:noreply, result(socket, error)}
    end
  end

  defp mutate("decide", _params, socket),
    do: {:noreply, put_flash(socket, :error, dgettext("aso", "The action failed."))}

  defp mutate("generate_keywords", _params, socket) do
    actor = socket.assigns.current_actor
    app_id = socket.assigns.app.id
    {:noreply, run_async(socket, :keywords, fn -> KeywordIdeas.generate(actor, app_id, []) end)}
  end

  defp mutate("keyword_status", %{"id" => id, "status" => status}, socket)
       when status in ~w(suggested accepted dismissed) do
    case KeywordIdeas.set_status(socket.assigns.current_actor, id, status) do
      {:ok, _} -> {:noreply, reload(socket)}
      error -> {:noreply, result(socket, error)}
    end
  end

  defp mutate("keyword_status", _params, socket),
    do: {:noreply, put_flash(socket, :error, dgettext("aso", "The action failed."))}

  defp mutate("localize", params, socket) do
    %{current_actor: actor, app: app} = socket.assigns
    from = params["from_locale"]
    to = String.trim(params["to_locale"] || "")
    fields = params |> Map.get("fields", []) |> List.wrap() |> Enum.filter(&(&1 in Rules.fields(params["store"] || "")))

    cond do
      not socket.assigns.ai_configured? ->
        {:noreply,
         put_flash(
           socket,
           :error,
           dgettext("aso", "AI is not configured. An administrator can set it up under AI settings.")
         )}

      from in [nil, ""] or not Regex.match?(@locale_pattern, to) ->
        {:noreply,
         put_flash(
           socket,
           :error,
           dgettext("aso", "Choose a source locale and enter a valid target locale such as fr-FR.")
         )}

      fields == [] ->
        {:noreply, put_flash(socket, :error, dgettext("aso", "Choose at least one field."))}

      true ->
        {:noreply, run_async(socket, :localize, fn -> Localization.suggest(actor, app.id, from, to, fields) end)}
    end
  end

  defp run_async(socket, name, fun) do
    if MapSet.member?(socket.assigns.busy, name) do
      socket
    else
      socket |> update(:busy, &MapSet.put(&1, name)) |> start_async(name, fun)
    end
  end

  @impl true
  def handle_async(name, {:ok, result}, socket) do
    socket = update(socket, :busy, &MapSet.delete(&1, name))
    {:noreply, socket |> finish(name, result) |> reload()}
  end

  def handle_async(name, {:exit, _reason}, socket) do
    {:noreply,
     socket
     |> update(:busy, &MapSet.delete(&1, name))
     |> put_flash(:error, dgettext("aso", "The action failed."))}
  end

  defp finish(socket, :sync, {:ok, summary}) do
    socket
    |> assign(sync_summary: summary)
    |> put_flash(:info, dgettext("aso", "Sync finished."))
  end

  defp finish(socket, :generate, {:ok, suggestions}) do
    socket
    |> put_flash(:info, dgettext("aso", "%{count} suggestions created. Review them below.", count: length(suggestions)))
    |> push_patch(to: aso_href(socket.assigns.app, "suggestions", []))
  end

  defp finish(socket, :localize, {:ok, suggestions}) do
    socket
    |> put_flash(
      :info,
      dgettext("aso", "%{count} translation suggestions created. You find them on the Suggestions tab.",
        count: length(suggestions)
      )
    )
  end

  defp finish(socket, :keywords, {:ok, ideas}) do
    put_flash(socket, :info, dgettext("aso", "%{count} keyword ideas found.", count: length(ideas)))
  end

  defp finish(socket, _name, {:error, %UserError{} = error}),
    do: put_flash(socket, :error, I18n.error_message(error, socket.assigns.locale))

  defp finish(socket, _name, _other), do: put_flash(socket, :error, dgettext("aso", "The action failed."))

  # ------------------------------------------------------------------------------------------------ render

  defp aso_href(app, tab, params) do
    query =
      params
      |> Enum.reject(fn {_k, v} -> v in [nil, ""] end)
      |> Map.new(fn {k, v} -> {to_string(k), v} end)
      |> Map.put("tab", tab)

    "/aso/apps/#{app.id}?" <> URI.encode_query(query)
  end

  defp tab_items(assigns) do
    keep = [store: assigns.store, locale: assigns.sel_locale]

    for {key, label} <- [
          {"listing", dgettext("aso", "Listing")},
          {"analysis", dgettext("aso", "Analysis")},
          {"suggestions", dgettext("aso", "Suggestions")},
          {"keywords", dgettext("aso", "Keywords")},
          {"localizations", dgettext("aso", "Localizations")},
          {"conversion", dgettext("aso", "Conversion")}
        ] do
      %{
        key: key,
        label: label,
        href: aso_href(assigns.app, key, if(key in ["listing", "suggestions"], do: keep, else: []))
      }
    end
  end

  @impl true
  def render(assigns) do
    assigns =
      assign(assigns,
        tabs: tab_items(assigns),
        v: view(assigns)
      )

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
          title={@app.name}
          back={%{href: "/aso", label: "ASO"}}
          description={
            dgettext(
              "aso",
              "Rule checks, suggestions and keyword ideas for the store listing. Nothing is changed in the store."
            )
          }
        >
          <:actions>
            <.link navigate={"/sales/apps/#{@app.id}"} class="button ghost sm">{dgettext("aso", "Sales of this app")}</.link>
          </:actions>
        </.page_header>

        <.tabs items={@tabs} current={@tab} label={dgettext("aso", "ASO sections")} />

        <div :if={MapSet.size(@busy) > 0} aria-live="polite" class="aoBusy" role="status">
          {dgettext("aso", "Working …")}
        </div>

        <Tabs.listing_tab :if={@tab == "listing"} v={@v} />
        <Tabs.analysis_tab :if={@tab == "analysis"} v={@v} />
        <Tabs.suggestions_tab :if={@tab == "suggestions"} v={@v} />
        <Tabs.keywords_tab :if={@tab == "keywords"} v={@v} />
        <Tabs.localizations_tab :if={@tab == "localizations"} v={@v} />

        <div :if={@tab == "conversion"} class="aoConversionWrap">
          <.filter_bar
            filters={@filters}
            path={"/aso/apps/#{@app.id}"}
            fields={[:range, :country]}
            locale={@locale}
            drop={["apps"]}
            query_extra={%{"tab" => "conversion"}}
          />
          <.async_boundary :let={report} result={@report}>
            <Tabs.conversion_tab v={@v} report={report} />
          </.async_boundary>
        </div>
      </div>
    </Layouts.app>
    """
  end

  # Everything the tab components read, as one plain map (the assigns of the LiveView are not passed on).
  defp view(assigns) do
    base =
      Map.take(assigns, [
        :app,
        :locale,
        :editor?,
        :admin?,
        :ai_configured?,
        :busy,
        :sync_summary,
        :listings,
        :store,
        :store_locales,
        :sel_locale,
        :status,
        :category
      ])

    Map.merge(base, Map.take(assigns, [:listing, :history, :analyses, :suggestions, :ideas, :overview]))
    |> Map.put_new(:listing, nil)
    |> Map.put_new(:history, [])
    |> Map.put_new(:analyses, [])
    |> Map.put_new(:suggestions, [])
    |> Map.put_new(:ideas, [])
    |> Map.put_new(:overview, nil)
  end
end
