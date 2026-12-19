defmodule MetriOwlWeb.FeedbackComponents do
  @moduledoc """
  Tabs of `/feedback` (ports of `src/components/feedback/FeedbackInbox.tsx` and
  `src/components/feedback/FeatureRequests.tsx`), markup and CSS classes 1:1. Forms submit `phx-submit="intel"`
  with the former POST route as hidden `endpoint` (see `MetriOwlWeb.IntelligenceLive.Actions`).
  """
  use MetriOwlWeb, :html

  import MetriOwlWeb.IntelligenceComponents

  alias MetriOwlWeb.{Format, IntelI18n, UILabels}

  @feedback_statuses ~w(new triaged linked resolved ignored)
  @feature_states ~w(open planned shipped all)
  @feature_statuses ~w(requested planned in_progress shipped)
  @roadmap_statuses ~w(considering planned in_progress shipped wont_fix)
  @feature_page 30

  def feedback_statuses, do: @feedback_statuses
  def feature_states, do: @feature_states

  @kind_labels %{
    "github_issues" => {"GitHub Issues", "GitHub Issues"},
    "github_discussions" => {"GitHub Discussions", "GitHub Discussions"},
    "support" => {"Support", "Support"},
    "website" => {"Website", "Website"},
    "beta" => {"Beta", "Beta"},
    "testflight" => {"TestFlight", "TestFlight"},
    "in_app" => {"In-App", "In-app"},
    "support_github" => {"GitHub (Support)", "GitHub (support)"},
    "other" => {"Andere Quelle", "Other source"}
  }

  @doc "Display label of a feedback source kind."
  def feedback_kind_label(kind, locale) do
    case @kind_labels[kind] do
      {de, en} -> MetriOwlWeb.I18n.tr(locale, de, en)
      nil -> kind
    end
  end

  defp status_tone("new"), do: "warn"
  defp status_tone("resolved"), do: "good"
  defp status_tone("linked"), do: "accent"
  defp status_tone(_), do: "neutral"

  # In-app feedback (support area) points back to its conversation; only a local `/support/<id>` path is followed.
  defp support_path(%{"support_path" => "/support/" <> id = path}) when is_binary(id) do
    if Regex.match?(~r/\A[A-Za-z0-9-]{1,64}\z/, id), do: path
  end

  defp support_path(_meta), do: nil

  defp metadata(raw) do
    case parse_json(raw, %{}) do
      %{} = map -> map
      _ -> %{}
    end
  end

  defp list_of(value) when is_list(value), do: value
  defp list_of(_), do: []

  @doc "`/feedback?…` keeping the current status/source filters, patched by `patch` (blank values removed)."
  def inbox_href(status_filter, source_filter, patch) do
    base = [{"status", status_filter}, {"source", source_filter}]

    query =
      Enum.reduce(patch, base, fn {k, v}, acc ->
        if List.keymember?(acc, k, 0), do: List.keyreplace(acc, k, 0, {k, v}), else: acc ++ [{k, v}]
      end)
      |> Enum.reject(fn {_k, v} -> v in [nil, ""] end)

    if query == [], do: "/feedback", else: "/feedback?" <> URI.encode_query(query)
  end

  # ---------------------------------------------------------------------------------------------------------------
  # Inbox
  # ---------------------------------------------------------------------------------------------------------------

  attr :locale, :string, required: true
  attr :is_admin, :boolean, required: true
  attr :can_edit, :boolean, required: true
  attr :app_rows, :list, required: true
  attr :all_items, :list, required: true
  attr :items, :list, required: true, doc: "already filtered (and possibly paged) items"
  attr :sources, :list, required: true
  attr :status_filter, :string, default: ""
  attr :source_filter, :string, default: ""
  attr :show_all, :boolean, default: false
  attr :filtered_count, :integer, required: true
  attr :page_size, :integer, required: true
  attr :feature_options, :list, default: []

  def inbox(assigns) do
    counts = Map.new(@feedback_statuses, fn s -> {s, Enum.count(assigns.all_items, &(&1.status == s))} end)
    failing = Enum.filter(assigns.sources, & &1.last_error)

    active_filters =
      if(assigns.status_filter != "", do: 1, else: 0) + if(assigns.source_filter != "", do: 1, else: 0)

    source_name =
      case Enum.find(assigns.sources, &(&1.id == assigns.source_filter)) do
        nil -> assigns.source_filter
        source -> source.name
      end

    assigns =
      assign(assigns,
        counts: counts,
        failing: failing,
        active_filters: active_filters,
        source_name: source_name,
        statuses: @feedback_statuses,
        datalist_id: "feedback-feature-ids"
      )

    ~H"""
    <div :if={@failing != []} class="ixCallout" role="status">
      <.status_pill tone="warn">{dgettext("intelligence", "Sync")}</.status_pill>
      <div>
        <strong>
          {dgettext("intelligence", "%{count} source(s) failed during the last sync", count: length(@failing))}
        </strong>
        <p>
          {Enum.map_join(@failing, " · ", & &1.name)} · <a href="#sources">{dgettext("intelligence", "Check sources")}</a>
        </p>
      </div>
    </div>

    <section class="ixCard flush fbOverflow" aria-labelledby="feedback-items">
      <div class="ixSectionHead">
        <div class="ixSectionTitle">
          <h2 id="feedback-items">
            {if @status_filter != "",
              do: UILabels.feedback_status_label(@status_filter, @locale),
              else: dgettext("intelligence", "Inbox")}<span class="badge ixCount">{Format.int(@filtered_count, @locale)}</span>
          </h2>
          <p>{dgettext("intelligence", "New feedback first, then by latest activity.")}</p>
        </div>
        <div :if={@all_items != []} class="fbToolbar">
          <.link
            :if={@status_filter != ""}
            class="chip"
            patch={inbox_href(@status_filter, @source_filter, [{"status", ""}, {"all", ""}])}
            aria-label={
              dgettext("intelligence", "Remove status filter “%{label}”",
                label: UILabels.feedback_status_label(@status_filter, @locale)
              )
            }
          >
            <span>{UILabels.feedback_status_label(@status_filter, @locale)}</span><span aria-hidden="true">×</span>
          </.link>
          <.link
            :if={@source_filter != ""}
            class="chip"
            patch={inbox_href(@status_filter, @source_filter, [{"source", ""}, {"all", ""}])}
            aria-label={dgettext("intelligence", "Remove source filter “%{name}”", name: @source_name)}
          >
            <span>{@source_name}</span><span aria-hidden="true">×</span>
          </.link>
          <details class="fbFilters">
            <summary class="button secondary sm">
              {dgettext("intelligence", "Filter")}<span
                :if={@active_filters > 0}
                class="fbFilterCount"
                aria-label={dgettext("intelligence", "%{count} active", count: @active_filters)}
              >{@active_filters}</span>
            </summary>
            <form phx-submit="filter" class="fbFilterPanel">
              <label>
                {dgettext("intelligence", "Status")}
                <select name="status">
                  <option value="" selected={@status_filter == ""}>
                    {dgettext("intelligence", "All")} ({Format.int(length(@all_items), @locale)})
                  </option>
                  <option :for={s <- @statuses} value={s} selected={s == @status_filter}>
                    {UILabels.feedback_status_label(s, @locale)} ({Format.int(@counts[s], @locale)})
                  </option>
                </select>
              </label>
              <label>
                {dgettext("intelligence", "Source")}
                <select name="source">
                  <option value="" selected={@source_filter == ""}>{dgettext("intelligence", "All sources")}</option>
                  <option :for={s <- @sources} value={s.id} selected={s.id == @source_filter}>
                    {s.name} · {feedback_kind_label(s.kind, @locale)}
                  </option>
                </select>
              </label>
              <div class="fbFilterActions">
                <button class="button sm" type="submit">{dgettext("intelligence", "Apply")}</button>
                <.link :if={@active_filters > 0} class="button ghost sm" patch="/feedback">
                  {dgettext("intelligence", "Reset")}
                </.link>
              </div>
            </form>
          </details>
        </div>
      </div>

      <ul :if={@items != []} class="ixRows">
        <.inbox_row
          :for={item <- @items}
          item={item}
          locale={@locale}
          can_edit={@can_edit}
          status_filter={@status_filter}
          source_filter={@source_filter}
          feature_options={@feature_options}
          datalist_id={@datalist_id}
        />
      </ul>
      <.empty_state
        :if={@items == []}
        title={
          if @all_items != [],
            do: dgettext("intelligence", "No items match this filter"),
            else: dgettext("intelligence", "No external feedback yet")
        }
        text={empty_text(@all_items, @sources, @is_admin)}
      >
        <:action :if={@all_items != []}>
          <.link class="button secondary sm" patch="/feedback">{dgettext("intelligence", "Reset filters")}</.link>
        </:action>
        <:action :if={@all_items == [] and @sources == [] and @is_admin}>
          <a class="button sm" href="#sources">{dgettext("intelligence", "Connect a source")}</a>
        </:action>
        <:action :if={@all_items == [] and @sources != [] and @can_edit}>
          <a class="button secondary sm" href="#add-feedback">{dgettext("intelligence", "Add feedback")}</a>
        </:action>
      </.empty_state>
      <div :if={!@show_all and @filtered_count > @page_size} class="fbFoot">
        <.link class="button ghost sm" patch={inbox_href(@status_filter, @source_filter, [{"all", "1"}])}>
          {dgettext("intelligence", "Show all %{count}", count: @filtered_count)}
        </.link>
      </div>
      <datalist :if={@can_edit and @feature_options != []} id={@datalist_id}>
        <option :for={x <- @feature_options} value={x.id}>{x.app_name} · {x.title}</option>
      </datalist>
    </section>

    <div :if={(@can_edit and @sources != []) or @is_admin} class="fbSections">
      <.section
        :if={@can_edit and @sources != []}
        id="add-feedback"
        title={dgettext("intelligence", "Add feedback manually")}
        description={
          dgettext("intelligence", "For feedback from emails, calls or tests that no source delivers automatically.")
        }
      >
        <form id="add-feedback-form" phx-submit="intel" class="ixFormGrid">
          <input type="hidden" name="endpoint" value="feedback" />
          <label>
            {dgettext("intelligence", "Source")}
            <select name="sourceId" required>
              <option :for={s <- @sources} value={s.id}>{s.name} · {feedback_kind_label(s.kind, @locale)}</option>
            </select>
          </label>
          <label>
            App<select name="appId">
              <option value="">—</option>
              <option :for={a <- @app_rows} value={a.id}>{a.name}</option>
            </select>
          </label>
          <label>
            {dgettext("intelligence", "Rating")}
            <span class="fieldOptional">(1–5)</span><input
              name="rating"
              type="number"
              min="1"
              max="5"
            />
          </label>
          <label>{dgettext("intelligence", "Title")}<input name="title" /></label>
          <label>{dgettext("intelligence", "Author")}<input name="author" /></label>
          <label>{dgettext("intelligence", "Version")}<input name="version" /></label>
          <label class="spanAll">{dgettext("intelligence", "Text")}<textarea name="body" required rows="4"></textarea></label>
          <div class="spanAll">
            <button class="button" name="action" value="add">{dgettext("intelligence", "Add")}</button>
          </div>
        </form>
      </.section>

      <.section
        :if={@is_admin}
        id="sources"
        open={@sources == []}
        title={dgettext("intelligence", "Feedback sources")}
        description={
          dgettext("intelligence", "GitHub Issues or JSON endpoints MetriOwl fetches feedback from on a schedule.")
        }
      >
        <:status>
          <.status_pill :if={@failing != []} tone="bad">
            {dgettext("intelligence", "%{count} failing", count: length(@failing))}
          </.status_pill>
          <.status_pill :if={@failing == [] and @sources != []} tone="good">
            {dgettext("intelligence", "Active · %{count} connected", count: length(@sources))}
          </.status_pill>
          <.status_pill :if={@sources == []}>{dgettext("intelligence", "Not set up")}</.status_pill>
        </:status>
        <ul :if={@sources != []} class="ixRows">
          <li :for={s <- @sources} class="ixRow">
            <div class="ixRowMain">
              <div class="ixRowTitle">
                {s.name}
                <.status_pill tone={if s.last_error, do: "bad", else: if(s.enabled, do: "good", else: "neutral")}>
                  {cond do
                    s.last_error -> dgettext("intelligence", "Error")
                    s.enabled -> dgettext("intelligence", "Active")
                    true -> dgettext("intelligence", "Disabled")
                  end}
                </.status_pill>
              </div>
              <div class="ixRowMeta">
                <span>{feedback_kind_label(s.kind, @locale)}</span>
                <span>{s.app_name || dgettext("intelligence", "All apps")}</span>
                <span :if={s.repository}>{s.repository}</span>
                <span>
                  {if s.last_polled_at,
                    do: dgettext("intelligence", "synced %{when}", when: Format.relative(s.last_polled_at, @locale)),
                    else: dgettext("intelligence", "never synced")}
                </span>
              </div>
            </div>
            <div class="ixRowSide">
              <form phx-submit="intel">
                <input type="hidden" name="endpoint" value="feedback" />
                <input type="hidden" name="sourceId" value={s.id} />
                <button class="button secondary sm" name="action" value="source_sync">
                  {dgettext("intelligence", "Sync")}
                </button>
              </form>
              <form phx-submit="intel">
                <input type="hidden" name="endpoint" value="feedback" />
                <input type="hidden" name="sourceId" value={s.id} />
                <button
                  class="button danger sm"
                  name="action"
                  value="source_delete"
                  data-confirm={dgettext("intelligence", "Delete feedback source “%{name}”?", name: s.name)}
                >
                  {dgettext("intelligence", "Delete")}
                </button>
              </form>
            </div>
            <.disclosure :if={s.last_error} class="plain" summary={dgettext("intelligence", "Show last error")}>
              <pre class="error">{s.last_error}</pre>
            </.disclosure>
          </li>
        </ul>
        <.disclosure open={@sources == []}>
          <:summary_slot><span aria-hidden="true">＋</span> {dgettext("intelligence", "Connect a source")}</:summary_slot>
          <p class="ixMuted" style="margin: 0; font-size: 13px">
            {dgettext(
              "intelligence",
              "Connect GitHub Issues or a JSON source. Private GitHub repositories require a token with read access."
            )}
          </p>
          <form id="add-source-form" phx-submit="intel" class="ixFormGrid">
            <input type="hidden" name="endpoint" value="feedback" />
            <label>{dgettext("intelligence", "Name")}<input name="name" required placeholder="GitHub Issues" /></label>
            <label>
              App<select name="appId">
                <option value="">{dgettext("intelligence", "All apps")}</option>
                <option :for={a <- @app_rows} value={a.id}>{a.name}</option>
              </select>
            </label>
            <label>
              {dgettext("intelligence", "Type")}
              <select name="kind">
                <option value="github_issues" selected>GitHub Issues</option>
                <option value="support">Support</option>
                <option value="website">Website</option>
                <option value="beta">Beta</option>
                <option value="testflight">TestFlight</option>
                <option value="other">{dgettext("intelligence", "Other JSON source")}</option>
              </select>
            </label>
            <label class="span2">
              {dgettext("intelligence", "Repository or endpoint")}<input
                name="endpoint_url"
                required
                placeholder={dgettext("intelligence", "owner/repo or https://…")}
              />
            </label>
            <label>
              Token
              <span class="fieldOptional">({dgettext("intelligence", "if required")})</span><input
                name="token"
                type="password"
                autocomplete="off"
              />
            </label>
            <label class="checkRow">
              <input type="checkbox" name="enabled" value="1" checked /> {dgettext("intelligence", "Active")}
            </label>
            <div class="spanAll">
              <button class="button" name="action" value="source_save">{dgettext("intelligence", "Add source")}</button>
            </div>
          </form>
        </.disclosure>
      </.section>
    </div>
    """
  end

  defp empty_text(all_items, sources, is_admin) do
    cond do
      all_items != [] ->
        dgettext("intelligence", "Change or clear the filters to see all items again.")

      sources != [] ->
        dgettext("intelligence", "Sync your sources or add feedback manually.")

      is_admin ->
        dgettext(
          "intelligence",
          "Connect a feedback source, e.g. a GitHub repository – new feedback then appears here."
        )

      true ->
        dgettext("intelligence", "An administrator can connect feedback sources.")
    end
  end

  attr :item, :map, required: true
  attr :locale, :string, required: true
  attr :can_edit, :boolean, required: true
  attr :status_filter, :string, required: true
  attr :source_filter, :string, required: true
  attr :feature_options, :list, required: true
  attr :datalist_id, :string, required: true

  defp inbox_row(assigns) do
    item = assigns.item
    meta = metadata(item.metadata_json)
    github? = item.source_kind == "github_issues"
    comments = list_of(meta["comments"])
    labels = list_of(meta["labels"])
    assignees = list_of(meta["assignees"])
    body = to_string(item.body || "")

    title =
      cond do
        item.title not in [nil, ""] -> item.title
        String.slice(body, 0, 120) != "" -> String.slice(body, 0, 120)
        true -> dgettext("intelligence", "Untitled")
      end

    milestone_title = if is_map(meta["milestone"]), do: meta["milestone"]["title"]
    has_github_meta = github? and (labels != [] or assignees != [] or milestone_title not in [nil, ""])
    has_comments = comments != [] or meta["comments_error"] not in [nil, "", false] or meta["comments_omitted"] == true
    long_body = item.title not in [nil, ""] and String.length(body) > 160

    assigns =
      assign(assigns,
        meta: meta,
        github?: github?,
        comments: comments,
        labels: Enum.take(labels, 8),
        assignee_logins: assignees |> Enum.map(&(is_map(&1) && &1["login"])) |> Enum.filter(&is_binary/1),
        milestone_title: milestone_title,
        at: item.source_created_at || item.created_at,
        title: title,
        body: body,
        has_github_meta: has_github_meta,
        has_comments: has_comments,
        long_body: long_body,
        show_details: assigns.can_edit or has_comments or has_github_meta or long_body,
        other_statuses: Enum.reject(@feedback_statuses, &(&1 == item.status)),
        decisions: decisions()
      )

    ~H"""
    <li class="ixRow fbRow" id={"feedback-#{@item.id}"}>
      <div class="ixRowMain">
        <div class="ixRowTitle">
          <span
            :if={@item.rating}
            class="ixScore"
            aria-label={dgettext("intelligence", "%{rating} of 5 stars", rating: @item.rating)}
          >{@item.rating}★</span><span class="ixClamp2">{@title}</span>
        </div>
        <div class="ixRowMeta">
          <span>{@item.app_name || dgettext("intelligence", "All apps")}</span>
          <.link
            patch={inbox_href(@status_filter, @source_filter, [{"source", @item.source_id}, {"all", ""}])}
            title={dgettext("intelligence", "Filter by this source")}
          >
            {@item.source_name} · {feedback_kind_label(@item.source_kind, @locale)}{if @github? and @meta["issue_number"],
              do: " ##{@meta["issue_number"]}"}
          </.link>
          <span :if={@item.version}>{dgettext("intelligence", "Version")} {@item.version}</span>
          <span :if={@item.author}>{@item.author}</span>
          <time datetime={iso(@at)} title={Format.date_time(@at, @locale)}>{Format.relative(@at, @locale)}</time>
        </div>
        <p :if={@item.title not in [nil, ""] and @body != ""} class="ixRowText ixClamp2">{@body}</p>
      </div>
      <div class="ixRowSide">
        <.status_pill :if={@github? and @meta["state"]} tone={if @meta["state"] == "open", do: "good", else: "neutral"}>
          {if @meta["state"] == "open",
            do: dgettext("intelligence", "GitHub: open"),
            else: dgettext("intelligence", "GitHub: closed")}
        </.status_pill>
        <.status_pill tone={status_tone(@item.status)}>
          {UILabels.feedback_status_label(@item.status, @locale)}
        </.status_pill>
        <details :if={@can_edit || @meta["html_url"] || support_path(@meta)} class="menu fbMenu">
          <summary
            class="button secondary sm icon fbMenuSummary"
            aria-label={dgettext("intelligence", "Actions for “%{title}”", title: String.slice(@title, 0, 60))}
          >
            <span aria-hidden="true">⋯</span>
          </summary>
          <div class="menuPanel">
            <%= if @can_edit do %>
              <div class="fbMenuLabel" aria-hidden="true">{dgettext("intelligence", "Set status")}</div>
              <form :for={s <- @other_statuses} phx-submit="intel">
                <input type="hidden" name="endpoint" value="feedback" />
                <input type="hidden" name="_id" value={@item.id} />
                <input type="hidden" name="status" value={s} />
                <button class="menuItem" name="action" value="status">{UILabels.feedback_status_label(s, @locale)}</button>
              </form>
            <% end %>
            <div :if={@can_edit and (@meta["html_url"] || support_path(@meta))} class="menuDivider"></div>
            <.link :if={support_path(@meta)} class="menuItem" navigate={support_path(@meta)}>
              {dgettext("intelligence", "Open conversation")}
            </.link>
            <a
              :if={MetriOwlWeb.Format.external_href(@meta["html_url"])}
              class="menuItem"
              href={MetriOwlWeb.Format.external_href(@meta["html_url"])}
              target="_blank"
              rel="noreferrer"
            >
              {dgettext("intelligence", "Open on GitHub")}
            </a>
          </div>
        </details>
      </div>
      <.disclosure
        :if={@show_details}
        class="plain fbDetails"
        summary={
          if @can_edit,
            do: dgettext("intelligence", "Details & triage"),
            else: dgettext("intelligence", "Details")
        }
        meta={if @comments != [], do: dgettext("intelligence", "%{count} comments", count: length(@comments))}
      >
        <p :if={@long_body} class="ixQuote">{@body}</p>
        <div :if={@has_github_meta} class="ixChips">
          <span :for={label <- @labels} class="badge">{(is_map(label) && label["name"]) || "label"}</span>
          <small :if={@assignee_logins != []} class="ixMuted">
            {dgettext("intelligence", "Assignees")}: {Enum.join(@assignee_logins, ", ")}
          </small>
          <small :if={@milestone_title not in [nil, ""]} class="ixMuted">
            {dgettext("intelligence", "Milestone")}: {@milestone_title}
          </small>
        </div>
        <div :if={@has_comments} class="fbFormBlock">
          <h3>
            {dgettext("intelligence", "Comments")}<small :if={@meta["github_updated_at"]} class="ixMuted"> · {dgettext(
              "intelligence",
              "updated %{when}",
              when: Format.relative(@meta["github_updated_at"], @locale)
            )}</small>
          </h3>
          <div :if={@comments != []}>
            <div :for={c <- @comments} class="fbComment">
              <div class="ixRowMeta">
                <strong style="color: var(--text)">{c["author"] || dgettext("intelligence", "GitHub user")}</strong>
                <span :if={c["created_at"]}>{Format.date_time(c["created_at"], @locale)}</span>
                <a
                  :if={MetriOwlWeb.Format.external_href(c["html_url"])}
                  href={MetriOwlWeb.Format.external_href(c["html_url"])}
                  target="_blank"
                  rel="noreferrer"
                >
                  {dgettext("intelligence", "Open on GitHub")}
                </a>
              </div>
              <p>{if c["body"] in [nil, ""], do: "—", else: c["body"]}</p>
            </div>
          </div>
          <small :if={@meta["comments_omitted"] == true} class="ixMuted">
            {dgettext("intelligence", "Additional comments will be added during a future sync.")}
          </small>
          <small :if={@meta["comments_error"] not in [nil, "", false]} class="error">
            {dgettext("intelligence", "Comments could not be loaded during the last sync.")}
          </small>
        </div>
        <%= if @can_edit do %>
          <form phx-submit="intel" class="fbFormBlock">
            <input type="hidden" name="endpoint" value="feedback" />
            <h3>{dgettext("intelligence", "Link")}</h3>
            <p>
              {dgettext("intelligence", "Attaches this feedback to a feature request, incident, known issue or review.")}
            </p>
            <div class="ixInlineForm">
              <input type="hidden" name="_id" value={@item.id} />
              <select name="entityType" aria-label={dgettext("intelligence", "Target type")}>
                <option value="feature_request" selected>{dgettext("intelligence", "Feature request")}</option>
                <option value="incident">Incident</option>
                <option value="known_issue">{dgettext("intelligence", "Known issue")}</option>
                <option value="review">Review</option>
              </select>
              <input
                name="entityId"
                list={if @feature_options != [], do: @datalist_id}
                placeholder={dgettext("intelligence", "Target record ID")}
                aria-label={dgettext("intelligence", "Target record ID")}
                required
                autocomplete="off"
                spellcheck="false"
              />
              <button class="button secondary sm" name="action" value="link">{dgettext("intelligence", "Link")}</button>
            </div>
          </form>
          <form phx-submit="intel" class="fbFormBlock">
            <input type="hidden" name="endpoint" value="feedback" />
            <h3>{dgettext("intelligence", "Product decision")}</h3>
            <div class="ixInlineForm">
              <input type="hidden" name="_id" value={@item.id} />
              <select name="decision" aria-label={dgettext("intelligence", "Decision")}>
                <option :for={d <- @decisions} value={d} selected={d == "needs_investigation"}>
                  {UILabels.decision_label(d, @locale)}
                </option>
              </select>
              <input
                name="rationale"
                aria-label={dgettext("intelligence", "Rationale")}
                placeholder={dgettext("intelligence", "Rationale")}
              />
              <button class="button secondary sm" name="action" value="decision">
                {dgettext("intelligence", "Save decision")}
              </button>
            </div>
          </form>
        <% end %>
      </.disclosure>
    </li>
    """
  end

  # ---------------------------------------------------------------------------------------------------------------
  # Feature requests
  # ---------------------------------------------------------------------------------------------------------------

  defp feature_status_tone("shipped"), do: "good"
  defp feature_status_tone(s) when s in ["in_progress", "planned"], do: "warn"
  defp feature_status_tone(_), do: "neutral"

  defp demand_tone(score) when score >= 80, do: "bad"
  defp demand_tone(score) when score >= 60, do: "warn"
  defp demand_tone(_), do: "accent"

  defp planned?(x),
    do: x.status in ["planned", "in_progress"] or x.roadmap_status in ["planned", "in_progress"]

  @doc "Number of open (not shipped) feature requests."
  def open_feature_count(rows), do: Enum.count(rows, &(&1.status != "shipped"))

  defp roadmap_label(value, locale) do
    case value do
      v when v in [nil, "", "unlinked"] -> dgettext("intelligence", "Not planned")
      "considering" -> dgettext("intelligence", "Considering")
      "wont_fix" -> UILabels.decision_label("wont_fix", locale)
      other -> UILabels.workflow_state_label(other, locale)
    end
  end

  defp state_href(state, extra \\ %{}) do
    tab_href("/feedback", "features", Map.merge(%{state: if(state == "open", do: nil, else: state)}, extra))
  end

  attr :locale, :string, required: true
  attr :is_admin, :boolean, required: true
  attr :rows, :list, required: true
  attr :app_names, :map, required: true
  attr :github_repos, :map, default: %{}
  attr :state, :string, default: "open"
  attr :show_all, :boolean, default: false

  def feature_requests(assigns) do
    rows = assigns.rows
    open = Enum.reject(rows, &(&1.status == "shipped"))
    planned = Enum.filter(open, &planned?/1)
    shipped = Enum.filter(rows, &(&1.status == "shipped"))
    growing = Enum.count(open, &(num(&1.growth_score) > 0))

    visible =
      case assigns.state do
        "open" -> open
        "planned" -> planned
        "shipped" -> shipped
        _ -> rows
      end

    shown = if assigns.show_all, do: visible, else: Enum.take(visible, @feature_page)

    states = [
      {"open", dgettext("intelligence", "Open"), length(open)},
      {"planned", dgettext("intelligence", "Planned"), length(planned)},
      {"shipped", UILabels.workflow_state_label("shipped", assigns.locale), length(shipped)},
      {"all", dgettext("intelligence", "All"), length(rows)}
    ]

    assigns =
      assign(assigns,
        open: open,
        planned: planned,
        shipped: shipped,
        growing: growing,
        visible: visible,
        shown: shown,
        states: states,
        page: @feature_page,
        open_reviews: open |> Enum.map(&(&1.review_count || 0)) |> Enum.sum()
      )

    ~H"""
    <section :if={@rows == []} class="ixCard">
      <.empty_state
        icon="feedback"
        title={dgettext("intelligence", "No feature requests detected yet")}
        text={
          dgettext(
            "intelligence",
            "Reviews labelled “feature request” are grouped into shared topics automatically and ranked by demand. They appear here as soon as such reviews come in."
          )
        }
      >
        <:action>
          <.link class="button secondary sm" navigate="/reviews">{dgettext("intelligence", "Open reviews")}</.link>
        </:action>
      </.empty_state>
    </section>

    <%= if @rows != [] do %>
      <.stat_grid label={dgettext("intelligence", "Feature request metrics")}>
        <.stat_tile
          label={dgettext("intelligence", "Open requests")}
          value={Format.int(length(@open), @locale)}
          href={state_href("open")}
          hint={dgettext("intelligence", "%{count} currently growing", count: @growing)}
          tone={if @growing > 0, do: "accent", else: "default"}
        />
        <.stat_tile
          label={dgettext("intelligence", "Planned")}
          value={Format.int(length(@planned), @locale)}
          href={state_href("planned")}
          hint={dgettext("intelligence", "planned or in progress")}
        />
        <.stat_tile
          label={UILabels.workflow_state_label("shipped", @locale)}
          value={Format.int(length(@shipped), @locale)}
          href={state_href("shipped")}
          tone={if @shipped != [], do: "good", else: "default"}
          hint={dgettext("intelligence", "delivered requests")}
        />
        <.stat_tile
          label={dgettext("intelligence", "Reviews with requests")}
          value={Format.int(@open_reviews, @locale)}
          hint={dgettext("intelligence", "grouped into open requests")}
        />
      </.stat_grid>

      <section class="ixCard flush fbOverflow" aria-labelledby="feature-requests">
        <div class="ixSectionHead">
          <div class="ixSectionTitle">
            <h2 id="feature-requests">
              {dgettext("intelligence", "Feature requests by demand")}<span class="badge ixCount">{Format.int(
                length(@visible),
                @locale
              )}</span>
            </h2>
            <p>
              {dgettext(
                "intelligence",
                "Score combines volume, recency, growth, version and territory breadth – it supports prioritization but does not make product decisions."
              )}
            </p>
          </div>
          <nav class="fbSegmented" aria-label={dgettext("intelligence", "Filter feature requests")}>
            <.link
              :for={{key, label, count} <- @states}
              patch={state_href(key)}
              aria-current={if @state == key, do: "page"}
            >
              {label}<span class="count">{Format.int(count, @locale)}</span>
            </.link>
          </nav>
        </div>

        <ul :if={@shown != []} class="ixRows">
          <.feature_row
            :for={x <- @shown}
            x={x}
            locale={@locale}
            is_admin={@is_admin}
            app_names={@app_names}
            github_repos={@github_repos}
          />
        </ul>
        <.empty_state
          :if={@shown == []}
          compact
          title={dgettext("intelligence", "No feature requests in this view")}
          text={dgettext("intelligence", "Switch the view to see all requests.")}
        >
          <:action>
            <.link class="button secondary sm" patch={state_href("all")}>{dgettext("intelligence", "Show all")}</.link>
          </:action>
        </.empty_state>
        <div :if={!@show_all and length(@visible) > @page} class="fbFoot">
          <.link class="button ghost sm" patch={state_href(@state, %{all: "1"})}>
            {dgettext("intelligence", "Show all %{count}", count: length(@visible))}
          </.link>
        </div>
      </section>
    <% end %>
    """
  end

  defp num(nil), do: 0
  defp num(n) when is_number(n), do: n
  defp num(_), do: 0

  attr :x, :map, required: true
  attr :locale, :string, required: true
  attr :is_admin, :boolean, required: true
  attr :app_names, :map, required: true
  attr :github_repos, :map, default: %{}

  defp feature_row(assigns) do
    x = assigns.x
    demand = num(x.demand_score)
    roadmap_set = x.roadmap_status not in [nil, "", "unlinked"]

    roadmap_tone =
      cond do
        x.roadmap_status == "shipped" -> "good"
        x.roadmap_status in ["planned", "in_progress"] -> "warn"
        true -> "neutral"
      end

    assigns =
      assign(assigns,
        demand: demand,
        roadmap_set: roadmap_set,
        roadmap_tone: roadmap_tone,
        other_statuses: Enum.reject(@feature_statuses, &(&1 == x.status)),
        statuses: @feature_statuses,
        roadmap_statuses: @roadmap_statuses,
        roadmap_current: if(roadmap_set, do: x.roadmap_status, else: "considering"),
        return_to: "/feedback?tab=features"
      )

    ~H"""
    <li class="ixRow fbRow" id={"feature-#{@x.id}"} style="scroll-margin-top: 80px">
      <div class="ixRowMain">
        <div class="ixRowTitle"><span class="ixClamp2">{@x.title}</span></div>
        <div class="ixRowMeta">
          <span>{@app_names[@x.app_id] || @x.app_id}</span>
          <span>{dgettext("intelligence", "updated")} {Format.relative(@x.updated_at, @locale)}</span>
          <span :if={@x.milestone}>{dgettext("intelligence", "Milestone")} {@x.milestone}</span>
          <span :if={@x.target_version}>{dgettext("intelligence", "Target")} {@x.target_version}</span>
          <a
            :if={MetriOwlWeb.Format.external_href(@x.project_url)}
            href={MetriOwlWeb.Format.external_href(@x.project_url)}
            target="_blank"
            rel="noreferrer"
          >
            {dgettext("intelligence", "Project")}
          </a>
        </div>
        <p :if={@x.summary not in [nil, ""]} class="ixRowText ixClamp2">{IntelI18n.text(@x.summary, @locale)}</p>
        <div class="fbRowStats">
          <span class="fbDemand">
            <.meter
              value={@demand}
              max={100}
              tone={demand_tone(@demand)}
              label={dgettext("intelligence", "Demand %{value} of 100", value: round(@demand))}
            /><span>{dgettext("intelligence", "Demand")} <strong>{Format.int(@demand, @locale)}</strong></span>
          </span>
          <span><strong>{Format.int(@x.review_count, @locale)}</strong> Reviews</span>
          <span>
            {dgettext("intelligence", "Growth")}
            <.delta
              value={num(@x.growth_score)}
              text={Format.signed_pct(@x.growth_score, @locale)}
            />
          </span>
          <span><strong>{Format.int(@x.unique_territories, @locale)}</strong> {dgettext("intelligence", "territories")}</span>
          <span><strong>{Format.int(@x.unique_versions, @locale)}</strong> {dgettext("intelligence", "versions")}</span>
        </div>
        <p :for={u <- Map.get(@x, :usage, [])} class="ixRowText fbUsage">
          <.link navigate={"/usage?tab=features&app=#{u.app_id}"}>{dgettext("intelligence", "Observed usage")}</.link>
          · {u.label}: {dgettext("intelligence", "enabled on %{enabled} of %{reporting} installations with a current state",
            enabled: Format.int(u.enabled, @locale),
            reporting: Format.int(u.reporting, @locale)
          )}, {dgettext("intelligence", "%{count} uses in 30 days", count: Format.int(u.usage_count, @locale))}
          <span class="muted">({dgettext("intelligence", "shows what happened, not why")})</span>
        </p>
      </div>
      <div class="ixRowSide">
        <.status_pill tone={feature_status_tone(@x.status)}>
          {UILabels.workflow_state_label(@x.status, @locale)}
        </.status_pill>
        <.status_pill :if={@roadmap_set} tone={@roadmap_tone} dot={false}>
          {dgettext("intelligence", "Roadmap")}: {roadmap_label(@x.roadmap_status, @locale)}
        </.status_pill>
        <a
          :if={MetriOwlWeb.Format.external_href(@x.github_issue_url)}
          class="button ghost sm"
          href={MetriOwlWeb.Format.external_href(@x.github_issue_url)}
          target="_blank"
          rel="noreferrer"
        >
          {github_issue_label(@x, Map.get(@github_repos, @x.app_id))}
        </a>
        <details :if={@is_admin} class="menu fbMenu">
          <summary
            class="button secondary sm icon fbMenuSummary"
            aria-label={dgettext("intelligence", "Actions for “%{title}”", title: String.slice(@x.title, 0, 60))}
          >
            <span aria-hidden="true">⋯</span>
          </summary>
          <div class="menuPanel">
            <div class="fbMenuLabel" aria-hidden="true">{dgettext("intelligence", "Set status")}</div>
            <form :for={s <- @other_statuses} phx-submit="intel">
              <input type="hidden" name="endpoint" value="automation" />
              <input type="hidden" name="featureRequestId" value={@x.id} />
              <input type="hidden" name="title" value={@x.title} />
              <input type="hidden" name="summary" value={@x.summary || ""} />
              <input type="hidden" name="status" value={s} />
              <input type="hidden" name="returnTo" value={@return_to} />
              <button class="menuItem" name="action" value="feature_update">
                {UILabels.workflow_state_label(s, @locale)}
              </button>
            </form>
            <div class="menuDivider"></div>
            <.github_issue_actions
              :if={!@x.github_issue_url}
              endpoint="automation"
              action="feature_github"
              id_name="featureRequestId"
              id={@x.id}
              class="menuItem"
              repos={Map.get(@github_repos, @x.app_id, [])}
              hidden={%{"returnTo" => @return_to}}
            />
            <form phx-submit="intel">
              <input type="hidden" name="endpoint" value="advanced" />
              <input type="hidden" name="entityType" value="feature_request" />
              <input type="hidden" name="entityId" value={@x.id} />
              <input type="hidden" name="returnTo" value={@return_to} />
              <button class="menuItem" name="action" value="evidence_pack">
                {dgettext("intelligence", "Create evidence pack")}
              </button>
            </form>
          </div>
        </details>
      </div>
      <.disclosure :if={@is_admin} class="plain fbDetails" summary={dgettext("intelligence", "Edit & roadmap")}>
        <form class="fbFormBlock" phx-submit="intel">
          <h3>{dgettext("intelligence", "Request")}</h3>
          <input type="hidden" name="endpoint" value="automation" />
          <input type="hidden" name="featureRequestId" value={@x.id} />
          <input type="hidden" name="action" value="feature_update" />
          <input type="hidden" name="returnTo" value={@return_to} />
          <div class="ixFormGrid">
            <label class="span2">{dgettext("intelligence", "Title")}<input name="title" value={@x.title} /></label>
            <label>
              {dgettext("intelligence", "Status")}
              <select name="status">
                <option :for={s <- @statuses} value={s} selected={s == @x.status}>
                  {UILabels.workflow_state_label(s, @locale)}
                </option>
              </select>
            </label>
            <label class="spanAll">
              {dgettext("intelligence", "Summary")}<textarea name="summary" rows="3">{@x.summary || ""}</textarea>
            </label>
            <div class="spanAll ixActions"><button class="button sm">{dgettext("intelligence", "Save")}</button></div>
          </div>
        </form>
        <form class="fbFormBlock" phx-submit="intel">
          <h3>{dgettext("intelligence", "Roadmap")}</h3>
          <p>{dgettext("intelligence", "Link the request to a milestone, target version and project.")}</p>
          <input type="hidden" name="endpoint" value="advanced" />
          <input type="hidden" name="featureRequestId" value={@x.id} />
          <input type="hidden" name="entityType" value="feature_request" />
          <input type="hidden" name="entityId" value={@x.id} />
          <input type="hidden" name="returnTo" value={@return_to} />
          <div class="ixFormGrid">
            <label>
              {dgettext("intelligence", "Roadmap status")}
              <select name="roadmapStatus">
                <option :for={s <- @roadmap_statuses} value={s} selected={s == @roadmap_current}>
                  {roadmap_label(s, @locale)}
                </option>
              </select>
            </label>
            <label>{dgettext("intelligence", "Milestone")}<input name="milestone" value={@x.milestone || ""} /></label>
            <label>
              {dgettext("intelligence", "Target version")}<input name="targetVersion" value={@x.target_version || ""} />
            </label>
            <label>
              {dgettext("intelligence", "Project URL")}<input name="projectUrl" type="url" value={@x.project_url || ""} />
            </label>
            <div class="spanAll ixActions">
              <button class="button secondary sm" name="action" value="roadmap_save">
                {dgettext("intelligence", "Save roadmap")}
              </button>
            </div>
          </div>
        </form>
      </.disclosure>
    </li>
    """
  end
end
