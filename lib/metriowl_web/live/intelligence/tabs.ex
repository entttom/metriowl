defmodule MetriOwlWeb.IntelligenceTabs do
  @moduledoc """
  The four tabs of `/intelligence` (ports of `src/components/intelligence/{Incidents,Releases,Signals,Status}Tab.tsx`),
  markup and CSS classes 1:1. Data comes from `MetriOwl.Intelligence.Overview`.
  """
  use MetriOwlWeb, :html

  import MetriOwlWeb.IntelligenceComponents

  alias MetriOwlWeb.{Format, IntelI18n, UILabels}

  defp f_int(value, locale), do: Format.int(value || 0, locale)

  # ===============================================================================================================
  # Incidents
  # ===============================================================================================================

  attr :scope, :map, required: true
  attr :data, :map, required: true

  def incidents_tab(assigns) do
    ~H"""
    <div :if={@data.outages != []} class="ixCallout bad" role="status">
      <.pill tone="bad">{dgettext("intelligence", "Outage mode")}</.pill>
      <div>
        <strong>{Enum.map_join(@data.outages, " · ", &"#{&1.app_name} · #{&1.title}")}</strong>
        <p>
          {dgettext("intelligence", "Responses use the stored guidance and a shorter deadline.")}
          <%= if @scope.is_admin do %>
            <.link navigate="/intelligence/automation#outage-mode">
              {dgettext("intelligence", "Manage outage mode")}
            </.link>
          <% end %>
        </p>
      </div>
    </div>

    <section class="ixCard flush" aria-labelledby="incidents">
      <.section_head
        id="incidents"
        title={dgettext("intelligence", "Active incidents")}
        count={length(@data.active)}
        count_tone={
          cond do
            Enum.any?(@data.active, &(&1.severity == "critical")) -> "bad"
            @data.active != [] -> "warn"
            true -> "good"
          end
        }
        description={
          dgettext(
            "intelligence",
            "Recurring negative reviews for the same app version, grouped into issue clusters – with a cause hypothesis and suggested steps."
          )
        }
      />
      <%= if @data.active != [] do %>
        <ul class="ixRows">
          <.incident_row
            :for={incident <- @data.active}
            incident={incident}
            intel={@data.intel[incident.id]}
            decision={@data.decisions[incident.id]}
            scope={@scope}
          />
        </ul>
      <% else %>
        <.ix_empty
          title={dgettext("intelligence", "No active incidents")}
          body={dgettext("intelligence", "There are currently no notable issue clusters in the apps you can access.")}
        />
      <% end %>
      <div :if={@data.resolved != []} class="ixCardFoot">
        <.disclosure
          summary={dgettext("intelligence", "Resolved incidents")}
          meta={f_int(length(@data.resolved), @scope.locale)}
          class="plain"
        >
          <ul class="ixRows">
            <li :for={incident <- @data.resolved} class="ixRow">
              <div class="ixRowMain">
                <div class="ixRowTitle">
                  <.link navigate={"/intelligence/incidents/#{incident.id}"}>{incident.title}</.link>
                </div>
                <div class="ixRowMeta">
                  <span>{@scope.names[incident.app_id] || incident.app_id}</span>
                  <span>{dgettext("intelligence", "%{count} reviews", count: incident.review_count)}</span>
                  <span :if={incident.resolved_at}>
                    {dgettext("intelligence", "resolved")} {Format.date(incident.resolved_at, @scope.locale)}
                  </span>
                </div>
              </div>
              <div class="ixRowSide">
                <.pill tone="good">{issue_status_label("resolved", @scope.locale)}</.pill>
              </div>
            </li>
          </ul>
        </.disclosure>
      </div>
    </section>

    <section class="ixCard flush" aria-labelledby="known-issues">
      <.section_head
        id="known-issues"
        title={dgettext("intelligence", "Known issues")}
        count={length(@data.active_known)}
        description={dgettext("intelligence", "Confirmed issues are used as facts in AI response drafts.")}
      />
      <div :if={@scope.is_admin && @scope.app_rows != []} class="ixCardPad">
        <.disclosure>
          <:summary_slot>
            <span aria-hidden="true">＋</span> {dgettext("intelligence", "Create known issue")}
          </:summary_slot>
          <form class="ixFormGrid" phx-submit="intel">
            <input type="hidden" name="endpoint" value="intelligence" />
            <input type="hidden" name="action" value="known_issue_create" />
            <label>
              App<select name="appId" required>
                <option :for={app <- @scope.app_rows} value={app.id}>{app.name}</option>
              </select>
            </label>
            <.known_issue_fields issue={nil} locale={@scope.locale} />
            <div class="spanAll">
              <button class="button">{dgettext("intelligence", "Create known issue")}</button>
            </div>
          </form>
        </.disclosure>
      </div>
      <%= if @data.known_count > 0 do %>
        <ul class="ixRows">
          <li :for={issue <- @data.active_known ++ @data.fixed_known} class="ixRow">
            <div class="ixRowMain">
              <div class="ixRowTitle">
                <.pill tone={severity_tone(issue.severity)}>{UILabels.severity_label(issue.severity, @scope.locale)}</.pill>
                <span>{issue.title}</span>
              </div>
              <div class="ixRowMeta">
                <span>{@scope.names[issue.app_id] || issue.app_id}</span>
                <span :if={issue.affected_versions}>
                  {dgettext("intelligence", "Affected")}: {issue.affected_versions}
                </span>
                <span :if={issue.fixed_version}>{dgettext("intelligence", "Fixed in")} {issue.fixed_version}</span>
                <span>{dgettext("intelligence", "updated")} {Format.relative(issue.updated_at, @scope.locale)}</span>
              </div>
              <p :if={!@scope.is_admin && issue.description} class="ixRowText">{issue.description}</p>
            </div>
            <div class="ixRowSide">
              <.pill tone={issue_status_tone(issue.status)}>{issue_status_label(issue.status, @scope.locale)}</.pill>
              <a
                :if={MetriOwlWeb.Format.external_href(issue.github_issue_url)}
                class="button ghost sm"
                href={MetriOwlWeb.Format.external_href(issue.github_issue_url)}
                target="_blank"
                rel="noreferrer"
              >
                {github_issue_label(issue, Map.get(@scope.github_repos, issue.app_id))}
              </a>
            </div>
            <.disclosure :if={@scope.is_admin} class="plain" summary={dgettext("intelligence", "Edit")}>
              <form class="ixFormGrid" phx-submit="intel">
                <input type="hidden" name="endpoint" value="intelligence" />
                <input type="hidden" name="action" value="known_issue_update" />
                <input type="hidden" name="knownIssueId" value={issue.id} />
                <.known_issue_fields issue={issue} locale={@scope.locale} />
                <.github_repo_select
                  :if={!issue.github_issue_url}
                  repos={Map.get(@scope.github_repos, issue.app_id, [])}
                />
                <div class="spanAll ixActions">
                  <button class="button">{dgettext("intelligence", "Save")}</button>
                  <button
                    :if={!issue.github_issue_url}
                    class="button secondary sm"
                    name="action"
                    value="known_issue_github"
                  >
                    {dgettext("intelligence", "Create GitHub issue")}
                  </button>
                </div>
              </form>
            </.disclosure>
          </li>
        </ul>
      <% else %>
        <.ix_empty
          title={dgettext("intelligence", "No known issues yet")}
          body={
            if @scope.is_admin,
              do:
                dgettext(
                  "intelligence",
                  "Create a known issue or promote an incident – AI drafts will then take it into account."
                ),
              else: dgettext("intelligence", "Administrators can record confirmed issues here.")
          }
        />
      <% end %>
    </section>

    <.section
      :if={@scope.is_admin}
      id="evidence-packs"
      class="ixSection"
      title={dgettext("intelligence", "Evidence packs")}
      description={
        dgettext(
          "intelligence",
          "Bundled evidence for incidents, patterns and releases – to hand over to product and engineering."
        )
      }
    >
      <:status>
        <.status_pill tone="neutral" dot={false}>{f_int(length(@data.packs), @scope.locale)}</.status_pill>
      </:status>
      <%= if @data.packs != [] do %>
        <ul class="ixRows">
          <li :for={p <- @data.packs} class="ixRow">
            <div class="ixRowMain">
              <div class="ixRowTitle">{p.title}</div>
              <div class="ixRowMeta">
                <span>{MetriOwlWeb.AuditLabels.entity_label(p.entity_type, @scope.locale)}</span>
                <span>{p.app_name || dgettext("intelligence", "All apps")}</span>
                <span>{Format.date_time(p.created_at, @scope.locale)}</span>
              </div>
            </div>
          </li>
        </ul>
        <div class="ixTableFoot">
          {dgettext("intelligence", "Create share links for evidence packs in the ")}<.link navigate="/intelligence/analyst#analyst-tools">Analyst</.link>.
        </div>
      <% else %>
        <.ix_empty
          compact
          title={dgettext("intelligence", "No evidence packs yet")}
          body={
            dgettext(
              "intelligence",
              "Create them from an incident's ⋯ menu, on cross-app patterns or in the release evidence."
            )
          }
        />
      <% end %>
    </.section>
    """
  end

  attr :incident, :map, required: true
  attr :intel, :map, default: nil
  attr :decision, :any, default: nil
  attr :scope, :map, required: true

  defp incident_row(assigns) do
    %{incident: incident, intel: intel, scope: scope} = assigns
    locale = scope.locale
    steps = if intel, do: IntelI18n.value(parse_json(intel.suggested_actions_json), locale), else: []

    hypothesis =
      if intel && intel.root_cause_hypothesis, do: IntelI18n.text(intel.root_cause_hypothesis, locale), else: ""

    summary = if incident.summary, do: IntelI18n.text(incident.summary, locale), else: ""
    confidence = (intel && intel.confidence_score) || 0

    assigns =
      assign(assigns,
        steps: if(is_list(steps), do: steps, else: []),
        hypothesis: hypothesis,
        summary: summary,
        confidence: confidence,
        version_in_title: incident.app_version && String.contains?(incident.title, incident.app_version),
        show_details:
          steps != [] or (hypothesis != "" and summary != "") or assigns.decision != nil or scope.is_admin or
            incident.known_issue_id != nil or incident.github_issue_url != nil
      )

    ~H"""
    <li class="ixRow" id={"incident-#{@incident.id}"}>
      <div class="ixRowMain">
        <div class="ixRowTitle">
          <.pill tone={severity_tone(@incident.severity)}>
            {UILabels.severity_label(@incident.severity, @scope.locale)}
          </.pill>
          <.link navigate={"/intelligence/incidents/#{@incident.id}"}>{@incident.title}</.link>
          <.pill :if={@intel && @intel.regression_of_known_issue_id} tone="warn">
            {dgettext("intelligence", "Possible regression")}
          </.pill>
        </div>
        <div class="ixRowMeta">
          <span>{@scope.names[@incident.app_id] || @incident.app_id}</span>
          <span :if={@incident.app_version && !@version_in_title}>
            {dgettext("intelligence", "Version")} {@incident.app_version}
          </span>
          <span>{dgettext("intelligence", "%{count} reviews", count: @incident.review_count)}</span>
          <span>
            {dgettext("intelligence", "detected")}
            <time datetime={iso(@incident.created_at)}>{Format.relative(@incident.created_at, @scope.locale)}</time>{if @intel &&
                                                                                                                          @intel.time_to_signal_minutes !=
                                                                                                                            nil,
                                                                                                                        do:
                                                                                                                          dgettext(
                                                                                                                            "intelligence",
                                                                                                                            " (after %{duration})",
                                                                                                                            duration:
                                                                                                                              Format.minutes(
                                                                                                                                @intel.time_to_signal_minutes,
                                                                                                                                @scope.locale
                                                                                                                              )
                                                                                                                          )}
          </span>
          <span :if={@intel && @intel.canary_score && @intel.canary_score > 0}>
            {dgettext("intelligence", "Early signal")} {f_int(@intel.canary_score, @scope.locale)}/100
          </span>
        </div>
        <p :if={@hypothesis != "" || @summary != ""} class="ixRowText">
          <%= if @hypothesis != "" do %>
            <strong>{dgettext("intelligence", "Suspected cause:")}</strong> {@hypothesis}
          <% else %>
            {@summary}
          <% end %>
        </p>
      </div>
      <div class="ixRowSide">
        <.pill tone={issue_status_tone(@incident.status)}>{issue_status_label(@incident.status, @scope.locale)}</.pill>
        <span
          :if={@intel}
          class={"ixScore #{cond do
            @confidence >= 70 -> "good"
            @confidence >= 40 -> "warn"
            true -> ""
          end}"}
          role="img"
          aria-label={dgettext("intelligence", "Hypothesis confidence %{value} of 100", value: @confidence)}
          title={dgettext("intelligence", "Hypothesis confidence")}
        >
          {f_int(@confidence, @scope.locale)}
        </span>
        <.link class="button secondary sm" navigate={"/intelligence/incidents/#{@incident.id}"}>
          {dgettext("intelligence", "Investigate")}
        </.link>
        <details :if={@scope.is_admin} class="menu">
          <summary
            class="button secondary sm icon"
            aria-label={dgettext("intelligence", "More actions for %{title}", title: @incident.title)}
          >
            ⋯
          </summary>
          <div class="menuPanel">
            <.action_form
              :if={@incident.status == "open"}
              action="incident_monitor"
              id={@incident.id}
              class="menuItem"
              label={dgettext("intelligence", "Monitor")}
            />
            <.action_form
              :if={!@incident.known_issue_id}
              action="incident_promote"
              id={@incident.id}
              class="menuItem"
              label={dgettext("intelligence", "Promote to known issue")}
            />
            <.github_issue_actions
              :if={!@incident.github_issue_number}
              action="incident_github"
              id={@incident.id}
              class="menuItem"
              repos={Map.get(@scope.github_repos, @incident.app_id, [])}
            />
            <.evidence_pack_button entity_type="incident" entity_id={@incident.id} menu />
            <div class="menuDivider"></div>
            <.action_form
              action="incident_resolve"
              id={@incident.id}
              class="menuItem"
              label={dgettext("intelligence", "Mark resolved")}
            />
          </div>
        </details>
      </div>
      <.disclosure
        :if={@show_details}
        class="plain"
        summary={dgettext("intelligence", "Suggested steps & decision")}
        meta={
          cond do
            @decision -> UILabels.decision_label(@decision.decision, @scope.locale)
            @steps != [] -> f_int(length(@steps), @scope.locale)
            true -> nil
          end
        }
      >
        <p :if={@hypothesis != "" && @summary != ""} class="ixRowText">{@summary}</p>
        <div :if={@steps != []}>
          <h3 class="ixMiniHead">{dgettext("intelligence", "Suggested steps")}</h3>
          <ol class="ixSteps">
            <li :for={s <- @steps}>{s}</li>
          </ol>
        </div>
        <div :if={@incident.known_issue_id || @incident.github_issue_url} class="ixChips">
          <a :if={@incident.known_issue_id} class="badge" href="#known-issues">{dgettext("intelligence", "Known issue")}</a>
          <a
            :if={MetriOwlWeb.Format.external_href(@incident.github_issue_url)}
            class="badge"
            href={MetriOwlWeb.Format.external_href(@incident.github_issue_url)}
            target="_blank"
            rel="noreferrer"
          >
            {github_issue_label(@incident, Map.get(@scope.github_repos, @incident.app_id))}
          </a>
        </div>
        <p :if={@decision} class="ixRowText">
          <strong>{dgettext("intelligence", "Latest decision:")}</strong>
          {UILabels.decision_label(@decision.decision, @scope.locale)}{if @decision.rationale,
            do: " – #{@decision.rationale}"}
          <span class="ixMuted">({Format.relative(@decision.updated_at, @scope.locale)})</span>
        </p>
        <.decision_form
          :if={@scope.is_admin}
          entity_type="incident"
          entity_id={@incident.id}
          current={@decision && @decision.decision}
          locale={@scope.locale}
        />
      </.disclosure>
    </li>
    """
  end

  attr :issue, :any, default: nil
  attr :locale, :string, required: true

  defp known_issue_fields(assigns) do
    assigns = assign(assigns, :i, if(assigns.issue, do: Map.from_struct(assigns.issue), else: %{}))

    ~H"""
    <label class="span2">
      {dgettext("intelligence", "Title")}<input
        name="title"
        value={@i[:title]}
        required
        placeholder={if @issue, do: nil, else: dgettext("intelligence", "e.g. Login fails after update")}
      />
    </label>
    <label>
      {dgettext("intelligence", "Status")}
      <select name="status">
        <option
          :for={s <- ~w(investigating in_progress fixed)}
          value={s}
          selected={s == (@i[:status] || "investigating")}
        >
          {issue_status_label(s, @locale)}
        </option>
      </select>
    </label>
    <label>
      {dgettext("intelligence", "Severity")}
      <select name="severity">
        <option :for={s <- ~w(info warning critical)} value={s} selected={s == (@i[:severity] || "warning")}>
          {UILabels.severity_label(s, @locale)}
        </option>
      </select>
    </label>
    <label>
      {dgettext("intelligence", "Affected versions")}<input
        name="affectedVersions"
        value={@i[:affected_versions] || ""}
        placeholder="3.2.0–3.2.1"
      />
    </label>
    <label>
      {dgettext("intelligence", "Fixed in version")}<input
        name="fixedVersion"
        value={@i[:fixed_version] || ""}
        placeholder="3.2.2"
      />
    </label>
    <label class="spanAll">
      {dgettext("intelligence", "Facts / description")}<textarea
        name="description"
        placeholder={dgettext("intelligence", "Only confirmed facts that should be considered when drafting responses.")}
      >{@i[:description] || ""}</textarea>
    </label>
    <label class="spanAll">
      {dgettext("intelligence", "AI response guidance")}<textarea
        name="responseGuidance"
        placeholder={
          dgettext(
            "intelligence",
            "e.g. Acknowledge the issue, provide support link, do not promise a release date."
          )
        }
      >{@i[:response_guidance] || ""}</textarea>
    </label>
    <label class="spanAll">
      {dgettext("intelligence", "Text for app users (in-app support)")}<textarea
        name="publicText"
        maxlength="2000"
        placeholder={
          dgettext(
            "intelligence",
            "Sent to users who write about this problem from inside the app. Public: no internal details."
          )
        }
      >{@i[:public_text] || ""}</textarea>
    </label>
    <label class="spanAll">
      {dgettext("intelligence", "Closing text for app users (in-app support)")}<textarea
        name="resolvedText"
        maxlength="2000"
        placeholder={dgettext("intelligence", "Sent when the problem is fixed. Leave empty for a standard text.")}
      >{@i[:resolved_text] || ""}</textarea>
    </label>
    """
  end

  # ===============================================================================================================
  # Releases
  # ===============================================================================================================

  attr :scope, :map, required: true
  attr :data, :map, required: true

  def releases_tab(assigns) do
    ~H"""
    <div :if={@data.gates_open != []} class="ixCallout" role="status">
      <.pill tone={if Enum.any?(@data.gates_open, &(&1.state == "hold")), do: "bad", else: "warn"}>
        {dgettext("intelligence", "Rollout")}
      </.pill>
      <div>
        <strong>
          {dgettext("intelligence", "%{count} rollout signals need a decision", count: length(@data.gates_open))}
        </strong>
        <p>
          {@data.gates_open |> Enum.take(3) |> Enum.map_join(" · ", &"#{&1.app_name} · #{&1.app_version}")}
          <.link patch="/intelligence?tab=status#release-signals">
            {dgettext("intelligence", "Go to rollout signals")}
          </.link>
        </p>
      </div>
    </div>

    <.section
      id="release-health"
      open
      class="ixSection"
      title={dgettext("intelligence", "Release health")}
      description={dgettext("intelligence", "Compares each app version with its predecessor using mapped reviews.")}
    >
      <:status>
        <.count_pill
          n={length(@data.alerts)}
          tone={if Enum.any?(@data.alerts, &(&1.signal == "critical")), do: "bad", else: "warn"}
          text={
            if @data.alerts != [],
              do: dgettext("intelligence", "%{count} flagged", count: length(@data.alerts)),
              else: dgettext("intelligence", "%{count} versions", count: length(@data.health))
          }
        />
      </:status>
      <div :if={@data.app_signals != []} class="ixRowMeta noDots ixHeatLegend">
        <span :for={%{app: app, rows: rows} <- @data.app_signals}>
          {app.name}<.heat_strip
            label={
              dgettext("intelligence", "%{app}: signal per version, oldest first", app: app.name) <>
                ": " <>
                Enum.map_join(rows, ", ", &"#{&1.version} #{UILabels.severity_label(&1.signal, @scope.locale)}")
            }
            cells={
              Enum.map(rows, fn r ->
                %{
                  tone: severity_tone(r.signal),
                  title:
                    "#{r.version}#{if r.platform, do: " · #{Format.platform_label(r.platform)}", else: ""}: #{UILabels.severity_label(r.signal, @scope.locale)}"
                }
              end)
            }
          />
        </span>
      </div>
      <%= cond do %>
        <% @data.health == [] -> %>
          <.ix_empty
            title={dgettext("intelligence", "No version data yet")}
            body={dgettext("intelligence", "Once reviews are mapped to app versions, the comparison appears here.")}
          />
        <% @data.alerts != [] -> %>
          <.release_table rows={@data.alerts} scope={@scope} caption={dgettext("intelligence", "Flagged versions")} />
        <% true -> %>
          <div class="ixAttentionAllClear">
            <.pill tone="good">{dgettext("intelligence", "Stable")}</.pill>{dgettext(
              "intelligence",
              "No version shows a notable deterioration."
            )}
          </div>
      <% end %>
      <div :if={@data.stable != []} class="ixCardFoot">
        <.disclosure
          class="plain"
          summary={dgettext("intelligence", "Show stable versions")}
          meta={f_int(length(@data.stable), @scope.locale)}
        >
          <.release_table rows={@data.stable} scope={@scope} caption={dgettext("intelligence", "Stable versions")} />
        </.disclosure>
      </div>
    </.section>

    <.section
      id="early-signals"
      class="ixSection"
      title={dgettext("intelligence", "Early release warnings")}
      description={
        dgettext(
          "intelligence",
          "Scores the first 10/25/50 reviews of a new version – an early signal of 50 or more is a warning."
        )
      }
    >
      <:status>
        <.count_pill
          n={length(@data.early_warnings)}
          tone="warn"
          text={
            if @data.early_warnings != [],
              do: dgettext("intelligence", "%{count} warnings", count: length(@data.early_warnings)),
              else: dgettext("intelligence", "No warning")
          }
        />
      </:status>
      <%= if @data.canaries != [] do %>
        <div class="ixTableWrap tableWrap">
          <table class="ixTable">
            <caption class="ixSrOnly">{dgettext("intelligence", "Early release warnings")}</caption>
            <thead>
              <tr>
                <th scope="col">{dgettext("intelligence", "Version")}</th>
                <th scope="col" class="num">Reviews</th>
                <th scope="col" class="num">Ø ★</th>
                <th scope="col" class="num">1–2★</th>
                <th scope="col" class="num">{dgettext("intelligence", "Early signal")}</th>
              </tr>
            </thead>
            <tbody>
              <tr :for={row <- Enum.take(@data.canaries, 12)}>
                <th scope="row">
                  {row.app_name} · {row.version}<small>{dgettext("intelligence", "first %{count} reviews", count: row.stage)}</small>
                </th>
                <td class="num">{f_int(row.count, @scope.locale)}</td>
                <td class="num">{Format.rating(row.average_rating, @scope.locale)}</td>
                <td class="num">{Format.pct(row.low_rating_share, @scope.locale)}</td>
                <td class="num">
                  <span class={score_class(score_tone(row.canary_score))}>{f_int(row.canary_score, @scope.locale)}</span>
                </td>
              </tr>
            </tbody>
          </table>
        </div>
      <% else %>
        <.ix_empty
          compact
          title={dgettext("intelligence", "No new versions yet")}
          body={dgettext("intelligence", "Early signals are calculated for the first reviews of new app versions.")}
        />
      <% end %>
    </.section>

    <.section
      id="release-evidence"
      class="ixSection"
      title={dgettext("intelligence", "Release evidence")}
      description={dgettext("intelligence", "Bundles reviews, incidents, feature requests and known issues per version.")}
    >
      <:status>
        <.status_pill tone="neutral" dot={false}>
          {dgettext("intelligence", "%{count} versions", count: length(@data.evidence))}
        </.status_pill>
      </:status>
      <%= if @data.evidence != [] do %>
        <div class="ixTableWrap tableWrap">
          <table class="ixTable wide">
            <caption class="ixSrOnly">{dgettext("intelligence", "Release evidence")}</caption>
            <thead>
              <tr>
                <th scope="col">{dgettext("intelligence", "Version")}</th>
                <th scope="col" class="num">Reviews</th>
                <th scope="col" class="num">Incidents</th>
                <th scope="col" class="num">{dgettext("intelligence", "Feature requests")}</th>
                <th scope="col" class="num">{dgettext("intelligence", "Known issues")}</th>
                <th :if={@scope.is_admin} scope="col">
                  <span class="ixSrOnly">{dgettext("intelligence", "Action")}</span>
                </th>
              </tr>
            </thead>
            <tbody>
              <tr :for={row <- @data.evidence}>
                <% ev = parse_json(row.evidence_json, %{}) %>
                <th scope="row">
                  {row.app_name} · {row.version}<small :if={row.platform}>{Format.platform_label(row.platform)}</small>
                </th>
                <td class="num">{f_int(ev["reviewCount"] || 0, @scope.locale)}</td>
                <td class="num">{f_int(length(ev["incidents"] || []), @scope.locale)}</td>
                <td class="num">{f_int(length(ev["featureRequests"] || []), @scope.locale)}</td>
                <td class="num">{f_int(length(ev["knownIssues"] || []), @scope.locale)}</td>
                <td :if={@scope.is_admin} class="ixCellEnd">
                  <.evidence_pack_button
                    entity_type="release"
                    entity_id={"#{row.app_id || ""}|#{row.version}|#{row.platform || ""}"}
                  />
                </td>
              </tr>
            </tbody>
          </table>
        </div>
      <% else %>
        <.ix_empty
          compact
          title={dgettext("intelligence", "No release evidence calculated yet")}
          body={dgettext("intelligence", "It is created during the next analysis run.")}
        />
      <% end %>
    </.section>

    <.section
      id="review-changes"
      class="ixSection"
      title={dgettext("intelligence", "Edited reviews")}
      description={dgettext("intelligence", "Reviews customers edited after import – often after a fix or a response.")}
    >
      <:status>
        <.status_pill tone={if @data.improved > 0, do: "good", else: "neutral"} dot={@data.improved > 0}>
          {dgettext("intelligence", "%{count} edited · %{improved} improved",
            count: length(@data.revisions),
            improved: @data.improved
          )}
        </.status_pill>
      </:status>
      <%= if @data.revisions != [] do %>
        <ul class="ixRows">
          <li :for={revision <- Enum.take(@data.revisions, 12)} class="ixRow">
            <% fields = parse_json(revision.changed_fields, [])
            delta = revision.new_rating - revision.previous_rating %>
            <div class="ixRowMain">
              <div class="ixRowTitle">
                <.link navigate={"/reviews/#{revision.review_id}"}>
                  {revision.previous_rating}★ → {revision.new_rating}★
                </.link>
                <.delta value={delta} text={Format.signed(delta, @scope.locale, 0)} />
              </div>
              <div class="ixRowMeta">
                <span>{revision.app_name}</span>
                <time datetime={iso(revision.detected_at)}>{Format.relative(revision.detected_at, @scope.locale)}</time>
                <span :if={is_list(fields) && fields != []}>{Enum.map_join(fields, ", ", &UILabels.humanize/1)}</span>
              </div>
              <p class="ixRowText ixClamp2">
                {revision.new_title || revision.new_body || dgettext("intelligence", "Review without text")}
              </p>
            </div>
          </li>
        </ul>
      <% else %>
        <.ix_empty
          compact
          title={dgettext("intelligence", "No edited reviews")}
          body={dgettext("intelligence", "When a customer edits a review, the change appears here.")}
        />
      <% end %>
    </.section>
    """
  end

  attr :n, :integer, required: true
  attr :tone, :string, required: true
  attr :text, :string, required: true

  defp count_pill(assigns) do
    ~H"""
    <.status_pill tone={if @n > 0, do: @tone, else: "neutral"} dot={@n > 0}>{@text}</.status_pill>
    """
  end

  attr :rows, :list, required: true
  attr :scope, :map, required: true
  attr :caption, :string, required: true

  defp release_table(assigns) do
    ~H"""
    <div class="ixTableWrap tableWrap">
      <table class="ixTable">
        <caption class="ixSrOnly">{@caption}</caption>
        <thead>
          <tr>
            <th scope="col">{dgettext("intelligence", "App / version")}</th>
            <th scope="col">{dgettext("intelligence", "Signal")}</th>
            <th scope="col" class="num">Reviews</th>
            <th scope="col" class="num">Ø ★</th>
            <th scope="col" class="num">1–2★</th>
            <th scope="col" class="num">{dgettext("intelligence", "Avg. vs previous")}</th>
          </tr>
        </thead>
        <tbody>
          <tr :for={row <- @rows}>
            <th scope="row">
              {@scope.names[row.app_id] || row.app_id}<small>{row.version}{if row.platform,
                do: " · #{Format.platform_label(row.platform)}"}</small>
            </th>
            <td>
              <.pill tone={severity_tone(row.signal)}>{UILabels.severity_label(row.signal, @scope.locale)}</.pill>
            </td>
            <td class="num">{f_int(row.count, @scope.locale)}</td>
            <td class="num">{Format.rating(row.average_rating, @scope.locale)}</td>
            <td class="num">{Format.pct(row.low_rating_share, @scope.locale)}</td>
            <td class="num">
              <%= if row.previous_version do %>
                <.delta value={row.average_delta} text={Format.signed(row.average_delta, @scope.locale)} /><small>{dgettext(
                  "intelligence",
                  "vs"
                )} {row.previous_version}</small>
              <% else %>
                <span class="ixMuted">—</span>
              <% end %>
            </td>
          </tr>
        </tbody>
      </table>
    </div>
    """
  end

  # ===============================================================================================================
  # Signals
  # ===============================================================================================================

  defp gap_label(value, _locale) do
    case String.split(to_string(value), ":") do
      [subject, "expected" | _] -> dgettext("intelligence", "Expected: %{subject}", subject: subject)
      [subject, "unsupported" | _] -> dgettext("intelligence", "Not supported: %{subject}", subject: subject)
      [subject, "claimed" | _] -> dgettext("intelligence", "Store claim: %{subject}", subject: subject)
      _ -> UILabels.humanize(value)
    end
  end

  attr :scope, :map, required: true
  attr :data, :map, required: true

  def signals_tab(assigns) do
    churn_count = Enum.count(assigns.data.gaps, &(&1.churn_risk >= 50))
    max_phrase = assigns.data.phrases |> Enum.map(& &1.count) |> Enum.max(fn -> 1 end) |> max(1)
    assigns = assign(assigns, churn_count: churn_count, max_phrase: max_phrase)

    ~H"""
    <.section
      id="expectation-gaps"
      open
      class="ixSection"
      title={dgettext("intelligence", "Expectation gaps & churn risk")}
      description={
        dgettext(
          "intelligence",
          "Reviews where the app falls short of what customers expected – or that mention cancelling or billing."
        )
      }
    >
      <:status>
        <.count_pill
          n={length(@data.gaps)}
          tone="warn"
          text={dgettext("intelligence", "%{count} reviews", count: f_int(length(@data.gaps), @scope.locale))}
        />
        <.status_pill :if={@churn_count > 0} tone="bad">
          {dgettext("intelligence", "%{count} churn risk", count: @churn_count)}
        </.status_pill>
      </:status>
      <%= if @data.gaps != [] do %>
        <ul class="ixRows">
          <li :for={row <- Enum.take(@data.gaps, 10)} class="ixRow">
            <div class="ixRowMain">
              <div class="ixRowTitle">
                <.link navigate={"/reviews/#{row.id}"}>{row.title || dgettext("intelligence", "Untitled")}</.link>
              </div>
              <div class="ixRowMeta"><span>{row.app_name}</span><span>{row.rating}★</span></div>
              <div class="ixChips ixChipsTight">
                <.pill :if={row.churn_risk >= 50} tone="bad">
                  {dgettext("intelligence", "Churn risk")} {f_int(row.churn_risk, @scope.locale)}
                </.pill>
                <.pill :if={row.billing_sensitive} tone="warn">{dgettext("intelligence", "Billing")}</.pill>
                <span
                  :for={x <- parse_json(row.expectation_gap_json) ++ parse_json(row.metadata_feedback_json)}
                  class="badge"
                >
                  {gap_label(x, @scope.locale)}
                </span>
              </div>
            </div>
            <div class="ixRowSide">
              <span
                class={score_class(score_tone(row.severity_score, 50, 70))}
                role="img"
                aria-label={dgettext("intelligence", "Severity %{value} of 100", value: row.severity_score)}
                title={dgettext("intelligence", "Severity")}
              >
                {f_int(row.severity_score, @scope.locale)}
              </span>
            </div>
          </li>
        </ul>
      <% else %>
        <.ix_empty
          compact
          title={dgettext("intelligence", "No notable expectation gaps")}
          body={
            if @scope.is_admin,
              do: dgettext("intelligence", "Maintain store claims and expected capabilities per app under Automation.")
          }
        >
          <:action :if={@scope.is_admin}>
            <.link class="button secondary sm" navigate="/intelligence/automation#guardrails">
              {dgettext("intelligence", "Maintain expectations")}
            </.link>
          </:action>
        </.ix_empty>
      <% end %>
    </.section>

    <.section
      id="sentiment-shift"
      class="ixSection"
      title={dgettext("intelligence", "Sentiment shift at the same rating")}
      description={
        dgettext("intelligence", "Reviews whose tone changed noticeably although the star rating stayed the same.")
      }
    >
      <:status>
        <.count_pill
          n={length(@data.shifts)}
          tone="warn"
          text={dgettext("intelligence", "%{count} reviews", count: f_int(length(@data.shifts), @scope.locale))}
        />
      </:status>
      <%= if @data.shifts != [] do %>
        <ul class="ixRows">
          <li :for={row <- Enum.take(@data.shifts, 10)} class="ixRow">
            <div class="ixRowMain">
              <div class="ixRowTitle">
                <.link navigate={"/reviews/#{row.id}/journey"}>{row.title || dgettext("intelligence", "Untitled")}</.link>
              </div>
              <div class="ixRowMeta">
                <span>{row.app_name}</span>
                <span>{row.rating}★</span>
                <span>{dgettext("intelligence", "Sentiment")} {Format.num(row.sentiment_score || 0, @scope.locale, 2)}</span>
                <span>{dgettext("intelligence", "Resolution")} {f_int(row.resolution_score, @scope.locale)}/100</span>
              </div>
            </div>
            <div class="ixRowSide">
              <.pill tone={if (row.sentiment_shift || 0) > 0, do: "good", else: "bad"}>
                {if (row.sentiment_shift || 0) > 0,
                  do: dgettext("intelligence", "better"),
                  else: dgettext("intelligence", "worse")} {Format.signed(row.sentiment_shift, @scope.locale)}
              </.pill>
            </div>
          </li>
        </ul>
      <% else %>
        <.ix_empty compact title={dgettext("intelligence", "No meaningful sentiment change")} />
      <% end %>
    </.section>

    <.section
      id="phrases"
      class="ixSection"
      title={dgettext("intelligence", "Rising customer phrases")}
      description={dgettext("intelligence", "Phrases that appeared more often in the latest period than before.")}
    >
      <:status>
        <.count_pill
          n={Enum.count(@data.phrases, &(&1.delta > 0))}
          tone="warn"
          text={
            dgettext("intelligence", "%{count} rising",
              count: f_int(Enum.count(@data.phrases, &(&1.delta > 0)), @scope.locale)
            )
          }
        />
      </:status>
      <%= if @data.phrases != [] do %>
        <div class="ixSectionPad">
          <ul class="ixBarList">
            <li :for={row <- Enum.take(@data.phrases, 12)} class="ixBarRow">
              <span class="ixBarLabel">„{row.phrase}“ <small class="ixMuted">· {row.app_name}</small></span>
              <span class="ixBarValue">
                <strong>{f_int(row.count, @scope.locale)}</strong>
                <span class={if row.delta > 0, do: "ixDeltaBad", else: "ixMuted"}>
                  ({if row.delta >= 0, do: "+"}{f_int(row.delta, @scope.locale)})
                </span>
              </span>
              <.meter
                value={row.count}
                max={@max_phrase}
                tone={if row.delta > 0, do: "warn", else: "accent"}
                label={
                  dgettext("intelligence", "“%{phrase}”: %{count} times, %{delta} vs before",
                    phrase: row.phrase,
                    count: row.count,
                    delta: "#{if row.delta >= 0, do: "+"}#{row.delta}"
                  )
                }
              />
            </li>
          </ul>
        </div>
      <% else %>
        <.ix_empty compact title={dgettext("intelligence", "No notable phrases")} />
      <% end %>
    </.section>

    <.section
      id="repeated"
      class="ixSection"
      title={dgettext("intelligence", "Repeated complaints")}
      description={dgettext("intelligence", "Near-identical reviews – a hint at a widespread problem or a campaign.")}
    >
      <:status>
        <.count_pill
          n={length(@data.duplicates)}
          tone="warn"
          text={dgettext("intelligence", "%{count} groups", count: f_int(length(@data.duplicates), @scope.locale))}
        />
      </:status>
      <%= if @data.duplicates != [] do %>
        <ul class="ixRows">
          <li :for={row <- Enum.take(@data.duplicates, 10)} class="ixRow">
            <div class="ixRowMain">
              <p class="ixRowText ixClamp2 ixNoMargin">{row.sample || ""}</p>
              <div class="ixRowMeta"><span>{row.app_name}</span></div>
            </div>
            <div class="ixRowSide">
              <.pill tone="warn">{f_int(row.count, @scope.locale)}×</.pill>
            </div>
          </li>
        </ul>
      <% else %>
        <.ix_empty compact title={dgettext("intelligence", "No repeated complaints")} />
      <% end %>
    </.section>

    <.section
      id="patterns"
      class="ixSection"
      title={dgettext("intelligence", "Cross-app patterns")}
      description={dgettext("intelligence", "Topics showing up in several apps at the same time.")}
    >
      <:status>
        <.count_pill
          n={length(@data.cross_app)}
          tone="warn"
          text={dgettext("intelligence", "%{count} patterns", count: f_int(length(@data.cross_app), @scope.locale))}
        />
      </:status>
      <%= if @data.cross_app != [] do %>
        <ul class="ixRows">
          <li :for={row <- @data.cross_app} class="ixRow">
            <div class="ixRowMain">
              <div class="ixRowTitle">{IntelI18n.text(row.title, @scope.locale)}</div>
              <p :if={row.summary} class="ixRowText">{IntelI18n.text(row.summary, @scope.locale)}</p>
            </div>
            <div class="ixRowSide">
              <.confidence value={row.confidence_score} scope={@scope} />
              <.evidence_pack_button :if={@scope.is_admin} entity_type="cross_app_signal" entity_id={row.id} />
            </div>
          </li>
        </ul>
      <% else %>
        <.ix_empty compact title={dgettext("intelligence", "No cross-app patterns")} />
      <% end %>
    </.section>

    <.section
      id="watchlist"
      class="ixSection"
      title={dgettext("intelligence", "Watchlist alerts")}
      description={dgettext("intelligence", "Hits from the watchlists for upcoming releases.")}
    >
      <:status>
        <.count_pill
          n={length(@data.watch_hits)}
          tone="warn"
          text={dgettext("intelligence", "%{count} alerts", count: f_int(length(@data.watch_hits), @scope.locale))}
        />
      </:status>
      <%= if @data.watch_hits != [] do %>
        <ul class="ixRows">
          <li :for={row <- @data.watch_hits} class="ixRow">
            <div class="ixRowMain">
              <div class="ixRowTitle">{IntelI18n.text(row.title, @scope.locale)}</div>
              <p :if={row.summary} class="ixRowText">{IntelI18n.text(row.summary, @scope.locale)}</p>
            </div>
            <div class="ixRowSide"><.confidence value={row.confidence_score} tone="warn" scope={@scope} /></div>
          </li>
        </ul>
      <% else %>
        <.ix_empty
          compact
          title={dgettext("intelligence", "No active watchlist alerts")}
          body={
            if @data.watchlist_count > 0,
              do: dgettext("intelligence", "%{count} active watchlists – no hits so far.", count: @data.watchlist_count),
              else: dgettext("intelligence", "No watchlist created yet.")
          }
        >
          <:action :if={@scope.is_admin}>
            <.link class="button secondary sm" navigate="/intelligence/automation#watchlists">
              {dgettext("intelligence", "Manage watchlists")}
            </.link>
          </:action>
        </.ix_empty>
      <% end %>
    </.section>

    <.competitors :if={!@scope.restricted} scope={@scope} data={@data} />

    <.section
      id="coverage"
      class="ixSection"
      title={dgettext("intelligence", "Handling coverage by app")}
      description={
        dgettext(
          "intelligence",
          "How completely critical reviews, incidents, feature feedback and follow-ups are handled."
        )
      }
    >
      <:status>
        <%= if @data.coverage_avg == nil do %>
          <.status_pill tone="neutral" dot={false}>{dgettext("intelligence", "No data yet")}</.status_pill>
        <% else %>
          <.status_pill tone={
            cond do
              @data.coverage_avg < 50 -> "bad"
              @data.coverage_avg < 70 -> "warn"
              true -> "good"
            end
          }>
            {dgettext("intelligence", "avg. %{value}%", value: @data.coverage_avg)}
          </.status_pill>
        <% end %>
      </:status>
      <%= if @data.coverage != [] do %>
        <div class="ixSectionPad">
          <ul class="ixBarList">
            <li :for={row <- @data.coverage} class="ixBarRow">
              <span class="ixBarLabel"><strong>{row.app_name}</strong></span>
              <span class="ixBarValue"><strong>{f_int(row.score, @scope.locale)} %</strong></span>
              <.meter
                value={row.score}
                max={100}
                tone={
                  cond do
                    row.score < 50 -> "bad"
                    row.score < 70 -> "warn"
                    true -> "good"
                  end
                }
                label={dgettext("intelligence", "%{app}: coverage %{value}%", app: row.app_name, value: row.score)}
              />
              <span class="ixRowMeta ixBarMeta">
                <span>{dgettext("intelligence", "critical reviews answered")} {row.answered}/{row.total_critical}</span>
                <span>{dgettext("intelligence", "incidents handled")} {row.investigated}/{row.incidents}</span>
                <span>
                  {dgettext("intelligence", "feature feedback linked")} {row.feature_linked}/{row.feature_reviews}
                </span>
                <span>{dgettext("intelligence", "Follow-ups")} {row.campaigns}/{row.fixed_eligible}</span>
              </span>
            </li>
          </ul>
        </div>
      <% else %>
        <.ix_empty compact title={dgettext("intelligence", "No data yet")} />
      <% end %>
    </.section>

    <div class="ixCallout ixCalloutInfo">
      <div>
        <strong>{dgettext("intelligence", "Feedback from other sources")}</strong>
        <p>
          {dgettext(
            "intelligence",
            "Support tickets, beta feedback and website feedback are collected centrally under Customer feedback."
          )}
        </p>
      </div>
      <.link class="button secondary sm" navigate="/feedback">{dgettext("intelligence", "Open customer feedback")}</.link>
    </div>
    """
  end

  attr :value, :any, required: true
  attr :tone, :string, default: ""
  attr :scope, :map, required: true

  defp confidence(assigns) do
    ~H"""
    <span
      class={"ixScore#{if @tone != "", do: " #{@tone}"}"}
      role="img"
      aria-label={dgettext("intelligence", "Confidence %{value} of 100", value: @value)}
      title={dgettext("intelligence", "Confidence")}
    >
      {f_int(@value, @scope.locale)}
    </span>
    """
  end

  attr :scope, :map, required: true
  attr :data, :map, required: true

  defp competitors(assigns) do
    ~H"""
    <.section
      id="competitors"
      class="ixSection"
      title={dgettext("intelligence", "Competitor analysis")}
      description={dgettext("intelligence", "Reads public Apple reviews from selected competitors for analysis only.")}
    >
      <:status>
        <.status_pill tone={if @data.competitors != [], do: "good", else: "neutral"} dot={@data.competitors != []}>
          {if @data.competitors != [],
            do: dgettext("intelligence", "%{count} active", count: length(@data.competitors)),
            else: dgettext("intelligence", "Not set up")}
        </.status_pill>
      </:status>
      <div class="ixSectionPad ixDisclosureStack">
        <form :if={@scope.is_admin && @data.competitors != []} phx-submit="intel">
          <input type="hidden" name="endpoint" value="advanced" />
          <button class="button secondary sm" name="action" value="competitor_poll">
            {dgettext("intelligence", "Sync all")}
          </button>
        </form>
        <%= if @data.competitors != [] do %>
          <div class="ixGrid3">
            <div :for={c <- @data.competitors} class="ixKpi">
              <span class="ixKpiLabel">
                {c.name} <small class="ixMuted">· {String.upcase(c.country || "")}</small>
              </span>
              <div class="ixKpiValueRow">
                <span class="ixKpiValue">
                  {Format.rating(c.average_rating, @scope.locale)}<span class="ixKpiUnit">★</span>
                </span>
              </div>
              <div class="ixKpiFoot">
                {dgettext("intelligence", "%{count} reviews in 30 days · %{share} 1–2★",
                  count: f_int(c.reviews_30d, @scope.locale),
                  share: Format.pct(c.low_share, @scope.locale)
                )}{if c.last_polled_at,
                  do: " · #{dgettext("intelligence", "synced")} #{Format.relative(c.last_polled_at, @scope.locale)}"}
              </div>
              <div :if={c.top_phrases != []} class="ixChips">
                <span :for={p <- Enum.take(c.top_phrases, 6)} class="badge">
                  {p.phrase} · {f_int(p.count, @scope.locale)}
                </span>
              </div>
              <.disclosure :if={c.last_error} class="plain" summary={dgettext("intelligence", "Last sync error")}>
                <pre class="error">{c.last_error}</pre>
              </.disclosure>
              <div :if={@scope.is_admin} class="ixActions">
                <form phx-submit="intel">
                  <input type="hidden" name="endpoint" value="advanced" />
                  <input type="hidden" name="_id" value={c.id} />
                  <button class="button secondary sm" name="action" value="competitor_poll">
                    {dgettext("intelligence", "Sync")}
                  </button>
                </form>
                <form phx-submit="intel">
                  <input type="hidden" name="endpoint" value="advanced" />
                  <input type="hidden" name="_id" value={c.id} />
                  <input type="hidden" name="name" value={c.name} />
                  <input type="hidden" name="appleId" value={c.apple_id} />
                  <input type="hidden" name="country" value={c.country} />
                  <button class="button ghost sm" name="action" value="competitor_save">
                    {dgettext("intelligence", "Pause")}
                  </button>
                </form>
                <.competitor_delete id={c.id} name={c.name} />
              </div>
            </div>
          </div>
        <% else %>
          <.ix_empty
            compact
            title={dgettext("intelligence", "No active competitors yet")}
            body={
              if @scope.is_admin,
                do: dgettext("intelligence", "Add an Apple app ID to compare its public reviews."),
                else: dgettext("intelligence", "Administrators can add competitors for comparison.")
            }
          />
        <% end %>
        <.disclosure
          :if={@scope.is_admin && @data.paused != []}
          summary={dgettext("intelligence", "Paused competitors")}
          meta={f_int(length(@data.paused), @scope.locale)}
        >
          <ul class="ixRows">
            <li :for={c <- @data.paused} class="ixRow">
              <div class="ixRowMain">
                <div class="ixRowTitle">{c.name}</div>
                <div class="ixRowMeta">
                  <span>Apple-ID {c.apple_id}</span><span>{String.upcase(c.country || "")}</span>
                </div>
              </div>
              <div class="ixRowSide">
                <form phx-submit="intel">
                  <input type="hidden" name="endpoint" value="advanced" />
                  <input type="hidden" name="_id" value={c.id} />
                  <input type="hidden" name="name" value={c.name} />
                  <input type="hidden" name="appleId" value={c.apple_id} />
                  <input type="hidden" name="country" value={c.country} />
                  <input type="hidden" name="enabled" value="1" />
                  <button class="button secondary sm" name="action" value="competitor_save">
                    {dgettext("intelligence", "Re-enable")}
                  </button>
                </form>
                <.competitor_delete id={c.id} name={c.name} />
              </div>
            </li>
          </ul>
        </.disclosure>
        <.disclosure :if={@scope.is_admin}>
          <:summary_slot>
            <span aria-hidden="true">＋</span> {dgettext("intelligence", "Add competitor")}
          </:summary_slot>
          <form phx-submit="intel" class="ixFormGrid">
            <input type="hidden" name="endpoint" value="advanced" />
            <label>{dgettext("intelligence", "Name")}<input name="name" required /></label>
            <label>
              {dgettext("intelligence", "Apple app ID")}<input
                name="appleId"
                required
                inputmode="numeric"
                placeholder="1234567890"
              />
            </label>
            <label>
              {dgettext("intelligence", "Store country")}<input name="country" value="at" maxlength="2" />
            </label>
            <label class="checkRow">
              <input type="checkbox" name="enabled" value="1" checked /> {dgettext("intelligence", "Active")}
            </label>
            <div class="spanAll">
              <button class="button" name="action" value="competitor_save">{dgettext("intelligence", "Add")}</button>
            </div>
          </form>
        </.disclosure>
      </div>
    </.section>
    """
  end

  attr :id, :string, required: true
  attr :name, :string, required: true

  defp competitor_delete(assigns) do
    ~H"""
    <form phx-submit="intel">
      <input type="hidden" name="endpoint" value="advanced" />
      <input type="hidden" name="_id" value={@id} />
      <button
        class="button danger sm"
        name="action"
        value="competitor_delete"
        data-confirm={dgettext("intelligence", "Delete competitor “%{name}”?", name: @name)}
      >
        {dgettext("intelligence", "Delete")}
      </button>
    </form>
    """
  end

  # ===============================================================================================================
  # Status
  # ===============================================================================================================

  @abuse_states ~w(open acknowledged dismissed)

  defp gate_tone("hold"), do: "bad"
  defp gate_tone("warning"), do: "warn"
  defp gate_tone("acknowledged"), do: "neutral"
  defp gate_tone(_), do: "good"

  defp signal_label("duplicate_text_cluster"), do: dgettext("intelligence", "Duplicate texts")
  defp signal_label("rating_spike"), do: dgettext("intelligence", "Rating spike")
  defp signal_label("territory_concentration"), do: dgettext("intelligence", "Territory concentration")
  defp signal_label(type), do: UILabels.humanize(type)

  attr :scope, :map, required: true
  attr :data, :map, required: true

  def status_tab(assigns) do
    open_anomalies = Enum.filter(assigns.data.anomalies, &(&1.state == "open"))
    gates_open = Enum.filter(assigns.data.gates, &(&1.state in ["hold", "warning"]))

    assigns =
      assign(assigns,
        open_anomalies: open_anomalies,
        gates_open: gates_open,
        abuse_states: @abuse_states,
        sorted_anomalies: open_anomalies ++ Enum.reject(assigns.data.anomalies, &(&1.state == "open"))
      )

    ~H"""
    <.section
      id="service-status"
      open
      class="ixSection"
      title={dgettext("intelligence", "Service & store status")}
      description={
        dgettext(
          "intelligence",
          "Active incidents from the connected status sources – they are taken into account in response drafts."
        )
      }
    >
      <:status>
        <%= if @data.events != [] do %>
          <.status_pill tone="bad">
            {dgettext("intelligence", "%{count} incidents", count: length(@data.events))}
          </.status_pill>
        <% else %>
          <.status_pill tone={if @data.sources != [], do: "good", else: "neutral"}>
            {if @data.sources != [],
              do: dgettext("intelligence", "Operational"),
              else: dgettext("intelligence", "Not connected")}
          </.status_pill>
        <% end %>
      </:status>
      <div :if={@data.sources != []} class="ixSectionPad ixActions">
        <.run_form :if={@scope.is_admin} action="status_sync" label={dgettext("intelligence", "Check now")} />
        <span class="ixMuted ixSmall">
          {dgettext("intelligence", "%{count} status sources", count: length(@data.sources))}
        </span>
      </div>
      <%= cond do %>
        <% @data.events != [] -> %>
          <ul class="ixRows">
            <li :for={e <- @data.events} class="ixRow">
              <div class="ixRowMain">
                <div class="ixRowTitle">
                  <.pill tone="bad">{UILabels.workflow_state_label(e.state, @scope.locale)}</.pill>{e.title}
                </div>
                <div class="ixRowMeta">
                  <span>{e.integration_name}</span>
                  <span :if={e.started_at}>
                    {dgettext("intelligence", "since")} {Format.relative(e.started_at, @scope.locale)}
                  </span>
                  <a
                    :if={MetriOwlWeb.Format.external_href(e.source_url)}
                    href={MetriOwlWeb.Format.external_href(e.source_url)}
                    target="_blank"
                    rel="noreferrer"
                  >
                    {dgettext("intelligence", "Status page")}
                  </a>
                </div>
              </div>
            </li>
          </ul>
        <% @data.sources != [] -> %>
          <div class="ixAttentionAllClear">
            <.pill tone="good">{dgettext("intelligence", "Operational")}</.pill>{dgettext(
              "intelligence",
              "No active incident is known from the configured sources."
            )}
          </div>
        <% true -> %>
          <.ix_empty
            compact
            title={dgettext("intelligence", "No status source connected")}
            body={
              dgettext(
                "intelligence",
                "With a status source (e.g. Statuspage.io, Apple or Google) MetriOwl detects outages and takes them into account in responses."
              )
            }
          >
            <:action :if={@scope.is_admin}>
              <.link class="button secondary sm" navigate="/settings">
                {dgettext("intelligence", "Connect status source")}
              </.link>
            </:action>
          </.ix_empty>
      <% end %>
    </.section>

    <.section
      id="release-signals"
      open={@gates_open != []}
      class="ixSection"
      title={dgettext("intelligence", "Rollout signals")}
      description={
        dgettext(
          "intelligence",
          "Supports decisions for staged rollouts. MetriOwl does not change the store rollout itself."
        )
      }
    >
      <:status>
        <%= if @gates_open != [] do %>
          <.status_pill tone={if Enum.any?(@data.gates, &(&1.state == "hold")), do: "bad", else: "warn"}>
            {dgettext("intelligence", "%{count} need a decision", count: length(@gates_open))}
          </.status_pill>
        <% else %>
          <.status_pill tone="neutral" dot={false}>{dgettext("intelligence", "No open warning")}</.status_pill>
        <% end %>
      </:status>
      <div :if={@scope.is_admin} class="ixSectionPad ixActions">
        <.run_form action="gate_run" label={dgettext("intelligence", "Recalculate")} />
      </div>
      <%= if @data.gates != [] do %>
        <ul class="ixRows">
          <li :for={g <- Enum.take(@data.gates, 12)} class="ixRow">
            <div class="ixRowMain">
              <div class="ixRowTitle">
                <.pill tone={gate_tone(g.state)}>{UILabels.workflow_state_label(g.state, @scope.locale)}</.pill>
                <span>{g.app_name} · {g.app_version}</span>
              </div>
              <div class="ixRowMeta">
                <span>{dgettext("intelligence", "Score")} {f_int(g.score, @scope.locale)}</span>
                <span :if={g.reason}>{IntelI18n.text(g.reason, @scope.locale)}</span>
              </div>
            </div>
            <div :if={@scope.is_admin && g.state in ["hold", "warning"]} class="ixRowSide">
              <form phx-submit="intel">
                <input type="hidden" name="endpoint" value="operations" />
                <input type="hidden" name="action" value="gate_ack" />
                <input type="hidden" name="_id" value={g.id} />
                <button class="button secondary sm">{dgettext("intelligence", "Acknowledge")}</button>
              </form>
            </div>
          </li>
        </ul>
      <% else %>
        <.ix_empty
          compact
          title={dgettext("intelligence", "No rollout signals yet")}
          body={dgettext("intelligence", "They appear once reviews are mapped to new app versions.")}
        />
      <% end %>
      <div :if={length(@data.gates) > 12} class="ixTableFoot">
        {dgettext("intelligence", "%{count} more stable versions hidden.", count: length(@data.gates) - 12)}
      </div>
    </.section>

    <.section
      id="anomalies"
      open={@open_anomalies != []}
      class="ixSection"
      title={dgettext("intelligence", "Review anomalies")}
      description={
        dgettext(
          "intelligence",
          "Unusual review patterns as a signal to check – not an automatic claim of manipulation."
        )
      }
    >
      <:status>
        <%= if @open_anomalies != [] do %>
          <.status_pill tone="warn">
            {dgettext("intelligence", "%{count} open", count: length(@open_anomalies))}
          </.status_pill>
        <% else %>
          <.status_pill tone="neutral" dot={false}>
            {dgettext("intelligence", "%{count} in total", count: length(@data.anomalies))}
          </.status_pill>
        <% end %>
      </:status>
      <div :if={@scope.is_admin} class="ixSectionPad ixActions">
        <.run_form action="abuse_run" label={dgettext("intelligence", "Analyze now")} />
      </div>
      <%= if @data.anomalies != [] do %>
        <ul class="ixRows">
          <li :for={s <- Enum.take(@sorted_anomalies, 12)} class="ixRow">
            <div class="ixRowMain">
              <div class="ixRowTitle">
                <span>{signal_label(s.signal_type)}</span>
                <.pill :if={!@scope.is_admin} tone={if s.state == "open", do: "warn", else: "neutral"}>
                  {UILabels.workflow_state_label(s.state, @scope.locale)}
                </.pill>
              </div>
              <div class="ixRowMeta">
                <span>{s.app_name}</span>
                <span>{dgettext("intelligence", "Score")} {f_int(s.score, @scope.locale)}</span>
                <span>{Format.relative(s.created_at, @scope.locale)}</span>
              </div>
              <p :if={s.summary} class="ixRowText">{IntelI18n.text(s.summary, @scope.locale)}</p>
            </div>
            <div :if={@scope.is_admin} class="ixRowSide">
              <form phx-submit="intel" class="ixInlineForm">
                <input type="hidden" name="endpoint" value="operations" />
                <input type="hidden" name="action" value="abuse_state" />
                <input type="hidden" name="_id" value={s.id} />
                <select
                  name="state"
                  aria-label={dgettext("intelligence", "Status for %{signal}", signal: signal_label(s.signal_type))}
                  class="ixSelectCompact"
                >
                  <option :for={state <- @abuse_states} value={state} selected={state == s.state}>
                    {UILabels.workflow_state_label(state, @scope.locale)}
                  </option>
                </select>
                <button class="button secondary sm">{dgettext("intelligence", "Save")}</button>
              </form>
            </div>
          </li>
        </ul>
      <% else %>
        <.ix_empty compact title={dgettext("intelligence", "No anomalies detected")} />
      <% end %>
    </.section>
    """
  end

  attr :action, :string, required: true
  attr :label, :string, required: true

  defp run_form(assigns) do
    ~H"""
    <form phx-submit="intel">
      <input type="hidden" name="endpoint" value="operations" />
      <input type="hidden" name="action" value={@action} />
      <button class="button secondary sm">{@label}</button>
    </form>
    """
  end
end
