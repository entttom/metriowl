defmodule MetriOwlWeb.SupportLive.Inbox do
  @moduledoc """
  `/support` – the team inbox of in-app conversations and GitHub issues (channel `github`, change
  `add-github-issues-inbox`). Members see the conversations of the apps they can access, newest activity first,
  filterable by app, channel, status, category and platform and searchable as free text (query parameters `app`,
  `channel`, `status`, `category`, `platform`, `q`; the status tabs carry counts; the search covers subject, messages,
  internal notes, GitHub author and issue number, see `MetriOwl.Support.Inbox.list/3`). The whole row opens the
  conversation. The view (tab, filters, search) is remembered per browser tab (hook `SupportListMemory`): a bare
  `/support` – navigation, the back link of a conversation, after deleting one – reopens it. GitHub conversations carry a GitHub mark and
  `owner/repo#number`. Conversations unread for the member are highlighted, the tab
  "Unread" counts and filters them (`unread=true`; read state of `MetriOwl.Support.ConversationRead`, the same as in
  the API). New conversations and messages appear without reloading: the view subscribes to the support topics of the
  accessible apps (`MetriOwl.Support.Events`). Content of blocked installations never shows up here. Admins find the
  blocked installations behind a link.
  """
  use MetriOwlWeb, :live_view

  import MetriOwlWeb.SupportComponents

  alias MetriOwl.Actor
  alias MetriOwl.Support.{Events, Inbox}

  @page 50
  @filter_keys ~w(app channel status category platform unread q)

  @impl true
  def mount(_params, _session, socket) do
    actor = socket.assigns.current_actor
    apps = Inbox.apps(actor)

    if connected?(socket), do: Events.subscribe(actor.tenant_id, Enum.map(apps, & &1.id))

    {:ok,
     assign(socket,
       page_title: dgettext("support", "Support"),
       apps: apps,
       filters: %{},
       limit: @page,
       is_admin: Actor.admin?(actor)
     )}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    filters =
      params
      |> Map.take(@filter_keys)
      |> Map.reject(fn {k, v} -> v in [nil, ""] or (k == "unread" and v != "true") end)

    {:noreply, socket |> assign(filters: filters, limit: @page, restorable: params == %{}) |> load()}
  end

  @impl true
  def handle_event("filter", params, socket) do
    {:noreply, push_patch(socket, to: path(Map.merge(socket.assigns.filters, Map.take(params, @filter_keys))))}
  end

  # A bare /support reopens the view this browser tab used last (hook SupportListMemory).
  def handle_event("restore_view", %{"query" => query}, socket) when is_binary(query) do
    if socket.assigns.restorable and query != "" do
      filters = query |> URI.decode_query() |> Map.take(@filter_keys)
      {:noreply, push_patch(socket, to: path(filters), replace: true)}
    else
      {:noreply, socket}
    end
  end

  def handle_event("more", _params, socket),
    do: {:noreply, socket |> assign(limit: socket.assigns.limit + @page) |> load()}

  @impl true
  def handle_info({:support_event, _event}, socket), do: {:noreply, load(socket)}
  def handle_info(_other, socket), do: {:noreply, socket}

  defp load(socket) do
    actor = socket.assigns.current_actor
    filters = socket.assigns.filters
    rows = Inbox.list(actor, filters, socket.assigns.limit + 1)

    assign(socket,
      rows: Enum.take(rows, socket.assigns.limit),
      more?: length(rows) > socket.assigns.limit,
      counts: Inbox.counts(actor, filters),
      ratings: Inbox.ratings(actor)
    )
  end

  defp path(filters) do
    case query_string(filters) do
      "" -> "/support"
      query -> "/support?" <> query
    end
  end

  defp query_string(filters),
    do: filters |> Map.reject(fn {_k, v} -> v in [nil, ""] end) |> Enum.sort() |> URI.encode_query()

  defp tab_path(filters, status), do: filters |> Map.delete("unread") |> Map.put("status", status) |> path()
  defp unread_path(filters), do: filters |> Map.delete("status") |> Map.put("unread", "true") |> path()

  defp current_tab(%{"unread" => "true"}), do: "unread"
  defp current_tab(filters), do: filters["status"] || ""

  defp app_name(apps, id), do: Enum.find_value(apps, id, &(&1.id == id && &1.name))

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
      <div class="spPage">
        <.page_header
          title={dgettext("support", "Support")}
          description={
            dgettext(
              "support",
              "Messages from the users of your apps, sent from inside the app or as a GitHub issue. Answer here; the app shows the reply at its next check, GitHub at once."
            )
          }
        >
          <:actions>
            <.link navigate="/support/announcements" class="button secondary">
              {dgettext("support", "Announcements")}
            </.link>
            <.link :if={@is_admin} navigate="/support/blocked" class="button secondary">
              {dgettext("support", "Blocked installations")}
            </.link>
            <.link :if={@is_admin} navigate="/settings/in-app-support" class="button ghost">
              {dgettext("support", "Support settings")}
            </.link>
          </:actions>
        </.page_header>

        <div
          id="support-list-memory"
          phx-hook="SupportListMemory"
          data-query={query_string(@filters)}
          data-restorable={if @restorable, do: "1"}
          hidden
        >
        </div>

        <.tabs
          label={dgettext("support", "Conversation status")}
          current={current_tab(@filters)}
          items={[
            %{key: "", href: tab_path(@filters, ""), label: dgettext("support", "All")},
            %{
              key: "unread",
              href: unread_path(@filters),
              label: dgettext("support", "Unread"),
              count: @counts.unread,
              count_label: dgettext("support", "%{count} unread", count: @counts.unread)
            },
            %{
              key: "open",
              href: tab_path(@filters, "open"),
              label: dgettext("support", "Open"),
              count: @counts.open,
              count_label: dgettext("support", "%{count} open", count: @counts.open)
            },
            %{
              key: "waiting_for_user",
              href: tab_path(@filters, "waiting_for_user"),
              label: dgettext("support", "Waiting for the user"),
              count: @counts.waiting_for_user,
              count_label: dgettext("support", "%{count} waiting", count: @counts.waiting_for_user)
            },
            %{key: "resolved", href: tab_path(@filters, "resolved"), label: dgettext("support", "Resolved")}
          ]}
        />

        <form id="support-filters" phx-change="filter" phx-submit="filter" class="spFilters">
          <label class="admField spSearch">
            <span class="admLabel">{dgettext("support", "Search")}</span>
            <input
              type="search"
              name="q"
              value={@filters["q"]}
              placeholder={dgettext("support", "Subject, message, note, GitHub author or #number")}
              autocomplete="off"
              phx-debounce="300"
            />
          </label>
          <label class="admField">
            <span class="admLabel">{dgettext("support", "App")}</span>
            <select name="app">
              <option value="">{dgettext("support", "All apps")}</option>
              <option :for={app <- @apps} value={app.id} selected={@filters["app"] == app.id}>{app.name}</option>
            </select>
          </label>
          <label class="admField">
            <span class="admLabel">{dgettext("support", "Channel")}</span>
            <select name="channel">
              <option value="">{dgettext("support", "All channels")}</option>
              <option :for={c <- Inbox.channels()} value={c} selected={@filters["channel"] == c}>
                {channel_label(c)}
              </option>
            </select>
          </label>
          <label class="admField">
            <span class="admLabel">{dgettext("support", "Category")}</span>
            <select name="category">
              <option value="">{dgettext("support", "All categories")}</option>
              <option :for={c <- Inbox.categories()} value={c} selected={@filters["category"] == c}>
                {category_label(c)}
              </option>
            </select>
          </label>
          <label class="admField">
            <span class="admLabel">{dgettext("support", "Platform")}</span>
            <select name="platform">
              <option value="">{dgettext("support", "All platforms")}</option>
              <option :for={p <- Inbox.platforms()} value={p} selected={@filters["platform"] == p}>
                {platform_option(p)}
              </option>
            </select>
          </label>
        </form>

        <section :if={@ratings != %{}} class="spRatings" aria-label={dgettext("support", "Ratings after resolution")}>
          <h2 class="spSideTitle">{dgettext("support", "Ratings after resolution")}</h2>
          <ul>
            <li :for={{app_id, r} <- Enum.sort_by(@ratings, fn {id, _} -> app_name(@apps, id) end)}>
              <span>{app_name(@apps, app_id)}</span>
              <strong>
                {dgettext("support", "%{percent}% helpful (%{helpful} of %{total})",
                  percent: round(r.helpful * 100 / max(r.helpful + r.not_helpful, 1)),
                  helpful: r.helpful,
                  total: r.helpful + r.not_helpful
                )}
              </strong>
            </li>
          </ul>
        </section>

        <section class="card flush" aria-label={dgettext("support", "Conversations")}>
          <ul :if={@rows != []} class="spRows" id="support-conversations">
            <li
              :for={row <- @rows}
              class={["spRow", row.unread && "spUnread"]}
              id={"conversation-#{row.conversation.id}"}
            >
              <div class="spRowMain">
                <div class="spRowTitle">
                  <.link navigate={"/support/#{row.conversation.id}"} class="spRowLink">
                    {row.conversation.subject || row_title(row)}
                  </.link>
                  <.status_pill :if={row.unread} tone="accent" class="spUnreadPill">
                    {dgettext("support", "Unread")}
                  </.status_pill>
                  <.status_pill tone={status_tone(row.conversation.status)}>
                    {status_label(row.conversation.status)}
                  </.status_pill>
                  <.status_pill tone="neutral" dot={false}>{category_label(row.conversation.category)}</.status_pill>
                  <.github_mark :if={row.conversation.channel == "github"} />
                  <.status_pill :if={rating_label(row.conversation.rating)} tone="neutral" dot={false}>
                    {rating_label(row.conversation.rating)}
                  </.status_pill>
                </div>
                <p :if={row.preview != ""} class="spPreview">
                  <span :if={row.last_author && row.last_author != "user"} class="muted">
                    {dgettext("support", "Team:")}
                  </span>
                  {row.preview}
                </p>
                <div class="spRowMeta">
                  <span>{row.app_name}</span>
                  <span :if={row.conversation.channel == "github"} class="spIssueRef">
                    {issue_ref(row.conversation)}
                  </span>
                  <span :if={row.conversation.channel == "github" and row.conversation.github_author}>
                    @{row.conversation.github_author}
                  </span>
                  <span :if={row.installation}>{platform_option(row.installation.platform)}</span>
                  <span :if={row.installation} title={dgettext("support", "Installation")}>
                    {short_id(row.installation.installation_id)}
                  </span>
                  <time
                    datetime={DateTime.to_iso8601(row.conversation.last_message_at)}
                    title={MetriOwlWeb.Format.date_time(row.conversation.last_message_at, @locale)}
                  >
                    {MetriOwlWeb.Format.relative(row.conversation.last_message_at, @locale)}
                  </time>
                </div>
              </div>
            </li>
          </ul>
          <.empty_state
            :if={@rows == []}
            icon="mail"
            title={dgettext("support", "No conversations")}
            text={
              cond do
                @filters == %{} ->
                  dgettext(
                    "support",
                    "As soon as a user writes from inside an app or opens an issue in a connected repository, the conversation appears here."
                  )

                Inbox.search_term(@filters["q"]) ->
                  dgettext("support", "No conversation matches “%{query}”.", query: Inbox.search_term(@filters["q"]))

                @filters["unread"] == "true" ->
                  dgettext("support", "You have read every conversation.")

                true ->
                  dgettext("support", "No conversation matches these filters.")
              end
            }
          />
          <div :if={@more?} class="spMore">
            <button type="button" class="button secondary" phx-click="more">
              {dgettext("support", "Show more")}
            </button>
          </div>
        </section>
      </div>
    </Layouts.app>
    """
  end

  defp row_title(%{preview: ""}), do: dgettext("support", "Conversation without text")
  defp row_title(%{preview: preview}), do: String.slice(preview, 0, 80)
end
