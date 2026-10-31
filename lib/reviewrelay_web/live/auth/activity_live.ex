defmodule ReviewRelayWeb.ActivityLive.Index do
  @moduledoc """
  Activity log (`src/app/activity/page.tsx`): the latest 500 audit entries of the workspace, filterable by area
  (`?category=`), with readable actor and entity labels.
  """
  use ReviewRelayWeb, :live_view

  require Ash.Query
  alias ReviewRelay.Accounts.{AuditLog, User}
  alias ReviewRelay.Auth.EventLabels
  alias ReviewRelay.Tenancy

  @categories ["reviews", "intelligence", "account", "settings", "system"]

  @impl true
  def mount(_params, _session, socket) do
    actor = socket.assigns.current_actor
    opts = Tenancy.opts(actor)

    rows = AuditLog |> Ash.Query.sort(created_at: :desc) |> Ash.Query.limit(500) |> Ash.read!(opts)
    users = User |> Ash.read!(opts)
    system = Tenancy.system_opts(actor.tenant_id)
    apps = ReviewRelay.Reviews.App |> Ash.read!(system) |> Map.new(&{&1.id, &1.name})

    review_ids =
      rows |> Enum.filter(&(&1.entity_type == "review" and &1.entity_id)) |> Enum.map(& &1.entity_id) |> Enum.uniq()

    reviews =
      if review_ids == [],
        do: %{},
        else:
          ReviewRelay.Reviews.Review
          |> Ash.Query.filter(id in ^review_ids)
          |> Ash.read!(system)
          |> Map.new(&{&1.id, &1})

    {:ok,
     socket
     |> assign(:page_title, dgettext("auth", "Activity log"))
     |> assign(:rows, rows)
     |> assign(:counts, Enum.frequencies_by(rows, &EventLabels.category(&1.event)))
     |> assign(:user_names, Map.new(users, &{&1.id, &1.display_name}))
     |> assign(
       :telegram_names,
       users |> Enum.filter(& &1.telegram_user_id) |> Map.new(&{to_string(&1.telegram_user_id), &1.display_name})
     )
     |> assign(:apps, apps)
     |> assign(:reviews, reviews)
     |> assign(:category, "")}
  end

  @impl true
  def handle_params(params, _url, socket) do
    raw = params["category"]
    category = if raw in @categories, do: raw, else: ""
    {:noreply, assign(socket, :category, category)}
  end

  defp visible(rows, ""), do: rows
  defp visible(rows, category), do: Enum.filter(rows, &(EventLabels.category(&1.event) == category))

  defp category_label(category) do
    case category do
      "reviews" -> dgettext("auth", "Reviews")
      "intelligence" -> dgettext("auth", "Analysis & feedback")
      "account" -> dgettext("auth", "Accounts & sign-in")
      "settings" -> dgettext("auth", "Settings")
      _ -> dgettext("auth", "System")
    end
  end

  defp actor_name(entry, user_names, telegram_names) do
    telegram_id =
      case entry.actor do
        "telegram:" <> id -> id
        _ -> nil
      end

    cond do
      entry.user_id ->
        Map.get(user_names, entry.user_id) || entry.actor || "—"

      telegram_id && Map.has_key?(telegram_names, telegram_id) ->
        "#{telegram_names[telegram_id]} · Telegram"

      entry.actor in [nil, "", "worker", "system"] ->
        dgettext("auth", "System")

      String.starts_with?(entry.actor, "web:") ->
        String.slice(entry.actor, 4..-1//1)

      true ->
        entry.actor
    end
  end

  attr :entry, :map, required: true
  attr :reviews, :map, required: true
  attr :apps, :map, required: true
  attr :user_names, :map, required: true
  attr :locale, :string, required: true

  defp related(assigns) do
    entry = assigns.entry
    review = entry.entity_type == "review" && entry.entity_id && assigns.reviews[entry.entity_id]
    assigns = assign(assigns, review: review, label: EventLabels.entity_label(entry.entity_type, assigns.locale))

    ~H"""
    <%= cond do %>
      <% !@entry.entity_type -> %>
        <span class="ixMuted">—</span>
      <% @review -> %>
        <.link navigate={"/reviews/#{@review.id}"} style="color: var(--accent)">
          {@apps[@review.app_id] || "App"} · {if @review.title in [nil, ""], do: "#{@review.rating}★", else: @review.title}
        </.link>
      <% @entry.entity_type == "incident" && @entry.entity_id -> %>
        <.link navigate={"/intelligence/incidents/#{@entry.entity_id}"} style="color: var(--accent)">{@label}</.link>
      <% @entry.entity_type == "user" && @entry.entity_id && Map.has_key?(@user_names, @entry.entity_id) -> %>
        <span>{@label} · {@user_names[@entry.entity_id]}</span>
      <% @entry.entity_type == "app" && @entry.entity_id && Map.has_key?(@apps, @entry.entity_id) -> %>
        <span>{@label} · {@apps[@entry.entity_id]}</span>
      <% true -> %>
        <span>
          {@label}<small :if={@entry.entity_id} class="ixMuted" title={@entry.entity_id}> · {String.slice(
            @entry.entity_id,
            0,
            8
          )}</small>
        </span>
    <% end %>
    """
  end

  @impl true
  def render(assigns) do
    assigns = assign(assigns, :visible, visible(assigns.rows, assigns.category))

    ~H"""
    <Layouts.settings
      flash={@flash}
      current_actor={@current_actor}
      nav_counts={@nav_counts}
      current_path={@current_path}
      locale={@locale}
      theme={@theme}
      wide
      title={dgettext("auth", "Activity log")}
      description={dgettext("auth", "The latest 500 recorded actions in this workspace.")}
    >
      <div class="ixPage">
        <nav :if={@rows != []} class="tabs" aria-label={dgettext("auth", "Filter by area")}>
          <.link class="tab" patch="/activity" aria-current={if @category == "", do: "page"}>
            {dgettext("auth", "All")} <span class="count">{ReviewRelayWeb.Format.int(length(@rows), @locale)}</span>
          </.link>
          <%= for category <- ["reviews", "intelligence", "account", "settings", "system"], Map.get(@counts, category, 0) > 0 do %>
            <.link class="tab" patch={"/activity?category=#{category}"} aria-current={if @category == category, do: "page"}>
              {category_label(category)} <span class="count">{ReviewRelayWeb.Format.int(@counts[category], @locale)}</span>
            </.link>
          <% end %>
        </nav>
        <section class="ixCard flush">
          <div :if={@visible != []} class="ixTableWrap tableWrap admStackTable">
            <table class="ixTable wide">
              <thead>
                <tr>
                  <th scope="col">{dgettext("auth", "Time")}</th>
                  <th scope="col">{dgettext("auth", "Action")}</th>
                  <th scope="col">{dgettext("auth", "Actor")}</th>
                  <th scope="col">{dgettext("auth", "Related item")}</th>
                </tr>
              </thead>
              <tbody>
                <tr :for={entry <- @visible} id={"audit-#{entry.id}"}>
                  <td data-label={dgettext("auth", "Time")} style="white-space: nowrap">
                    <time
                      datetime={entry.created_at && DateTime.to_iso8601(entry.created_at)}
                      title={ReviewRelayWeb.Format.date_time(entry.created_at, @locale)}
                    >
                      {ReviewRelayWeb.Format.date_time(entry.created_at, @locale)}
                    </time>
                  </td>
                  <td data-label={dgettext("auth", "Action")}>
                    <span title={entry.event}>{EventLabels.event_label(entry.event, @locale)}</span>
                  </td>
                  <td data-label={dgettext("auth", "Actor")}>{actor_name(entry, @user_names, @telegram_names)}</td>
                  <td data-label={dgettext("auth", "Related item")}>
                    <.related entry={entry} reviews={@reviews} apps={@apps} user_names={@user_names} locale={@locale} />
                  </td>
                </tr>
              </tbody>
            </table>
          </div>
          <div :if={@visible == []} style="padding: 18px">
            <div class="emptyState">
              <h3>{dgettext("auth", "No activity yet")}</h3>
              <p>{dgettext("auth", "Recorded actions will appear here automatically.")}</p>
            </div>
          </div>
        </section>
      </div>
    </Layouts.settings>
    """
  end
end
