defmodule ReviewRelayWeb.ReviewsLive.Index do
  @moduledoc "Review work queue `/reviews` (`src/app/reviews/page.tsx`): scopes, filters, sort, 50/page, bulk bar, saved views, export."
  use ReviewRelayWeb, :live_view

  import ReviewRelayWeb.ReviewComponents
  import ReviewRelayWeb.ReviewsLive.Helpers, only: [actor: 1, tenant_id: 1, feedback: 2, flash: 3, flash: 4]

  require Ash.Query

  alias ReviewRelay.Auth.Access
  alias ReviewRelay.Reviews.{Actions, Bulk, Display, Labels, Records, SavedViews, WorkQueue}
  alias ReviewRelay.Tenancy
  alias ReviewRelayWeb.{Format, UILabels}

  @page_size 50

  @impl true
  def mount(_params, _session, socket) do
    actor = actor(socket)
    apps = ReviewRelay.Reviews.App |> Ash.Query.sort(name: :asc) |> Ash.read!(Tenancy.opts(actor))

    users =
      ReviewRelay.Accounts.User
      |> Ash.Query.filter(enabled == true)
      |> Ash.Query.sort(display_name: :asc)
      |> Ash.read!(Tenancy.opts(actor))

    {:ok,
     assign(socket,
       page_title: "Reviews",
       apps: apps,
       labels: Labels.enabled(actor.tenant_id),
       users: users,
       can_edit: Access.can_edit_reviews?(actor),
       admin: actor.role == "admin"
     )}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    actor = actor(socket)
    filters = WorkQueue.parse_params(params, socket.assigns.locale)
    page = max(1, ReviewRelayWeb.ReviewsLive.Helpers.parse_int(params["page"], 1))
    now = DateTime.utc_now()
    result = WorkQueue.query(actor, filters, page: page, page_size: @page_size, now: now)
    query = WorkQueue.query_string(filters)

    {:noreply,
     assign(socket,
       filters: filters,
       result: result,
       now: now,
       export_query: query,
       restorable: params == %{},
       saved_views: SavedViews.for_user(actor)
     )}
  end

  defp href(query) when query in [nil, ""], do: "/reviews"
  defp href(query), do: "/reviews?" <> query

  defp with_param(filters, key, value) do
    filters
    |> WorkQueue.query_string()
    |> URI.decode_query()
    |> then(&if(value in [nil, ""], do: Map.delete(&1, key), else: Map.put(&1, key, value)))
    |> ordered()
  end

  @order ~w(scope q app version rating status assignee label priority route sort page)
  defp ordered(map), do: @order |> Enum.filter(&Map.has_key?(map, &1)) |> Enum.map(&{&1, map[&1]}) |> URI.encode_query()

  defp scope_href(filters, "open"), do: filters |> with_param("scope", nil) |> href()
  defp scope_href(filters, scope), do: filters |> with_param("scope", scope) |> href()

  defp remove_href(filters, key), do: filters |> with_param(key, nil) |> href()

  defp page_href(filters, page) when page > 1, do: filters |> with_param("page", Integer.to_string(page)) |> href()
  defp page_href(filters, _page), do: filters |> with_param("page", nil) |> href()

  # Query of the current view as ReviewListMemory remembers it; the default view ("open", page 1) is "".
  defp page_query(filters, page) do
    filters
    |> with_param("page", if(page > 1, do: Integer.to_string(page)))
    |> URI.decode_query()
    |> then(&if(filters.scope == "open", do: Map.delete(&1, "scope"), else: &1))
    |> ordered()
  end

  defp reset_href(%{scope: "open"}), do: "/reviews"
  defp reset_href(%{scope: scope}), do: "/reviews?scope=#{scope}"

  # --------------------------------------------------------------------------------------------- events

  @impl true
  def handle_event("filter", params, socket) do
    scope = socket.assigns.filters.scope

    query =
      params
      |> Map.take(~w(q app version rating status assignee label priority route sort))
      |> Map.put("scope", if(scope == "open", do: nil, else: scope))
      |> Enum.reject(fn {_k, v} -> v in [nil, ""] end)
      |> Map.new()
      |> then(&if(Map.get(&1, "sort") == "date_desc", do: Map.delete(&1, "sort"), else: &1))
      |> Map.update("q", nil, &String.trim/1)
      |> Enum.reject(fn {_k, v} -> v in [nil, ""] end)
      |> Map.new()
      |> ordered()

    {:noreply, push_patch(socket, to: href(query))}
  end

  # A bare /reviews (nav, breadcrumb, "back to the list") reopens the view this tab used last (hook ReviewListMemory).
  def handle_event("restore_view", %{"query" => query}, socket) when is_binary(query) do
    if socket.assigns.restorable do
      {:noreply, push_patch(socket, to: query |> decode_query() |> ordered() |> href(), replace: true)}
    else
      {:noreply, socket}
    end
  end

  def handle_event("claim", %{"reviewId" => review_id, "editVersion" => version}, socket) do
    actor = actor(socket)

    socket =
      with {:ok, review, app} <- Records.review_and_app(actor, review_id),
           {:ok, _} <-
             Actions.assign(tenant_id(socket), actor, review, app, :claim,
               expected_version: ReviewRelayWeb.ReviewsLive.Helpers.parse_int(version, -1)
             ) do
        flash(socket, :info, {"Review wurde dir zugewiesen.", "The review was assigned to you."})
      else
        {:error, reason} -> assign_error(socket, reason)
      end

    {:noreply, push_patch(socket, to: page_href(socket.assigns.filters, socket.assigns.result.current_page))}
  end

  def handle_event("bulk", params, socket) do
    actor = actor(socket)
    action = Bulk.parse_action(params["action"])

    socket =
      cond do
        not socket.assigns.can_edit ->
          flash(
            socket,
            :error,
            {"Mit Leserechten können keine Reviews bearbeitet werden.", "Read-only users cannot update reviews."}
          )

        is_nil(action) ->
          flash(socket, :error, {"Bitte eine Sammelaktion auswählen.", "Please choose a bulk action."})

        match?({:assign, _}, action) and not socket.assigns.admin ->
          flash(
            socket,
            :error,
            {"Nur Admins können Reviews anderen Benutzern zuweisen.", "Only admins can assign reviews to other users."}
          )

        match?({:label, _, _}, action) and not label_enabled?(socket, action) ->
          flash(socket, :error, {"Das ausgewählte Label ist nicht verfügbar.", "The selected label is not available."})

        true ->
          ids =
            if params["selectAll"] == "1",
              do: WorkQueue.ids_for_filters(actor, socket.assigns.filters, Bulk.max_ids()),
              else: Bulk.normalize_ids(List.wrap(params["ids"]))

          run_bulk(socket, ids, action)
      end

    {:noreply, push_patch(socket, to: page_href(socket.assigns.filters, socket.assigns.result.current_page))}
  end

  defp decode_query(query) do
    URI.decode_query(query)
  rescue
    ArgumentError -> %{}
  end

  defp label_enabled?(socket, {:label, id, _}), do: Enum.any?(socket.assigns.labels, &(&1.id == id))

  defp run_bulk(socket, nil, _action) do
    max = Bulk.max_ids()

    flash(
      socket,
      :error,
      {"Bitte höchstens #{max} Reviews auf einmal bearbeiten.", "Please update at most #{max} reviews at once."}
    )
  end

  defp run_bulk(socket, [], _action),
    do: flash(socket, :error, {"Bitte zuerst Reviews auswählen.", "Please select reviews first."})

  defp run_bulk(socket, ids, action) do
    result = Bulk.apply(tenant_id(socket), actor(socket), ids, action)

    case Bulk.feedback(result) do
      %{error: text} -> flash(socket, :error, text)
      %{success: text} = fb -> flash(socket, :info, text, fb[:detail])
    end
  end

  defp assign_error(socket, :already_assigned),
    do:
      flash(
        socket,
        :error,
        {"Dieser Review ist bereits einem anderen Bearbeiter zugewiesen.",
         "This review is already assigned to another editor."},
        {"Bitte einen Admin um Umverteilung bitten.", "Please ask an admin to reassign it."}
      )

  defp assign_error(socket, :conflict),
    do:
      flash(
        socket,
        :error,
        {"Der Review wurde zwischenzeitlich von jemand anderem geändert.",
         "The review was changed by someone else in the meantime."},
        {"Die Ansicht wird aktualisiert. Bitte die Zuweisung danach erneut durchführen.",
         "The view is being refreshed. Please repeat the assignment afterwards."}
      )

  defp assign_error(socket, :invalid_assignee),
    do:
      flash(
        socket,
        :error,
        {"Dieser Benutzer kann der App nicht als Bearbeiter zugewiesen werden.",
         "This user cannot be assigned as an editor for this app."}
      )

  defp assign_error(socket, :not_found),
    do:
      feedback(
        socket,
        ReviewRelay.Reviews.Feedback.error({"Der Review wurde nicht gefunden.", "The review was not found."})
      )

  defp assign_error(socket, _),
    do:
      flash(
        socket,
        :error,
        {"Du hast keine Berechtigung, Reviews zuzuweisen.", "You do not have permission to assign reviews."}
      )

  # --------------------------------------------------------------------------------------------- view helpers

  defp sort_label("date_asc", l), do: ReviewRelayWeb.I18n.tr(l, "Älteste zuerst", "Oldest first")
  defp sort_label("rating_desc", l), do: ReviewRelayWeb.I18n.tr(l, "Höchste Bewertung zuerst", "Highest rating first")
  defp sort_label("sla_asc", l), do: ReviewRelayWeb.I18n.tr(l, "SLA-Fälligkeit zuerst", "SLA due first")
  defp sort_label(_, l), do: ReviewRelayWeb.I18n.tr(l, "Niedrigste Bewertung zuerst", "Lowest rating first")

  defp active_filters(assigns) do
    f = assigns.filters
    l = assigns.locale
    t = fn de, en -> ReviewRelayWeb.I18n.tr(l, de, en) end
    app_name = fn id -> Enum.find_value(assigns.apps, id, &(&1.id == id && &1.name)) end
    user_name = fn id -> Enum.find_value(assigns.users, id, &(&1.id == id && &1.display_name)) end
    label_name = fn id -> Enum.find_value(assigns.labels, id, &(&1.id == id && &1.name)) end

    [
      f.query != "" && {"q", "#{t.("Suche", "Search")}: “#{f.query}”"},
      f.app_id != "" && {"app", "App: #{app_name.(f.app_id)}"},
      f.rating > 0 && {"rating", "#{f.rating} ★"},
      f.app_version != "" && {"version", "#{t.("Version", "Version")}: #{f.app_version}"},
      f.status != "" && {"status", "Status: #{UILabels.review_status_label(f.status, l)}"},
      f.assignee_id != "" &&
        {"assignee",
         "#{t.("Bearbeiter", "Assignee")}: #{if f.assignee_id == "unassigned", do: t.("Nicht zugewiesen", "Unassigned"), else: user_name.(f.assignee_id)}"},
      f.label_id != "" && {"label", "Label: #{label_name.(f.label_id)}"},
      f.priority != "" && {"priority", "#{t.("Priorität", "Priority")}: #{UILabels.priority_label(f.priority, l)}"},
      f.route != "" && {"route", "Route: #{UILabels.route_label(f.route, l)}"},
      f.sort != "date_desc" && {"sort", "#{t.("Sortierung", "Sort")}: #{sort_label(f.sort, l)}"}
    ]
    |> Enum.filter(& &1)
  end

  defp advanced_count(f) do
    [
      f.app_version,
      f.status,
      f.assignee_id,
      f.label_id,
      f.priority,
      f.route,
      if(f.sort != "date_desc", do: f.sort, else: "")
    ]
    |> Enum.count(&(&1 != ""))
  end

  defp scope_tabs(assigns) do
    l = assigns.locale
    t = fn de, en -> ReviewRelayWeb.I18n.tr(l, de, en) end
    counts = assigns.result.scope_counts

    [
      {"open", t.("Offen", "Open")},
      (assigns.can_edit or assigns.filters.scope == "mine") && {"mine", t.("Meine offenen", "My open")},
      {"unassigned", t.("Nicht zugewiesen", "Unassigned")},
      {"overdue", t.("SLA überfällig", "SLA overdue")},
      {"all", t.("Alle", "All")}
    ]
    |> Enum.filter(& &1)
    |> Enum.map(fn {scope, label} ->
      count = Map.fetch!(counts, WorkQueue.scope_key(scope))

      %{
        key: scope,
        href: scope_href(assigns.filters, scope),
        label: label,
        count: count,
        count_label: "#{count} #{t.("Reviews", "reviews")}"
      }
    end)
  end

  # "Alle · App X · +2 Filter" – names the remembered view on the review workspace's back link.
  defp list_label(assigns, tabs, active) do
    f = assigns.filters
    others = Enum.count(active, fn {key, _} -> key != "app" end)

    [
      Enum.find_value(tabs, &(&1.key == f.scope && &1.label)),
      f.app_id != "" && Enum.find_value(assigns.apps, f.app_id, &(&1.id == f.app_id && &1.name)),
      others > 0 && ReviewRelayWeb.I18n.tr(assigns.locale, "+#{others} Filter", "+#{others} filters")
    ]
    |> Enum.filter(& &1)
    |> Enum.join(" · ")
  end

  defp meta(review) do
    [
      (review.app && review.app.name) || "—",
      Display.review_store_name(review),
      review.app_version && "v#{review.app_version}",
      review.territory,
      review.reviewer_nickname
    ]
    |> Enum.filter(&(&1 not in [nil, ""]))
  end

  defp triage(review, key) do
    case review.triage_state do
      %{} = state -> Map.get(state, key)
      _ -> nil
    end
  end

  defp assignee_name(review, users) do
    (is_struct(review.assigned_user) && review.assigned_user.display_name) ||
      Enum.find_value(users, &(&1.id == review.assigned_user_id && &1.display_name))
  end

  @impl true
  def render(assigns) do
    active = active_filters(assigns)
    tabs = scope_tabs(assigns)

    assigns =
      assign(assigns,
        active: active,
        tabs: tabs,
        list_label: list_label(assigns, tabs, active),
        saved_views_href:
          if(assigns.export_query == "",
            do: "/reviews/views",
            else: "/reviews/views?query=" <> URI.encode_www_form(assigns.export_query)
          ),
        assignable: Enum.filter(assigns.users, &(&1.role != "viewer"))
      )

    ~H"""
    <Layouts.app
      flash={@flash}
      current_actor={@current_actor}
      nav_counts={@nav_counts}
      current_path={@current_path}
      locale={@locale}
      theme={@theme}
      main_class="reviewsPage"
    >
      <.page_header
        class="reviewsHeader"
        title="Reviews"
        description={
          tx(
            "Deine Arbeitsliste für neue Bewertungen, Antworten und Eskalationen.",
            "Your work queue for new reviews, responses and escalations."
          )
        }
      >
        <:actions>
          <details class="menu reviewsPageActions">
            <summary class="button secondary">
              {tx("Ansicht & Export", "View & export")}<span aria-hidden="true" class="rqBulkCaret">▾</span>
            </summary>
            <div class="menuPanel rqViewMenu" role="group" aria-label={tx("Ansicht & Export", "View & export")}>
              <span class="rqBulkMenuHeading">{tx("Gespeicherte Ansichten", "Saved views")}</span>
              <.link
                :for={view <- Enum.take(@saved_views, 8)}
                class="menuItem"
                patch={href(view.query_string)}
                aria-current={if view.query_string == @export_query, do: "page"}
              >{view.name}</.link>
              <span :if={@saved_views == []} class="rqMenuNote">{tx(
                "Noch keine gespeicherte Ansicht.",
                "No saved view yet."
              )}</span>
              <.link class="menuItem" navigate={@saved_views_href}>{tx(
                "Aktuelle Filter speichern …",
                "Save current filters …"
              )}</.link>
              <.link :if={@saved_views != []} class="menuItem" navigate="/reviews/views">{tx(
                "Ansichten verwalten",
                "Manage views"
              )}</.link>
              <span class="rqBulkMenuHeading">{tx("Exportieren", "Export")}</span>
              <a
                class="menuItem"
                href={"/api/reviews/export?format=csv" <> if(@export_query != "", do: "&" <> @export_query, else: "")}
              >{tx("Als CSV exportieren", "Export as CSV")}</a>
              <a
                class="menuItem"
                href={"/api/reviews/export?format=json" <> if(@export_query != "", do: "&" <> @export_query, else: "")}
              >{tx("Als JSON exportieren", "Export as JSON")}</a>
            </div>
          </details>
          <.link :if={@can_edit} class="button" navigate="/reviews/inbox-zero">{tx("Fokusmodus", "Focus mode")}</.link>
        </:actions>
      </.page_header>

      <div
        id="rq-list-memory"
        phx-hook="ReviewListMemory"
        data-query={page_query(@filters, @result.current_page)}
        data-label={@list_label}
        data-restorable={if @restorable, do: "1"}
        hidden
      >
      </div>

      <.tabs
        class={["rqScopeTabs", @result.scope_counts.overdue > 0 && "rqHasOverdue"]}
        label={tx("Review-Arbeitslisten", "Review work queues")}
        current={@filters.scope}
        items={@tabs}
      />

      <form class="card reviewsFilterCard" method="get" action="/reviews" phx-submit="filter" id="rqFilterForm">
        <input :if={@filters.scope != "open"} type="hidden" name="scope" value={@filters.scope} />
        <input type="checkbox" id="rqFilterToggle" class="rqFilterToggle" aria-controls="rqFilterPanel" />
        <div class="reviewsQuickFilters" id="rqFilterPanel">
          <label class="reviewSearchField">
            <span class="reviewSearchLabel">{tx("Review suchen", "Search reviews")}</span>
            <input
              type="search"
              enterkeyhint="search"
              name="q"
              value={@filters.query}
              placeholder={tx("Review, App, Autor, Antwort …", "Review, app, reviewer, response …")}
            />
          </label>
          <label for="rqFilterToggle" class="button secondary rqFilterToggleButton">
            <span>{tx("Filter", "Filters")}</span>
            <span :if={Enum.count(@active, fn {k, _} -> k != "q" end) > 0} class="count">{Enum.count(@active, fn {k, _} ->
              k != "q"
            end)}</span>
            <span class="srOnly">{tx(" anzeigen", " show")}</span>
          </label>
          <label class="rqFilterExtra">
            App
            <select name="app">
              <option value="">{tx("Alle Apps", "All apps")}</option>
              <option :for={app <- @apps} value={app.id} selected={app.id == @filters.app_id}>{app.name}</option>
            </select>
          </label>
          <label class="rqFilterExtra">
            {tx("Bewertung", "Rating")}
            <select name="rating">
              <option value="">{tx("Alle Sterne", "All ratings")}</option>
              <option :for={rating <- 1..5} value={rating} selected={rating == @filters.rating}>{rating} ★</option>
            </select>
          </label>
          <button class="button reviewsFilterButton rqFilterExtra">{tx("Anwenden", "Apply")}</button>
        </div>

        <details class="reviewsAdvancedFilters rqFilterExtra">
          <summary>
            <span>{tx("Weitere Filter", "More filters")}</span>
            <%= if advanced_count(@filters) > 0 do %>
              <span class="badge">{advanced_count(@filters)} {tx("aktiv", "active")}</span>
            <% else %>
              <span class="muted">{tx(
                "Version, Status, Bearbeiter, Label, Priorität …",
                "Version, status, assignee, label, priority …"
              )}</span>
            <% end %>
          </summary>
          <div class="reviewsAdvancedGrid">
            <label>
              {tx("App-Version", "App version")}
              <select name="version">
                <option value="">{tx("Alle Versionen", "All versions")}</option>
                <option :for={version <- @result.versions} value={version} selected={version == @filters.app_version}>
                  {version}
                </option>
              </select>
            </label>
            <label>
              Status
              <select name="status">
                <option value="">{tx("Alle Status", "All statuses")}</option>
                <option :for={status <- @result.statuses} value={status} selected={status == @filters.status}>
                  {UILabels.review_status_label(status, @locale)}
                </option>
              </select>
            </label>
            <label>
              {tx("Bearbeiter", "Assignee")}
              <select name="assignee">
                <option value="">{tx("Alle", "All")}</option>
                <option value="unassigned" selected={@filters.assignee_id == "unassigned"}>
                  {tx("Nicht zugewiesen", "Unassigned")}
                </option>
                <option :for={user <- @users} value={user.id} selected={user.id == @filters.assignee_id}>
                  {user.display_name}
                </option>
              </select>
            </label>
            <label>
              Label
              <select name="label">
                <option value="">{tx("Alle Labels", "All labels")}</option>
                <option :for={label <- @labels} value={label.id} selected={label.id == @filters.label_id}>
                  {label.name}
                </option>
              </select>
            </label>
            <label>
              {tx("Priorität", "Priority")}
              <select name="priority">
                <option value="">{tx("Alle Prioritäten", "All priorities")}</option>
                <option :for={p <- ~w(urgent high normal low)} value={p} selected={p == @filters.priority}>
                  {UILabels.priority_label(p, @locale)}
                </option>
              </select>
            </label>
            <label>
              {tx("Route", "Route")}
              <select name="route">
                <option value="">{tx("Alle Routen", "All routes")}</option>
                <option :for={r <- ~w(general support development)} value={r} selected={r == @filters.route}>
                  {UILabels.route_label(r, @locale)}
                </option>
              </select>
            </label>
            <label>
              {tx("Sortierung", "Sort by")}
              <select name="sort">
                <option value="date_desc" selected={@filters.sort == "date_desc"}>
                  {tx("Datum: Neueste zuerst", "Date: newest first")}
                </option>
                <option value="date_asc" selected={@filters.sort == "date_asc"}>
                  {tx("Datum: Älteste zuerst", "Date: oldest first")}
                </option>
                <option value="rating_desc" selected={@filters.sort == "rating_desc"}>
                  {tx("Bewertung: Höchste zuerst", "Rating: highest first")}
                </option>
                <option value="rating_asc" selected={@filters.sort == "rating_asc"}>
                  {tx("Bewertung: Niedrigste zuerst", "Rating: lowest first")}
                </option>
                <option value="sla_asc" selected={@filters.sort == "sla_asc"}>
                  {tx("SLA: Fälligkeit zuerst", "SLA: due first")}
                </option>
              </select>
            </label>
          </div>
        </details>

        <div :if={@active != []} class="reviewsActiveFilters" aria-label={tx("Aktive Filter", "Active filters")}>
          <.link
            :for={{key, label} <- @active}
            class="reviewsFilterChip"
            patch={remove_href(@filters, key)}
            aria-label={"#{tx("Filter entfernen", "Remove filter")}: #{label}"}
          ><span>{label}</span><span aria-hidden="true">×</span></.link>
        </div>

        <div class="reviewsFilterFooter">
          <span class="muted">{@result.matched_count} {tx("Treffer", "results")}{if @active != [],
            do: " · #{length(@active)} #{tx("Filter aktiv", "filters active")}"}</span>
          <.link :if={@active != []} class="reviewsResetLink" patch={reset_href(@filters)}>{tx(
            "Alle Filter zurücksetzen",
            "Reset all filters"
          )}</.link>
        </div>
      </form>

      <div class="card flush rqTableCard">
        <table class={["rqTable", @can_edit && "hasSelect"]}>
          <caption class="srOnly">
            {tx("Reviews", "Reviews")} · {@result.page_start}–{@result.page_end} {tx("von", "of")} {@result.matched_count}
          </caption>
          <thead>
            <tr>
              <th :if={@can_edit} scope="col" class="rqColSelect">
                <input
                  :if={@result.rows != []}
                  type="checkbox"
                  class="rqSelectInput"
                  id="rqPageToggle"
                  phx-hook="BulkPageToggle"
                  data-form="rqBulk"
                  aria-label={tx("Alle Reviews dieser Seite auswählen", "Select all reviews on this page")}
                />
                <span class="srOnly">{tx("Auswahl", "Selection")}</span>
              </th>
              <th scope="col" class="rqColMain">{tx("Review", "Review")}</th>
              <th scope="col" class="rqColStatus">{tx("Status", "Status")}</th>
              <th scope="col" class="rqColSla">SLA</th>
              <th scope="col" class="rqColAssignee">{txc("owner", "Zuständig", "Assignee")}</th>
              <th scope="col" class="rqColActions"><span class="srOnly">{tx("Aktionen", "Actions")}</span></th>
            </tr>
          </thead>
          <tbody data-bulk-table="rqBulk">
            <tr
              :for={review <- @result.rows}
              id={"rq-#{review.id}"}
              class="rqRow"
              phx-hook="RowLink"
              data-href={"/reviews/#{review.id}"}
              data-label={
                tx("Review öffnen: %{excerpt}", "Open review: %{excerpt}",
                  excerpt: Display.excerpt(review) |> blank_excerpt(@locale)
                )
              }
            >
              <td :if={@can_edit} class="rqSelectCell">
                <label class="rqSelect">
                  <input class="rqSelectInput" type="checkbox" name="ids[]" value={review.id} form="rqBulk" />
                  <span class="srOnly">{tx("Auswählen: %{excerpt}", "Select: %{excerpt}",
                    excerpt: Display.excerpt(review) |> blank_excerpt(@locale)
                  )}</span>
                </label>
              </td>
              <td class="rqMain">
                <div class="rqHeadline">
                  <.stars rating={review.rating} locale={@locale} />
                  <.link class="rqTitle" navigate={"/reviews/#{review.id}"}>{Display.headline(review.title) || review.body ||
                    tx("Review ohne Text", "Review without text")}</.link>
                </div>
                <p :if={Display.headline(review.title) && review.body} class="rqExcerpt">{review.body}</p>
                <div class="rqMeta">
                  <span :for={item <- meta(review)}>{item}</span>
                  <.rel_time value={review.apple_created_at || review.created_at} locale={@locale} now={@now} />
                  <span :for={name <- Map.get(@result.labels_by_review, review.id, [])} class="rqLabel">{name}</span>
                </div>
              </td>
              <td class="rqStatusCell">
                <div class="rqStatusStack">
                  <.review_status status={review.status} locale={@locale} />
                  <.priority_tag priority={triage(review, :priority)} route={triage(review, :route)} locale={@locale} />
                  <span
                    :if={review.error}
                    class="badge bad"
                    title={tx("Die letzte Verarbeitung ist fehlgeschlagen.", "The last processing attempt failed.")}
                  >{tx("Fehler", "Error")}</span>
                </div>
              </td>
              <td class="rqSlaCell">
                <.sla_tag status={review.status} sla_due_at={review.sla_due_at} locale={@locale} now={@now} />
                <span
                  :if={is_nil(review.sla_due_at) or Display.closed_status?(review.status)}
                  class="rqEmpty"
                  aria-label={tx("Keine SLA", "No SLA")}
                >—</span>
              </td>
              <td class="rqAssigneeCell">
                <%= cond do %>
                  <% review.assigned_user_id -> %>
                    <span
                      class="rqAssignee"
                      title={
                        review.assigned_at &&
                          "#{tx("Zugewiesen", "Assigned")} · #{Format.date_time(review.assigned_at, @locale)}"
                      }
                    >
                      <span class="avatar sm" aria-hidden="true">{initials(assignee_name(review, @users) || "?")}</span>
                      <span>{assignee_name(review, @users) || tx("Unbekannt", "Unknown")}</span>
                    </span>
                  <% @can_edit and not Display.closed_status?(review.status) -> %>
                    <form class="rqClaim" phx-submit="claim">
                      <input type="hidden" name="reviewId" value={review.id} />
                      <input type="hidden" name="editVersion" value={review.edit_version} />
                      <span class="rqUnassigned">{tx("Nicht zugewiesen", "Unassigned")}</span>
                      <button
                        class="button secondary sm rqClaimButton"
                        aria-label={
                          tx("Review übernehmen: %{excerpt}", "Claim review: %{excerpt}",
                            excerpt: Display.excerpt(review) |> blank_excerpt(@locale)
                          )
                        }
                      >{tx("Übernehmen", "Claim")}</button>
                    </form>
                  <% true -> %>
                    <span class="rqUnassigned">—</span>
                <% end %>
              </td>
              <td class="rqActionsCell">
                <details class="menu rqMenu">
                  <summary
                    class="button ghost sm icon"
                    aria-label={tx("Weitere Aktionen", "More actions")}
                    title={tx("Weitere Aktionen", "More actions")}
                  >
                    <span aria-hidden="true">⋯</span>
                  </summary>
                  <div class="menuPanel" role="menu">
                    <.link class="menuItem" role="menuitem" navigate={"/reviews/#{review.id}"}>
                      {if @can_edit and not Display.closed_status?(review.status),
                        do: tx("Antworten", "Respond"),
                        else: tx("Öffnen", "Open")}
                    </.link>
                    <.link class="menuItem" role="menuitem" navigate={"/reviews/#{review.id}/similar"}>{tx(
                      "Kontext & ähnliche Reviews",
                      "Context & similar reviews"
                    )}</.link>
                    <.link class="menuItem" role="menuitem" navigate={"/reviews/#{review.id}/tools"}>{tx(
                      "Aktionen & Übergabe",
                      "Actions & handoff"
                    )}</.link>
                  </div>
                </details>
              </td>
            </tr>
            <tr :if={@result.rows == []} class="rqEmptyRow">
              <td colspan={if @can_edit, do: 6, else: 5}>
                <div class="emptyState">
                  <h3>
                    {if @result.has_accessible_reviews,
                      do: tx("Keine passenden Reviews", "No matching reviews"),
                      else: txc("queue", "Noch keine Reviews vorhanden", "No reviews yet")}
                  </h3>
                  <p>
                    <%= cond do %>
                      <% @result.has_accessible_reviews and @filters.scope in ~w(open mine unassigned overdue) -> %>
                        {tx(
                          "In dieser Arbeitsliste ist gerade nichts offen. Passe die Filter an oder wechsle die Liste.",
                          "Nothing is open in this work queue right now. Adjust the filters or switch lists."
                        )}
                      <% @result.has_accessible_reviews -> %>
                        {tx("Passe die Filter an oder setze sie zurück.", "Adjust the filters or reset them.")}
                      <% @admin -> %>
                        {tx(
                          "Verbinde einen Store, übernimm deine Apps und rufe die ersten Reviews ab – die Einrichtung führt dich durch alle Schritte.",
                          "Connect a store, import your apps and fetch the first reviews – the setup guides you through every step."
                        )}
                      <% true -> %>
                        {tx(
                          "Für deine freigegebenen Apps sind derzeit keine Reviews vorhanden. Falls noch kein Store verbunden ist, muss das zuerst ein Administrator erledigen.",
                          "There are currently no reviews for the apps you can access. If no store is connected yet, an administrator needs to do that first."
                        )}
                    <% end %>
                  </p>
                  <%= cond do %>
                    <% @result.has_accessible_reviews -> %>
                      <.link class="button secondary" patch={reset_href(@filters)}>{tx(
                        "Filter zurücksetzen",
                        "Reset filters"
                      )}</.link>
                    <% @admin -> %>
                      <.link class="button" navigate="/onboarding">{tx("Einrichtung öffnen", "Open setup")}</.link>
                    <% true -> %>
                  <% end %>
                </div>
              </td>
            </tr>
          </tbody>
        </table>
      </div>

      <form
        :if={@can_edit and @result.rows != []}
        id="rqBulk"
        class="rqBulkBar"
        phx-submit="bulk"
        phx-hook="BulkBar"
        data-matched={@result.matched_count}
        data-max={Bulk.max_ids()}
        data-locale={@locale}
        aria-label={tx("Sammelaktionen für ausgewählte Reviews", "Bulk actions for selected reviews")}
      >
        <div class="rqBulkSelection">
          <span class="rqBulkStatic">{tx("Für ausgewählte Reviews:", "For selected reviews:")}</span>
          <span class="rqBulkCount" aria-live="polite" aria-atomic="true" data-bulk-count>{tx(
            "%{count} ausgewählt",
            "%{count} selected",
            count: 0
          )}</span>
          <button type="button" class="button ghost sm rqBulkClear" data-bulk-clear>{tx(
            "Auswahl aufheben",
            "Clear selection"
          )}</button>
          <label :if={@result.matched_count > length(@result.rows)} class="checkRow rqBulkAll">
            <input type="checkbox" name="selectAll" value="1" />
            <span>
              {if @result.matched_count > Bulk.max_ids(),
                do:
                  tx("Alle Treffer (die ersten %{max} von %{count})", "All matching (first %{max} of %{count})",
                    max: Bulk.max_ids(),
                    count: @result.matched_count
                  ),
                else: tx("Alle %{count} Treffer auswählen", "Select all %{count} matching", count: @result.matched_count)}
            </span>
          </label>
        </div>
        <div class="rqBulkActions">
          <button class="button sm" name="action" value="claim">{tx("Übernehmen", "Claim")}</button>
          <details class="menu rqMenu rqBulkMenu">
            <summary class="button secondary sm">
              {tx("Zuweisen", "Assign")}<span aria-hidden="true" class="rqBulkCaret">▾</span>
            </summary>
            <div class="menuPanel left" role="group" aria-label={tx("Zuweisen", "Assign")}>
              <span :if={@admin} class="rqBulkMenuHeading">{tx("Zuweisen an", "Assign to")}</span>
              <%= if @admin do %>
                <button :for={user <- @assignable} class="menuItem" name="action" value={"assign:#{user.id}"}>
                  {if user.id == @current_actor.user_id,
                    do: tx("%{name} (ich)", "%{name} (me)", name: user.display_name),
                    else: user.display_name}
                </button>
              <% end %>
              <button class="menuItem" name="action" value="unassign">{tx("Zuweisung aufheben", "Unassign")}</button>
            </div>
          </details>
          <details class="menu rqMenu rqBulkMenu">
            <summary class="button secondary sm">
              {tx("Erledigen", "Resolve")}<span aria-hidden="true" class="rqBulkCaret">▾</span>
            </summary>
            <div class="menuPanel left" role="group" aria-label={tx("Erledigen", "Resolve")}>
              <button class="menuItem" name="action" value="status:no_reply">{tx("Keine Antwort nötig", "No reply needed")}</button>
              <button class="menuItem" name="action" value="status:ignored">{tx("Ignorieren", "Ignore")}</button>
            </div>
          </details>
          <details class="menu rqMenu rqBulkMenu">
            <summary class="button secondary sm">
              {tx("Zurückstellen", "Snooze")}<span aria-hidden="true" class="rqBulkCaret">▾</span>
            </summary>
            <div class="menuPanel left" role="group" aria-label={tx("Zurückstellen", "Snooze")}>
              <button class="menuItem" name="action" value="snooze:24">{tx("24 Stunden", "24 hours")}</button>
              <button class="menuItem" name="action" value="snooze:72">{tx("3 Tage", "3 days")}</button>
              <button class="menuItem" name="action" value="snooze:168">{tx("7 Tage", "7 days")}</button>
            </div>
          </details>
          <details :if={@labels != []} class="menu rqMenu rqBulkMenu">
            <summary class="button secondary sm">Label<span aria-hidden="true" class="rqBulkCaret">▾</span></summary>
            <div class="menuPanel left" role="group" aria-label="Label">
              <span class="rqBulkMenuHeading">{tx("Hinzufügen", "Add")}</span>
              <button :for={label <- @labels} class="menuItem" name="action" value={"label_add:#{label.id}"}>+ {label.name}</button>
              <span class="rqBulkMenuHeading">{tx("Entfernen", "Remove")}</span>
              <button :for={label <- @labels} class="menuItem" name="action" value={"label_remove:#{label.id}"}>− {label.name}</button>
            </div>
          </details>
          <details class="menu rqMenu rqBulkMenu">
            <summary class="button secondary sm">
              {tx("Priorität", "Priority")}<span aria-hidden="true" class="rqBulkCaret">▾</span>
            </summary>
            <div class="menuPanel left" role="group" aria-label={tx("Priorität", "Priority")}>
              <button :for={p <- ~w(urgent high normal low)} class="menuItem" name="action" value={"priority:#{p}"}>{UILabels.priority_label(
                p,
                @locale
              )}</button>
            </div>
          </details>
        </div>
      </form>

      <nav
        :if={@result.total_pages > 1}
        class="card reviewsPagination"
        aria-label={tx("Seitennavigation der Reviews", "Review pagination")}
      >
        <span class="muted">{@result.page_start}–{@result.page_end} {tx("von", "of")} {@result.matched_count}</span>
        <div class="reviewsPaginationActions">
          <%= if @result.current_page > 1 do %>
            <.link class="button secondary" patch={page_href(@filters, @result.current_page - 1)}>← {tx(
              "Zurück",
              "Previous"
            )}</.link>
          <% else %>
            <span class="button secondary isDisabled" aria-disabled="true">← {tx("Zurück", "Previous")}</span>
          <% end %>
          <span class="reviewsPageNumber">{tx("Seite", "Page")} {@result.current_page} {tx("von", "of")} {@result.total_pages}</span>
          <%= if @result.current_page < @result.total_pages do %>
            <.link class="button secondary" patch={page_href(@filters, @result.current_page + 1)}>{tx("Weiter", "Next")} →</.link>
          <% else %>
            <span class="button secondary isDisabled" aria-disabled="true">{tx("Weiter", "Next")} →</span>
          <% end %>
        </div>
      </nav>
    </Layouts.app>
    """
  end

  defp blank_excerpt("", locale), do: ReviewRelayWeb.I18n.tr(locale, "Review ohne Text", "Review without text")
  defp blank_excerpt(text, _locale), do: text
end
