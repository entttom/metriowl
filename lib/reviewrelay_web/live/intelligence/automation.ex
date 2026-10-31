defmodule ReviewRelayWeb.IntelligenceLive.Automation do
  @moduledoc """
  `/intelligence/automation` (port of `src/app/intelligence/automation/page.tsx`, admins only): triage rules, approval
  rules, follow-ups after a fix, follow-up campaigns, rating uplift and the detection sections (watchlists, store
  expectations, shared known issues, outage mode, guardrails). Form actions run through
  `ReviewRelayWeb.IntelligenceLive.Actions` with the same validation and texts as the former POST routes.
  """
  use ReviewRelayWeb, :live_view

  import Ecto.Query
  import ReviewRelayWeb.IntelligenceComponents
  import ReviewRelayWeb.AutomationComponents

  alias ReviewRelay.Intelligence.{
    ApprovalRules,
    Apps,
    Followups,
    ProductIntelligence,
    RatingUplift,
    Triage,
    Util,
    VocManagement
  }

  alias ReviewRelayWeb.{Format, UILabels}

  @impl true
  def mount(_params, _session, socket) do
    {:ok, socket |> assign(:page_title, dgettext("intelligence", "Automation")) |> load()}
  end

  @impl true
  def handle_event("intel", params, socket) do
    # Forms send record ids as `_id` (an input named "id" would shadow the form element's id in LiveView).
    params =
      case params do
        %{"_id" => id} -> Map.put(params, "id", id)
        _ -> params
      end

    socket =
      case ReviewRelayWeb.IntelligenceLive.Actions.run(params, socket.assigns.current_actor, socket.assigns.locale) do
        {:ok, flash} -> put_flash(socket, :info, flash)
        {:error, flash} -> put_flash(socket, :error, flash)
      end

    {:noreply, load(socket)}
  end

  defp load(socket) do
    actor = socket.assigns.current_actor
    tenant_id = actor.tenant_id
    system = ReviewRelay.Tenancy.system_opts(tenant_id)

    apps = Apps.list(tenant_id, actor)
    enabled_apps = Enum.filter(apps, & &1.enabled)

    users =
      ReviewRelay.Accounts.User
      |> Ash.Query.sort(display_name: :asc)
      |> Ash.read!(system)
      |> Enum.filter(&(&1.enabled and &1.role != "viewer"))

    labels =
      ReviewRelay.AI.ReviewLabel
      |> Ash.Query.sort(name: :asc)
      |> Ash.read!(system)
      |> Enum.filter(& &1.enabled)

    rules = Triage.list_rules(tenant_id, actor)
    known_issues = ProductIntelligence.list_known_issues(tenant_id, actor)
    campaigns = Followups.list(tenant_id, actor)
    policies = ApprovalRules.list(tenant_id, actor)
    config = VocManagement.list_configuration(tenant_id, actor)

    assign(socket,
      apps: apps,
      enabled_apps: enabled_apps,
      users: users,
      labels: labels,
      label_names: Map.new(labels, &{&1.slug, &1.name}),
      app_names: Map.new(apps, &{&1.id, &1.name}),
      user_names: Map.new(users, &{&1.id, &1.display_name}),
      issue_titles: Map.new(known_issues, &{&1.id, &1.title}),
      rules: rules,
      active_rules: Enum.filter(rules, & &1.enabled),
      fixed_issues: Enum.filter(known_issues, &(&1.status == "fixed")),
      campaigns: campaigns,
      running_campaigns: Enum.reject(campaigns, &(&1.status == "complete")),
      uplift: RatingUplift.compute(tenant_id),
      policies: policies,
      active_policies: Enum.filter(policies, & &1.enabled),
      config: config,
      active_watchlists: Enum.filter(config.watchlists, & &1.active),
      open_incidents: open_incidents(tenant_id),
      known_issue_options: known_issue_options(tenant_id),
      shared_issues: shared_issues(tenant_id)
    )
  end

  defp open_incidents(tenant_id) do
    Util.all(
      tenant_id,
      from(i in "incidents",
        join: a in "apps",
        on: a.id == i.app_id,
        where: i.status != "resolved",
        order_by: [asc: a.name, desc: i.updated_at],
        select: %{id: i.id, app_id: i.app_id, title: i.title, status: i.status, app_name: a.name}
      )
    )
  end

  defp known_issue_options(tenant_id) do
    Util.all(
      tenant_id,
      from(k in "known_issues",
        join: a in "apps",
        on: a.id == k.app_id,
        order_by: [desc: k.updated_at],
        limit: 100,
        select: %{id: k.id, app_id: k.app_id, title: k.title, status: k.status, app_name: a.name}
      )
    )
  end

  defp shared_issues(tenant_id) do
    Util.all(
      tenant_id,
      from(x in "known_issue_app_links",
        join: k in "known_issues",
        on: k.id == x.known_issue_id,
        join: a in "apps",
        on: a.id == x.app_id,
        order_by: [asc: k.title, asc: a.name],
        select: %{known_issue_id: x.known_issue_id, app_id: x.app_id, title: k.title, app_name: a.name}
      )
    )
  end

  # count(n, [de, de_plural], [en, en_plural]) of the TSX page.
  defp rules_count(1), do: dgettext("intelligence", "%{count} rule", count: 1)
  defp rules_count(n), do: dgettext("intelligence", "%{count} rules", count: n)
  defp fixed_count(1), do: dgettext("intelligence", "%{count} fixed issue", count: 1)
  defp fixed_count(n), do: dgettext("intelligence", "%{count} fixed issues", count: n)
  defp campaigns_count(1), do: dgettext("intelligence", "%{count} campaign", count: 1)
  defp campaigns_count(n), do: dgettext("intelligence", "%{count} campaigns", count: n)

  defp source_label("ai"), do: dgettext("intelligence", "AI draft")
  defp source_label("manual"), do: dgettext("intelligence", "Manual")
  defp source_label(_), do: dgettext("intelligence", "Unknown")

  defp uplift_tone(%{changed_after_response: 0}), do: "default"
  defp uplift_tone(%{average_delta: d}) when d > 0, do: "good"
  defp uplift_tone(%{average_delta: d}) when d < 0, do: "bad"
  defp uplift_tone(_), do: "default"

  defp uplift_rows(uplift, app_names) do
    by_source =
      uplift.by_source
      |> Enum.filter(&(&1.changed_after_response > 0))
      |> Enum.map(
        &%{
          key: "s:#{&1.source}",
          title: source_label(&1.source),
          kind: dgettext("intelligence", "Response source"),
          row: &1
        }
      )

    by_app =
      Enum.map(uplift.by_app, &%{key: "a:#{&1.app_id}", title: app_names[&1.app_id] || &1.app_id, kind: "App", row: &1})

    by_source ++ by_app
  end

  defp rule_ratings(rule) do
    if rule.min_rating || rule.max_rating,
      do: "#{rule.min_rating || 1}–#{rule.max_rating || 5}★",
      else: dgettext("intelligence", "any rating")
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
      <div id="automation-legacy-hash" phx-hook="LegacyHashRedirect" hidden></div>
      <div class="ixPage">
        <.page_header
          title={dgettext("intelligence", "Automation")}
          description={
            dgettext(
              "intelligence",
              "Rules that triage reviews, control approvals, prepare follow-ups after fixes and detect anomalies. No rule publishes responses on its own."
            )
          }
        >
          <:actions>
            <.link class="button secondary sm" navigate="/feedback?tab=features">
              {dgettext("intelligence", "Feature requests")}
            </.link>
          </:actions>
        </.page_header>

        <.stat_grid label={dgettext("intelligence", "Key metrics")}>
          <.stat_tile
            href="#triage"
            label={dgettext("intelligence", "Active triage rules")}
            value={Format.int(length(@active_rules), @locale)}
            hint={dgettext("intelligence", "%{count} in total", count: length(@rules))}
          />
          <.stat_tile
            href="#approval-rules"
            label={dgettext("intelligence", "Active approval rules")}
            value={Format.int(length(@active_policies), @locale)}
            hint={dgettext("intelligence", "%{count} in total", count: length(@policies))}
          />
          <.stat_tile
            href="#watchlists"
            label={dgettext("intelligence", "Active watchlists")}
            value={Format.int(length(@active_watchlists), @locale)}
            hint={dgettext("intelligence", "%{count} in total", count: length(@config.watchlists))}
          />
          <.stat_tile
            href="#uplift"
            label={dgettext("intelligence", "Avg. rating change after response")}
            value={
              if @uplift.changed_after_response > 0,
                do: "#{Format.signed(@uplift.average_delta, @locale)} ★",
                else: "—"
            }
            tone={uplift_tone(@uplift)}
            hint={
              if @uplift.changed_after_response > 0,
                do:
                  dgettext("intelligence", "%{count} changed · observation, not causation",
                    count: @uplift.changed_after_response
                  ),
                else: dgettext("intelligence", "no changes yet")
            }
          />
        </.stat_grid>

        <div class="fbSections">
          <.section
            id="triage"
            open
            title={dgettext("intelligence", "Triage rules")}
            description={
              dgettext(
                "intelligence",
                "Automatically organize new reviews: priority, route, owner and SLA. The first matching active rule (by order) applies."
              )
            }
          >
            <:status>
              <%= cond do %>
                <% @active_rules != [] -> %>
                  <.status_pill tone="good">
                    {dgettext("intelligence", "Active")} · {rules_count(length(@active_rules))}
                  </.status_pill>
                <% @rules != [] -> %>
                  <.status_pill>{dgettext("intelligence", "Inactive")} · {rules_count(length(@rules))}</.status_pill>
                <% true -> %>
                  <.status_pill>{dgettext("intelligence", "Not set up")}</.status_pill>
              <% end %>
            </:status>
            <ul :if={@rules != []} class="ixRows">
              <li :for={rule <- @rules} class="ixRow" id={"triage-rule-#{rule.id}"}>
                <div class="ixRowMain">
                  <div class="ixRowTitle">
                    <span class="ixScore" title={dgettext("intelligence", "Order")}>{rule.priority_order}</span><span>{rule.name}</span>
                  </div>
                  <div class="ixRowMeta">
                    <span>
                      {if rule.app_id,
                        do: @app_names[rule.app_id] || rule.app_id,
                        else: dgettext("intelligence", "All apps")}
                    </span>
                    <span>{rule_ratings(rule)}</span>
                    <span>
                      {if rule.label_slug,
                        do: @label_names[rule.label_slug] || rule.label_slug,
                        else: dgettext("intelligence", "any label")}
                    </span>
                    <span :if={rule.territory}>{rule.territory}</span>
                    <span>
                      → {UILabels.route_label(rule.route, @locale)} · {UILabels.priority_label(rule.priority, @locale)}
                    </span>
                    <span :if={rule.assign_user_id}>
                      {@user_names[rule.assign_user_id] || dgettext("intelligence", "Unknown user")}
                    </span>
                    <span :if={rule.sla_hours}>SLA {Format.hours(rule.sla_hours, @locale)}</span>
                  </div>
                </div>
                <div class="ixRowSide">
                  <.status_pill tone={if rule.enabled, do: "good", else: "neutral"}>
                    {if rule.enabled, do: dgettext("intelligence", "Active"), else: dgettext("intelligence", "Inactive")}
                  </.status_pill>
                </div>
                <.disclosure class="plain" summary={dgettext("intelligence", "Edit")}>
                  <form class="ixFormGrid" phx-submit="intel">
                    <input type="hidden" name="endpoint" value="automation" />
                    <input type="hidden" name="action" value="triage_save" />
                    <input type="hidden" name="ruleId" value={rule.id} />
                    <.triage_fields rule={rule} apps={@apps} labels={@labels} users={@users} locale={@locale} />
                    <div class="spanAll ixActions">
                      <button class="button sm">{dgettext("intelligence", "Save")}</button>
                      <button
                        class="button danger sm"
                        name="action"
                        value="triage_delete"
                        data-confirm={dgettext("intelligence", "Delete rule “%{name}”?", name: rule.name)}
                      >
                        {dgettext("intelligence", "Delete")}
                      </button>
                    </div>
                  </form>
                </.disclosure>
              </li>
            </ul>
            <.empty_state
              :if={@rules == []}
              compact
              title={dgettext("intelligence", "No triage rules yet")}
              text={
                dgettext(
                  "intelligence",
                  "Create your first rule, e.g. “1–2★ with label crash → development, high priority”."
                )
              }
            />
            <.disclosure open={@rules == []}>
              <:summary_slot>
                <span aria-hidden="true">＋</span> {dgettext("intelligence", "Create triage rule")}
              </:summary_slot>
              <form class="ixFormGrid" phx-submit="intel">
                <input type="hidden" name="endpoint" value="automation" />
                <input type="hidden" name="action" value="triage_save" />
                <.triage_fields apps={@apps} labels={@labels} users={@users} locale={@locale} />
                <div class="spanAll"><button class="button">{dgettext("intelligence", "Create rule")}</button></div>
              </form>
            </.disclosure>
          </.section>

          <.approval_rules policies={@policies} apps={@apps} labels={@labels} locale={@locale} />

          <.section
            id="followups"
            title={dgettext("intelligence", "Follow-up after a fix")}
            description={
              dgettext(
                "intelligence",
                "Prepares new response drafts for already answered reviews of a fixed issue – nothing is published before you review it."
              )
            }
          >
            <:status>
              <.status_pill :if={@fixed_issues != []} tone="info">
                {dgettext("intelligence", "Ready")} · {fixed_count(length(@fixed_issues))}
              </.status_pill>
              <.status_pill :if={@fixed_issues == []}>{dgettext("intelligence", "No fixed issue")}</.status_pill>
            </:status>
            <ul :if={@fixed_issues != []} class="ixRows">
              <li :for={issue <- @fixed_issues} class="ixRow">
                <div class="ixRowMain">
                  <div class="ixRowTitle">{issue.title}</div>
                  <div class="ixRowMeta">
                    <span>{@app_names[issue.app_id] || issue.app_id}</span>
                    <span :if={issue.fixed_version}>{dgettext("intelligence", "fixed in")} {issue.fixed_version}</span>
                  </div>
                </div>
                <div class="ixRowSide">
                  <form phx-submit="intel">
                    <input type="hidden" name="endpoint" value="automation" />
                    <input type="hidden" name="action" value="followup_create" />
                    <input type="hidden" name="knownIssueId" value={issue.id} />
                    <button class="button secondary sm">{dgettext("intelligence", "Prepare follow-ups")}</button>
                  </form>
                </div>
              </li>
            </ul>
            <.empty_state
              :if={@fixed_issues == []}
              compact
              title={dgettext("intelligence", "No issue marked fixed yet")}
              text={
                dgettext(
                  "intelligence",
                  "Once a known issue is marked fixed, you can prepare follow-up responses here."
                )
              }
            >
              <:action>
                <.link class="button secondary sm" navigate="/intelligence#known-issues">
                  {dgettext("intelligence", "Open known issues")}
                </.link>
              </:action>
            </.empty_state>
          </.section>

          <.section
            id="campaigns"
            title={dgettext("intelligence", "Follow-up campaigns")}
            description={
              dgettext(
                "intelligence",
                "Progress of prepared follow-ups: how many drafts were created and where something failed."
              )
            }
          >
            <:status>
              <%= cond do %>
                <% @running_campaigns != [] -> %>
                  <.status_pill tone="warn">
                    {dgettext("intelligence", "%{count} running", count: length(@running_campaigns))}
                  </.status_pill>
                <% @campaigns != [] -> %>
                  <.status_pill tone="good">{campaigns_count(length(@campaigns))}</.status_pill>
                <% true -> %>
                  <.status_pill>{dgettext("intelligence", "None yet")}</.status_pill>
              <% end %>
            </:status>
            <ul :if={@campaigns != []} class="ixRows">
              <li :for={c <- @campaigns} class="ixRow">
                <div class="ixRowMain">
                  <div class="ixRowTitle">{@issue_titles[c.known_issue_id] || "—"}</div>
                  <div class="ixRowMeta">
                    <span>{@app_names[c.app_id] || ""}</span><span>{Format.date(c.created_at, @locale)}</span>
                  </div>
                  <div class="fbRowStats">
                    <span><strong>{Format.int(c.total_count, @locale)}</strong> Reviews</span>
                    <span><strong>{Format.int(c.draft_count, @locale)}</strong> {dgettext("intelligence", "drafts")}</span>
                    <span>
                      <strong class={c.failed_count > 0 && "ixDeltaBad"}>{Format.int(c.failed_count, @locale)}</strong>
                      {dgettext("intelligence", "failed")}
                    </span>
                  </div>
                </div>
                <div class="ixRowSide">
                  <.status_pill tone={
                    case c.status do
                      "complete" -> "good"
                      "partial" -> "warn"
                      _ -> "neutral"
                    end
                  }>
                    {UILabels.workflow_state_label(c.status, @locale)}
                  </.status_pill>
                </div>
              </li>
            </ul>
            <.empty_state
              :if={@campaigns == []}
              compact
              title={dgettext("intelligence", "No campaigns yet")}
              text={
                dgettext(
                  "intelligence",
                  "Campaigns are created when you prepare follow-ups under “Follow-up after a fix”."
                )
              }
            >
              <:action :if={@fixed_issues != []}>
                <a class="button secondary sm" href="#followups">{dgettext("intelligence", "Prepare follow-ups")}</a>
              </:action>
            </.empty_state>
          </.section>

          <.section
            id="uplift"
            title={dgettext("intelligence", "Rating after a published response")}
            description={
              dgettext(
                "intelligence",
                "Observed changes after customers reacted to your response – %{count} answered reviews were originally rated 1–2★. This does not establish causation.",
                count: @uplift.answered_negative
              )
            }
          >
            <:status>
              <.status_pill
                :if={@uplift.changed_after_response > 0}
                tone={
                  cond do
                    @uplift.average_delta > 0 -> "good"
                    @uplift.average_delta < 0 -> "bad"
                    true -> "neutral"
                  end
                }
              >
                {dgettext("intelligence", "%{improved} improved · %{worsened} worsened",
                  improved: @uplift.improved,
                  worsened: @uplift.worsened
                )}
              </.status_pill>
              <.status_pill :if={@uplift.changed_after_response == 0}>
                {dgettext("intelligence", "No data yet")}
              </.status_pill>
            </:status>
            <ul :if={@uplift.changed_after_response > 0} class="ixRows">
              <li :for={item <- uplift_rows(@uplift, @app_names)} class="ixRow" id={"uplift-#{item.key}"}>
                <div class="ixRowMain">
                  <div class="ixRowTitle">
                    {item.title}<small class="ixMuted" style="font-weight: 500">{item.kind}</small>
                  </div>
                  <div class="fbRowStats">
                    <span>
                      <strong>{Format.int(item.row.changed_after_response, @locale)}</strong>
                      {dgettext("intelligence", "changed")}
                    </span>
                    <span><strong>{Format.int(item.row.improved, @locale)}</strong> {dgettext("intelligence", "improved")}</span>
                    <span><strong>{Format.int(item.row.worsened, @locale)}</strong> {dgettext("intelligence", "worsened")}</span>
                  </div>
                </div>
                <div class="ixRowSide">
                  <.delta
                    value={item.row.average_delta}
                    text={"#{Format.signed(item.row.average_delta, @locale)} ★"}
                    label={dgettext("intelligence", "Avg. change")}
                  />
                </div>
              </li>
            </ul>
            <.empty_state
              :if={@uplift.changed_after_response == 0}
              compact
              title={dgettext("intelligence", "No changes after responses observed yet")}
              text={
                dgettext(
                  "intelligence",
                  "When a customer edits their review after your response, it appears here."
                )
              }
            />
          </.section>

          <.detection
            apps={@enabled_apps}
            config={@config}
            incidents={@open_incidents}
            known_issues={@known_issue_options}
            shared={@shared_issues}
            locale={@locale}
          />
        </div>
      </div>
    </Layouts.app>
    """
  end
end
