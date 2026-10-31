defmodule ReviewRelayWeb.AutomationComponents do
  @moduledoc """
  Sections of `/intelligence/automation` (ports of `src/components/automation/DetectionSections.tsx` and
  `src/components/automation/ApprovalRules.tsx`) plus the triage-rule form fields of the automation page. Markup and
  CSS classes 1:1; forms submit `phx-submit="intel"` with the former POST route as hidden `endpoint`.
  """
  use ReviewRelayWeb, :html

  import ReviewRelayWeb.IntelligenceComponents, only: [disclosure: 1]

  alias ReviewRelayWeb.{Format, UILabels}

  @ratings [1, 2, 3, 4, 5]

  # ---------------------------------------------------------------------------------------------------------------
  # Triage rule fields (ruleFields of the automation page)
  # ---------------------------------------------------------------------------------------------------------------

  attr :rule, :any, default: nil
  attr :apps, :list, required: true
  attr :labels, :list, required: true
  attr :users, :list, required: true
  attr :locale, :string, required: true

  def triage_fields(assigns) do
    rule = assigns.rule
    label_slugs = MapSet.new(assigns.labels, & &1.slug)

    assigns =
      assign(assigns,
        ratings: @ratings,
        statuses: ~w(new notified draft_ready error),
        priorities: ~w(low normal high urgent),
        routes: ~w(general support development),
        app_id: (rule && rule.app_id) || "",
        min_rating: if(rule && rule.min_rating, do: to_string(rule.min_rating), else: ""),
        max_rating: if(rule && rule.max_rating, do: to_string(rule.max_rating), else: ""),
        label_slug: (rule && rule.label_slug) || "",
        unknown_label: rule && rule.label_slug && not MapSet.member?(label_slugs, rule.label_slug),
        review_status: (rule && rule.review_status) || "",
        assign_user_id: (rule && rule.assign_user_id) || "",
        priority: (rule && rule.priority) || "normal",
        route: (rule && rule.route) || "general",
        enabled: if(rule, do: rule.enabled == true, else: true)
      )

    ~H"""
    <label class="span2">
      {dgettext("intelligence", "Name")}<input
        name="name"
        required
        value={@rule && @rule.name}
        placeholder={dgettext("intelligence", "e.g. Critical crash reviews")}
      />
    </label>
    <label>
      App<select name="appId">
        <option value="">{dgettext("intelligence", "All apps")}</option>
        <option :for={app <- @apps} value={app.id} selected={app.id == @app_id}>{app.name}</option>
      </select>
    </label>
    <label>
      {dgettext("intelligence", "Order")}<input
        name="priorityOrder"
        type="number"
        min="1"
        max="10000"
        value={if @rule, do: @rule.priority_order, else: 100}
      />
    </label>
    <label>
      {dgettext("intelligence", "Min rating")}
      <select name="minRating">
        <option value="">—</option>
        <option :for={v <- @ratings} value={v} selected={to_string(v) == @min_rating}>{v}</option>
      </select>
    </label>
    <label>
      {dgettext("intelligence", "Max rating")}
      <select name="maxRating">
        <option value="">—</option>
        <option :for={v <- @ratings} value={v} selected={to_string(v) == @max_rating}>{v}</option>
      </select>
    </label>
    <label>
      Label<select name="labelSlug">
        <option value="">{dgettext("intelligence", "Any label")}</option>
        <option :for={label <- @labels} value={label.slug} selected={label.slug == @label_slug}>{label.name}</option>
        <option :if={@unknown_label} value={@label_slug} selected>{@label_slug}</option>
      </select>
    </label>
    <label>
      {dgettext("intelligence", "Territory")}<input
        name="territory"
        placeholder="AT"
        maxlength="3"
        value={(@rule && @rule.territory) || ""}
      />
    </label>
    <label>
      {dgettext("intelligence", "Only review status")}
      <select name="reviewStatus">
        <option value="">{dgettext("intelligence", "Any open status")}</option>
        <option :for={status <- @statuses} value={status} selected={status == @review_status}>
          {UILabels.review_status_label(status, @locale)}
        </option>
      </select>
    </label>
    <label>
      {dgettext("intelligence", "Assign to")}
      <select name="assignUserId">
        <option value="">{dgettext("intelligence", "Do not change")}</option>
        <option :for={user <- @users} value={user.id} selected={user.id == @assign_user_id}>{user.display_name}</option>
      </select>
    </label>
    <label>
      {dgettext("intelligence", "Priority")}
      <select name="priority">
        <option :for={priority <- @priorities} value={priority} selected={priority == @priority}>
          {UILabels.priority_label(priority, @locale)}
        </option>
      </select>
    </label>
    <label>
      {dgettext("intelligence", "Route")}
      <select name="route">
        <option :for={route <- @routes} value={route} selected={route == @route}>
          {UILabels.route_label(route, @locale)}
        </option>
      </select>
    </label>
    <label>
      {dgettext("intelligence", "SLA hours")}<input
        name="slaHours"
        type="number"
        min="1"
        max="720"
        value={@rule && @rule.sla_hours}
        placeholder={dgettext("intelligence", "do not change")}
      />
    </label>
    <label>
      {dgettext("intelligence", "Snooze (hours)")}<input
        name="snoozeHours"
        type="number"
        min="1"
        max="720"
        value={@rule && @rule.snooze_hours}
        placeholder={dgettext("intelligence", "do not snooze")}
      />
    </label>
    <label class="checkRow spanAll">
      <input type="checkbox" name="enabled" value="1" checked={@enabled} /> {dgettext("intelligence", "Rule enabled")}
    </label>
    """
  end

  # ---------------------------------------------------------------------------------------------------------------
  # Approval rules (ApprovalRules.tsx)
  # ---------------------------------------------------------------------------------------------------------------

  defp role_label("admin", _locale), do: "Admin"
  defp role_label("editor", _locale), do: dgettext("intelligence", "Editor")
  defp role_label(_role, _locale), do: dgettext("intelligence", "Viewer")

  defp conditions(policy, apps, labels, locale) do
    app_name = fn id ->
      Enum.find_value(apps, dgettext("intelligence", "Unknown app"), &(&1.id == id && &1.name))
    end

    [
      policy.app_id && app_name.(policy.app_id),
      policy.min_rating && "≥ #{policy.min_rating}★",
      policy.max_rating && "≤ #{policy.max_rating}★",
      policy.label_slug &&
        Enum.find_value(labels, policy.label_slug, &(&1.slug == policy.label_slug && &1.name)),
      policy.route && UILabels.route_label(policy.route, locale),
      policy.quality_status && UILabels.quality_status_label(policy.quality_status, locale),
      policy.author_role && role_label(policy.author_role, locale)
    ]
    |> Enum.filter(&is_binary/1)
  end

  defp active_rules_text(1), do: dgettext("intelligence", "Active · %{count} rule", count: 1)
  defp active_rules_text(n), do: dgettext("intelligence", "Active · %{count} rules", count: n)
  defp inactive_rules_text(1), do: dgettext("intelligence", "Inactive · %{count} rule", count: 1)
  defp inactive_rules_text(n), do: dgettext("intelligence", "Inactive · %{count} rules", count: n)

  attr :policies, :list, required: true
  attr :apps, :list, required: true
  attr :labels, :list, required: true
  attr :locale, :string, required: true

  def approval_rules(assigns) do
    active = Enum.filter(assigns.policies, & &1.enabled)

    assigns =
      assign(assigns,
        active: active,
        rows: Enum.map(assigns.policies, &{&1, conditions(&1, assigns.apps, assigns.labels, assigns.locale)})
      )

    ~H"""
    <.section
      id="approval-rules"
      title={dgettext("intelligence", "Approval rules")}
      description={
        dgettext(
          "intelligence",
          "Decide which responses need admin approval before publishing. The first matching active rule applies; if none matches, the app setting applies."
        )
      }
    >
      <:status>
        <%= cond do %>
          <% @active != [] -> %>
            <.status_pill tone="good">
              {active_rules_text(length(@active))}
            </.status_pill>
          <% @policies != [] -> %>
            <.status_pill>
              {inactive_rules_text(length(@policies))}
            </.status_pill>
          <% true -> %>
            <.status_pill>{dgettext("intelligence", "Not set up")}</.status_pill>
        <% end %>
      </:status>
      <ul :if={@policies != []} class="ixRows">
        <li :for={{p, conds} <- @rows} class="ixRow" id={"approval-#{p.id}"}>
          <div class="ixRowMain">
            <div class="ixRowTitle">
              <span class="ixScore" title={dgettext("intelligence", "Order")}>{p.priority_order}</span><span>{p.name}</span>
            </div>
            <div class="ixRowMeta">
              <%= if conds != [] do %>
                <span :for={c <- conds}>{c}</span>
              <% else %>
                <span>{dgettext("intelligence", "All reviews")}</span>
              <% end %>
            </div>
          </div>
          <div class="ixRowSide">
            <.status_pill :if={!p.enabled}>{dgettext("intelligence", "Inactive")}</.status_pill>
            <.status_pill :if={p.require_admin} tone="warn">{dgettext("intelligence", "Admin approval")}</.status_pill>
            <.status_pill :if={!p.require_admin} tone="good">{dgettext("intelligence", "Direct")}</.status_pill>
          </div>
          <.disclosure class="plain" summary={dgettext("intelligence", "Edit")}>
            <form class="ixFormGrid" phx-submit="intel">
              <input type="hidden" name="endpoint" value="platform" />
              <input type="hidden" name="policyId" value={p.id} />
              <.approval_fields policy={p} apps={@apps} labels={@labels} locale={@locale} />
              <div class="spanAll ixActions">
                <button class="button sm" name="action" value="approval_save">{dgettext("intelligence", "Save")}</button>
                <button
                  class="button danger sm"
                  name="action"
                  value="approval_delete"
                  data-confirm={dgettext("intelligence", "Delete approval rule “%{name}”?", name: p.name)}
                >
                  {dgettext("intelligence", "Delete")}
                </button>
              </div>
            </form>
          </.disclosure>
        </li>
      </ul>
      <.empty_state
        :if={@policies == []}
        compact
        title={dgettext("intelligence", "No approval rules yet")}
        text={
          dgettext(
            "intelligence",
            "Each app's approval setting applies. Add a rule, e.g. “1–2★ responses by editors need admin approval”."
          )
        }
      />
      <.disclosure open={@policies == []}>
        <:summary_slot><span aria-hidden="true">＋</span> {dgettext("intelligence", "Add approval rule")}</:summary_slot>
        <form class="ixFormGrid" phx-submit="intel">
          <input type="hidden" name="endpoint" value="platform" />
          <.approval_fields policy={nil} apps={@apps} labels={@labels} locale={@locale} />
          <div class="spanAll">
            <button class="button" name="action" value="approval_save">{dgettext("intelligence", "Add rule")}</button>
          </div>
        </form>
      </.disclosure>
    </.section>
    """
  end

  attr :policy, :any, default: nil
  attr :apps, :list, required: true
  attr :labels, :list, required: true
  attr :locale, :string, required: true

  defp approval_fields(assigns) do
    p = assigns.policy

    assigns =
      assign(assigns,
        ratings: @ratings,
        app_id: (p && p.app_id) || "",
        label_slug: (p && p.label_slug) || "",
        unknown_label: p && p.label_slug && not Enum.any?(assigns.labels, &(&1.slug == p.label_slug)),
        min_rating: if(p && p.min_rating, do: to_string(p.min_rating), else: ""),
        max_rating: if(p && p.max_rating, do: to_string(p.max_rating), else: ""),
        route: (p && p.route) || "",
        quality: (p && p.quality_status) || "",
        role: (p && p.author_role) || "",
        require_admin: if(p, do: p.require_admin == true, else: true),
        enabled: if(p, do: p.enabled == true, else: true)
      )

    ~H"""
    <label class="span2">
      {dgettext("intelligence", "Name")}<input
        name="name"
        required
        maxlength="100"
        autocomplete="off"
        value={@policy && @policy.name}
      />
    </label>
    <label>
      {dgettext("intelligence", "Order")}
      <span class="fieldOptional">({dgettext("intelligence", "lower = first")})</span><input
        name="priorityOrder"
        type="number"
        inputmode="numeric"
        min="1"
        max="10000"
        value={if @policy, do: @policy.priority_order, else: 100}
      />
    </label>
    <label>
      App<select name="appId">
        <option value="">{dgettext("intelligence", "All apps")}</option>
        <option :for={a <- @apps} value={a.id} selected={a.id == @app_id}>{a.name}</option>
      </select>
    </label>
    <label>
      Label<select name="labelSlug">
        <option value="">{dgettext("intelligence", "All")}</option>
        <option :for={l <- @labels} value={l.slug} selected={l.slug == @label_slug}>{l.name}</option>
        <option :if={@unknown_label} value={@label_slug} selected>{@label_slug}</option>
      </select>
    </label>
    <label>
      {dgettext("intelligence", "Rating from")}
      <select name="minRating">
        <option value="">{dgettext("intelligence", "Any")}</option>
        <option :for={x <- @ratings} value={x} selected={to_string(x) == @min_rating}>{x} ★</option>
      </select>
    </label>
    <label>
      {dgettext("intelligence", "Rating to")}
      <select name="maxRating">
        <option value="">{dgettext("intelligence", "Any")}</option>
        <option :for={x <- @ratings} value={x} selected={to_string(x) == @max_rating}>{x} ★</option>
      </select>
    </label>
    <label>
      {dgettext("intelligence", "Route")}
      <select name="route">
        <option value="">{dgettext("intelligence", "All")}</option>
        <option :for={r <- ~w(general support development)} value={r} selected={r == @route}>
          {UILabels.route_label(r, @locale)}
        </option>
      </select>
    </label>
    <label>
      {dgettext("intelligence", "Quality gate")}
      <select name="qualityStatus">
        <option value="">{dgettext("intelligence", "All")}</option>
        <option :for={q <- ~w(pass warning block)} value={q} selected={q == @quality}>
          {UILabels.quality_status_label(q, @locale)}
        </option>
      </select>
    </label>
    <label>
      {dgettext("intelligence", "Author role")}
      <select name="authorRole">
        <option value="">{dgettext("intelligence", "All")}</option>
        <option value="editor" selected={@role == "editor"}>{role_label("editor", @locale)}</option>
        <option value="admin" selected={@role == "admin"}>Admin</option>
      </select>
    </label>
    <label class="checkRow spanAll">
      <input type="checkbox" name="requireAdmin" value="1" checked={@require_admin} />
      <span>
        {dgettext("intelligence", "Admin approval required")}
        <small class="ixMuted">
          · {dgettext("intelligence", "unchecked = responses may be published directly")}
        </small>
      </span>
    </label>
    <label class="checkRow spanAll">
      <input type="checkbox" name="enabled" value="1" checked={@enabled} /> {dgettext("intelligence", "Rule enabled")}
    </label>
    """
  end

  # ---------------------------------------------------------------------------------------------------------------
  # Detection sections (DetectionSections.tsx): watchlists + store expectations + shared known issues, outage mode,
  # content guardrails (all posted to the former /api/intelligence/advanced)
  # ---------------------------------------------------------------------------------------------------------------

  attr :apps, :list, required: true, doc: "enabled apps only"
  attr :config, :map, required: true
  attr :incidents, :list, required: true
  attr :known_issues, :list, required: true
  attr :shared, :list, required: true
  attr :locale, :string, required: true

  def detection(assigns) do
    config = assigns.config

    assigns =
      assign(assigns,
        guardrails: Map.new(config.guardrails, &{&1.app_id, &1}),
        metadata: Map.new(config.metadata, &{&1.app_id, &1}),
        active_watchlists: Enum.filter(config.watchlists, & &1.active),
        active_outages: Enum.filter(config.outages, &(&1.status == "active"))
      )

    ~H"""
    <.section
      id="watchlists"
      title={dgettext("intelligence", "Watchlists & detection rules")}
      description={
        dgettext(
          "intelligence",
          "Watches terms around upcoming releases and compares reviews with your store claims – matches appear under “Issues & releases”."
        )
      }
    >
      <:status>
        <%= cond do %>
          <% @active_watchlists != [] -> %>
            <.status_pill tone="good">
              {watchlists_text(length(@active_watchlists))}
            </.status_pill>
          <% @config.watchlists != [] -> %>
            <.status_pill>{dgettext("intelligence", "All inactive")}</.status_pill>
          <% true -> %>
            <.status_pill>{dgettext("intelligence", "Not set up")}</.status_pill>
        <% end %>
      </:status>
      <h3 class="fbSubhead">{dgettext("intelligence", "Pre-release watchlists")}</h3>
      <ul :if={@config.watchlists != []} class="ixRows">
        <li :for={w <- @config.watchlists} class="ixRow" id={"watchlist-#{w.id}"}>
          <div class="ixRowMain">
            <div class="ixRowTitle">
              {w.topic}
              <.status_pill tone={if w.active, do: "good", else: "neutral"}>
                {if w.active,
                  do: dgettext("intelligence", "Active"),
                  else: dgettext("intelligence", "Inactive")}
              </.status_pill>
            </div>
            <div class="ixRowMeta">
              <span>{w.app_name}</span>
              <span :if={w.version}>{dgettext("intelligence", "Version")} {w.version}</span>
              <span :if={w.severity}>{UILabels.severity_label(w.severity, @locale)}</span>
            </div>
          </div>
          <div class="ixRowSide">
            <form phx-submit="intel">
              <input type="hidden" name="endpoint" value="advanced" />
              <input type="hidden" name="_id" value={w.id} />
              <button
                class="button danger sm"
                name="action"
                value="watchlist_delete"
                data-confirm={dgettext("intelligence", "Delete watchlist “%{topic}”?", topic: w.topic)}
              >
                {dgettext("intelligence", "Delete")}
              </button>
            </form>
          </div>
        </li>
      </ul>
      <.empty_state
        :if={@config.watchlists == []}
        compact
        title={dgettext("intelligence", "No watchlist yet")}
        text={
          dgettext(
            "intelligence",
            "Before a release, define which terms ReviewRelay should watch, e.g. “login” after version 4.2."
          )
        }
      />
      <%= if @apps != [] do %>
        <.disclosure open={@config.watchlists == []}>
          <:summary_slot><span aria-hidden="true">＋</span> {dgettext("intelligence", "Create watchlist")}</:summary_slot>
          <form phx-submit="intel" class="ixFormGrid">
            <input type="hidden" name="endpoint" value="advanced" />
            <.app_select apps={@apps} />
            <label>
              {dgettext("intelligence", "Version")}
              <span class="fieldOptional">({dgettext("intelligence", "optional")})</span><input name="version" />
            </label>
            <label>
              {dgettext("intelligence", "Topic")}<input
                name="topic"
                required
                placeholder={dgettext("intelligence", "e.g. login after 4.2")}
              />
            </label>
            <label>
              {dgettext("intelligence", "Severity")}
              <select name="severity">
                <option value="info">{UILabels.severity_label("info", @locale)}</option>
                <option value="warning" selected>{UILabels.severity_label("warning", @locale)}</option>
                <option value="critical">{UILabels.severity_label("critical", @locale)}</option>
              </select>
            </label>
            <label class="spanAll">
              {dgettext("intelligence", "Keywords (comma-separated)")}<textarea
                name="keywords"
                required
                rows="2"
                style="min-height: 64px"
                placeholder="login, anmelden, auth"
              ></textarea>
            </label>
            <label class="checkRow">
              <input type="checkbox" name="active" value="1" checked /> {dgettext("intelligence", "Active")}
            </label>
            <div class="spanAll">
              <button class="button" name="action" value="watchlist_save">
                {dgettext("intelligence", "Create watchlist")}
              </button>
            </div>
          </form>
        </.disclosure>
      <% else %>
        <.no_apps />
      <% end %>

      <.disclosure
        summary={dgettext("intelligence", "Store claims & expectations per app")}
        meta={
          dgettext("intelligence", "%{count} of %{total} maintained",
            count: map_size(@metadata),
            total: length(@apps)
          )
        }
      >
        <p class="ixMuted" style="margin: 0; font-size: 13px">
          {dgettext(
            "intelligence",
            "ReviewRelay uses this to detect expectation gaps: reviews missing something the store promises or the app does not support."
          )}
        </p>
        <%= if @apps != [] do %>
          <.disclosure
            :for={app <- @apps}
            summary={app.name}
            meta={metadata_meta(@metadata[app.id], @locale)}
          >
            <form phx-submit="intel" class="ixFormGrid">
              <input type="hidden" name="endpoint" value="advanced" />
              <input type="hidden" name="appId" value={app.id} />
              <label class="spanAll">
                {dgettext("intelligence", "Store claims")}<textarea
                  name="storeClaims"
                  rows="2"
                  placeholder={dgettext("intelligence", "offline, family sharing …")}
                >{field_value(@metadata[app.id], :store_claims)}</textarea>
              </label>
              <label>
                {dgettext("intelligence", "Expected capabilities")}<textarea
                  name="expectedCapabilities"
                  rows="2"
                >{field_value(@metadata[app.id], :expected_capabilities)}</textarea>
              </label>
              <label>
                {dgettext("intelligence", "Unsupported capabilities")}<textarea
                  name="unsupportedCapabilities"
                  rows="2"
                  placeholder="offline, CarPlay …"
                >{field_value(@metadata[app.id], :unsupported_capabilities)}</textarea>
              </label>
              <div class="spanAll">
                <button class="button sm" name="action" value="metadata_save">
                  {dgettext("intelligence", "Save expectations")}
                </button>
              </div>
            </form>
          </.disclosure>
        <% else %>
          <.no_apps />
        <% end %>
      </.disclosure>

      <.disclosure
        summary={dgettext("intelligence", "Known issues shared across apps")}
        meta={Format.int(length(@shared), @locale)}
      >
        <p class="ixMuted" style="margin: 0; font-size: 13px">
          {dgettext(
            "intelligence",
            "A known issue also applies to other apps – reviews of those apps are matched to it too."
          )}
        </p>
        <%= if @known_issues != [] and @apps != [] do %>
          <form phx-submit="intel" class="ixInlineForm">
            <input type="hidden" name="endpoint" value="advanced" />
            <select name="knownIssueId" aria-label={dgettext("intelligence", "Known issue")}>
              <option :for={k <- @known_issues} value={k.id}>{k.app_name} · {k.title}</option>
            </select>
            <select name="appId" aria-label={dgettext("intelligence", "Additional app")}>
              <option :for={a <- @apps} value={a.id}>{a.name}</option>
            </select>
            <button class="button sm" name="action" value="known_issue_link">{dgettext("intelligence", "Link app")}</button>
          </form>
        <% else %>
          <.empty_state compact title={dgettext("intelligence", "No known issues yet")} />
        <% end %>
        <ul :if={@shared != []} class="ixRows">
          <li :for={row <- @shared} class="ixRow">
            <div class="ixRowMain">
              <div class="ixRowTitle">{row.title}</div>
              <div class="ixRowMeta"><span>→ {row.app_name}</span></div>
            </div>
            <div class="ixRowSide">
              <form phx-submit="intel">
                <input type="hidden" name="endpoint" value="advanced" />
                <input type="hidden" name="knownIssueId" value={row.known_issue_id} />
                <input type="hidden" name="appId" value={row.app_id} />
                <button
                  class="button danger sm"
                  name="action"
                  value="known_issue_unlink"
                  data-confirm={dgettext("intelligence", "Remove this app link?")}
                >
                  {dgettext("intelligence", "Remove link")}
                </button>
              </form>
            </div>
          </li>
        </ul>
      </.disclosure>
    </.section>

    <.section
      id="outage-mode"
      title={dgettext("intelligence", "Outage mode")}
      description={
        dgettext(
          "intelligence",
          "During an active outage, responses use stored guidance and a shorter handling deadline."
        )
      }
    >
      <:status>
        <.status_pill :if={@active_outages != []} tone="bad">
          {dgettext("intelligence", "%{count} active", count: length(@active_outages))}
        </.status_pill>
        <.status_pill :if={@active_outages == []}>{dgettext("intelligence", "Inactive")}</.status_pill>
      </:status>
      <ul :if={@config.outages != []} class="ixRows">
        <li :for={o <- @config.outages} class="ixRow" id={"outage-#{o.id}"}>
          <div class="ixRowMain">
            <div class="ixRowTitle">
              {o.title}
              <.status_pill tone={if o.status == "active", do: "bad", else: "neutral"}>
                {UILabels.workflow_state_label(o.status, @locale)}
              </.status_pill>
            </div>
            <div class="ixRowMeta">
              <span>{o.app_name}</span><span :if={o.started_at}>{Format.date_time(o.started_at, @locale)}</span>
            </div>
          </div>
          <div :if={o.status == "active"} class="ixRowSide">
            <form phx-submit="intel">
              <input type="hidden" name="endpoint" value="advanced" />
              <input type="hidden" name="_id" value={o.id} />
              <button class="button secondary sm" name="action" value="outage_end">{dgettext("intelligence", "End")}</button>
            </form>
          </div>
        </li>
      </ul>
      <.empty_state
        :if={@config.outages == []}
        compact
        title={dgettext("intelligence", "Outage mode not used yet")}
        text={
          dgettext(
            "intelligence",
            "Turn it on when many reviews report the same problem, e.g. a login outage."
          )
        }
      />
      <%= if @apps != [] do %>
        <.disclosure>
          <:summary_slot><span aria-hidden="true">＋</span> {dgettext("intelligence", "Enable outage mode")}</:summary_slot>
          <form phx-submit="intel" class="ixFormGrid">
            <input type="hidden" name="endpoint" value="advanced" />
            <.app_select apps={@apps} />
            <label>
              Incident
              <span class="fieldOptional">({dgettext("intelligence", "optional")})</span><select name="incidentId">
                <option value="">—</option>
                <option :for={i <- @incidents} value={i.id}>{i.app_name} · {i.title}</option>
              </select>
            </label>
            <label>
              {dgettext("intelligence", "Title")}<input
                name="title"
                required
                placeholder={dgettext("intelligence", "Login outage")}
              />
            </label>
            <label>
              {dgettext("intelligence", "Deadline (hours)")}<input type="number" name="slaHours" min="1" max="72" value="1" />
            </label>
            <label class="spanAll">
              {dgettext("intelligence", "Response guidance")}<textarea
                name="guidance"
                rows="3"
                placeholder={dgettext("intelligence", "Acknowledge the issue, do not promise an ETA …")}
              ></textarea>
            </label>
            <div class="spanAll">
              <button class="button" name="action" value="outage_start">
                {dgettext("intelligence", "Enable outage mode")}
              </button>
            </div>
          </form>
        </.disclosure>
      <% else %>
        <.no_apps />
      <% end %>
    </.section>

    <.section
      id="guardrails"
      title={dgettext("intelligence", "Content guardrails")}
      description={
        dgettext(
          "intelligence",
          "Blocks risky statements in responses, e.g. refund promises or personal data – adjustable per app."
        )
      }
    >
      <:status>
        <.status_pill :if={map_size(@guardrails) > 0} tone="good">
          {dgettext("intelligence", "Customized · %{count} of %{total} apps",
            count: map_size(@guardrails),
            total: length(@apps)
          )}
        </.status_pill>
        <.status_pill :if={map_size(@guardrails) == 0} tone="info">
          {dgettext("intelligence", "Default rules active")}
        </.status_pill>
      </:status>
      <%= if @apps != [] do %>
        <.disclosure :for={app <- @apps} summary={app.name} meta={guardrail_meta(@guardrails[app.id], @locale)}>
          <form phx-submit="intel" class="ixFormGrid">
            <input type="hidden" name="endpoint" value="advanced" />
            <input type="hidden" name="appId" value={app.id} />
            <label class="checkRow">
              <input
                type="checkbox"
                name="medicalClaims"
                value="1"
                checked={on(@guardrails[app.id], :medical_claims, false)}
              />
              {dgettext("intelligence", "Block medical claims")}
            </label>
            <label class="checkRow">
              <input
                type="checkbox"
                name="refundPromises"
                value="1"
                checked={on(@guardrails[app.id], :refund_promises, true)}
              />
              {dgettext("intelligence", "Block refund promises")}
            </label>
            <label class="checkRow">
              <input
                type="checkbox"
                name="guaranteePromises"
                value="1"
                checked={on(@guardrails[app.id], :guarantee_promises, true)}
              />
              {dgettext("intelligence", "Block guarantee promises")}
            </label>
            <label class="checkRow">
              <input
                type="checkbox"
                name="liabilityAdmissions"
                value="1"
                checked={on(@guardrails[app.id], :liability_admissions, true)}
              />
              {dgettext("intelligence", "Block liability admissions")}
            </label>
            <label class="checkRow">
              <input
                type="checkbox"
                name="piiPublication"
                value="1"
                checked={on(@guardrails[app.id], :pii_publication, true)}
              />
              {dgettext("intelligence", "Block publication of personal data")}
            </label>
            <label class="spanAll">
              {dgettext("intelligence", "Custom rules (one per line)")}<textarea name="customRules" rows="3">{field_value(@guardrails[app.id], :custom_rules)}</textarea>
            </label>
            <div class="spanAll">
              <button class="button sm" name="action" value="guardrails_save">
                {dgettext("intelligence", "Save guardrails")}
              </button>
            </div>
          </form>
        </.disclosure>
      <% else %>
        <.no_apps />
      <% end %>
    </.section>
    """
  end

  defp watchlists_text(1), do: dgettext("intelligence", "Active · %{count} watchlist", count: 1)
  defp watchlists_text(n), do: dgettext("intelligence", "Active · %{count} watchlists", count: n)

  defp metadata_meta(nil, _locale), do: dgettext("intelligence", "empty")

  defp metadata_meta(m, locale),
    do: dgettext("intelligence", "saved %{time}", time: Format.relative(m.updated_at, locale))

  defp guardrail_meta(nil, _locale), do: dgettext("intelligence", "Default")

  defp guardrail_meta(g, locale),
    do: dgettext("intelligence", "saved %{time}", time: Format.relative(g.updated_at, locale))

  defp on(nil, _key, fallback), do: fallback
  defp on(row, key, _fallback), do: Map.get(row, key) == true

  defp field_value(nil, _key), do: ""
  defp field_value(row, key), do: Map.get(row, key) || ""

  attr :apps, :list, required: true

  defp app_select(assigns) do
    ~H"""
    <label>
      App<select name="appId" required>
        <option :for={a <- @apps} value={a.id}>{a.name}</option>
      </select>
    </label>
    """
  end

  defp no_apps(assigns) do
    ~H"""
    <.empty_state
      compact
      title={dgettext("intelligence", "No enabled apps")}
      text={dgettext("intelligence", "Enable an app first to use these rules.")}
    />
    """
  end
end
