defmodule MetriOwlWeb.IntelligenceLive.IncidentShow do
  @moduledoc """
  `/intelligence/incidents/:id` – incident investigation (port of `src/app/intelligence/incidents/[id]/page.tsx`):
  summary, investigation brief, evidence, timeline, related signals from the knowledge graph (filtered for the
  viewer by Insights), next steps and decisions. Users without access to the incident's app get a 404.
  """
  use MetriOwlWeb, :live_view

  import MetriOwlWeb.IntelligenceComponents

  alias MetriOwl.Actor
  alias MetriOwl.Intelligence.{Apps, Overview, ProductIntelligence, Util}
  alias MetriOwlWeb.{AuditLabels, Format, IntelI18n, UILabels}
  alias MetriOwlWeb.IntelligenceLive.Actions

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    actor = socket.assigns.current_actor

    case ProductIntelligence.get_incident(actor.tenant_id, id, actor) do
      {:ok, _incident} -> {:ok, socket |> assign(:incident_id, id) |> load()}
      _ -> raise Ash.Error.Query.NotFound, resource: MetriOwl.Intelligence.Incident
    end
  end

  @impl true
  def handle_event("intel", params, socket) do
    socket =
      case Actions.run(params, socket.assigns.current_actor, socket.assigns.locale) do
        {:ok, message} -> put_flash(socket, :info, message)
        {:error, message} -> put_flash(socket, :error, message)
      end

    {:noreply, load(socket)}
  end

  defp load(socket) do
    actor = socket.assigns.current_actor
    locale = socket.assigns.locale
    tenant_id = actor.tenant_id
    id = socket.assigns.incident_id

    case Overview.incident_detail(actor, id) do
      {:ok, detail} ->
        incident = detail.incident
        app = Apps.get(tenant_id, incident.app_id)
        brief_row = detail.brief_row
        brief = brief_row && IntelI18n.value(Util.json(brief_row.body_json, %{}), locale)
        events = Enum.reject(detail.timeline, &(&1.type == "incident.detected"))

        assign(socket,
          page_title: incident.title,
          incident: incident,
          app_name: (app && app.name) || incident.app_id,
          brief: brief,
          brief_row: brief_row,
          intel: detail.intel,
          known_issue: detail.known_issue,
          decision: detail.decision,
          events: events,
          review_events: Enum.filter(events, &(&1.type == "review")),
          graph: graph(tenant_id, actor, id),
          github_repos: MetriOwl.Reviews.Repositories.list(tenant_id, incident.app_id),
          is_admin: Actor.admin?(actor)
        )

      _ ->
        push_navigate(socket, to: "/intelligence?tab=incidents")
    end
  end

  defp graph(tenant_id, actor, id) do
    case Util.contract(MetriOwl.Insights.Analyst).graph(tenant_id, actor, "incident", id, 2) do
      {:ok, %{} = graph} -> graph
      _ -> nil
    end
  end

  defp g(map, key) when is_map(map), do: Map.get(map, key) || Map.get(map, to_string(key))

  defp nodes_by_type(nil, _id), do: []

  defp nodes_by_type(graph, id) do
    (g(graph, :nodes) || [])
    |> Enum.reject(&(g(&1, :node_type) == "incident" and g(&1, :entity_id) == id))
    |> Enum.group_by(&g(&1, :node_type))
    |> Enum.to_list()
  end

  defp node_href(node) do
    case g(node, :node_type) do
      "review" -> "/reviews/#{g(node, :entity_id)}"
      "incident" -> "/intelligence/incidents/#{g(node, :entity_id)}"
      _ -> nil
    end
  end

  defp event_title(%{type: "incident_created"}, _locale), do: dgettext("intelligence", "Incident detected")
  defp event_title(%{type: "review"}, _locale), do: dgettext("intelligence", "Negative review")

  defp event_title(%{type: "known_issue"} = e, locale) do
    "#{dgettext("intelligence", "Known issue")}: #{UILabels.workflow_state_label(e.status, locale)}" <>
      if(e[:fixed_version], do: " · #{e.fixed_version}", else: "")
  end

  defp event_title(%{type: "followup"} = e, locale),
    do: "#{dgettext("intelligence", "Follow-up campaign")}: #{UILabels.workflow_state_label(e.status, locale)}"

  defp event_title(%{type: type}, locale), do: AuditLabels.event_label(to_string(type), locale)

  defp event_tone(%{type: "review"}), do: "bad"
  defp event_tone(%{type: "incident_created"}), do: "warn"
  defp event_tone(%{type: "known_issue", status: "fixed"}), do: "good"
  defp event_tone(_), do: "neutral"

  defp status_tone("open"), do: "warn"
  defp status_tone("resolved"), do: "good"
  defp status_tone(_), do: "neutral"

  # Flattens brief sub-objects such as %{"DE" => 3} or [["DE", 3]] into "DE 3 · AT 1".
  defp summarize(value) when value in [nil, ""], do: "—"

  defp summarize(list) when is_list(list) do
    case list
         |> Enum.map(fn
           item when is_list(item) ->
             item |> Enum.reject(&(is_map(&1) or is_list(&1) or is_nil(&1))) |> Enum.join(" ")

           item when is_map(item) ->
             item |> Map.values() |> Enum.reject(&(is_map(&1) or is_list(&1) or is_nil(&1))) |> Enum.join(" ")

           item ->
             to_string(item)
         end)
         |> Enum.reject(&(&1 == ""))
         |> Enum.join(" · ") do
      "" -> "—"
      text -> text
    end
  end

  defp summarize(map) when is_map(map) do
    case Enum.map_join(map, " · ", fn {k, v} -> "#{k} #{if is_map(v) or is_list(v), do: summarize(v), else: v}" end) do
      "" -> "—"
      text -> text
    end
  end

  defp summarize(value), do: to_string(value)

  defp platforms(list) when is_list(list) do
    Enum.map(list, fn
      [platform, count] -> [Format.platform_label(to_string(platform)), count]
      other -> other
    end)
  end

  defp platforms(other), do: other

  @impl true
  def render(assigns) do
    brief = assigns.brief || %{}
    intel = assigns.intel

    confidence =
      cond do
        brief["confidence"] != nil -> brief["confidence"]
        intel && intel.confidence_score != nil -> intel.confidence_score
        true -> nil
      end

    incident = assigns.incident

    assigns =
      assign(assigns,
        confidence: confidence,
        steps: if(is_list(brief["suggestedActions"]), do: brief["suggestedActions"], else: []),
        representative: if(is_list(brief["representativeReviews"]), do: brief["representativeReviews"], else: []),
        version_in_title: incident.app_version && String.contains?(incident.title, incident.app_version),
        nodes_by_type: nodes_by_type(assigns.graph, incident.id),
        edges: (assigns.graph && g(assigns.graph, :edges)) || [],
        node_count: if(assigns.graph, do: max(0, length(g(assigns.graph, :nodes) || []) - 1), else: 0)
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
      <div class="ixPage">
        <header class="header pageHeader">
          <div class="pageHeaderText">
            <.link navigate="/intelligence?tab=incidents" class="pageBack">
              <.icon name="arrowLeft" size={14} />{dgettext("intelligence", "Issues & releases")}
            </.link>
            <span class="overline pageEyebrow">
              {@app_name}{if @incident.app_version && !@version_in_title,
                do: " · #{dgettext("intelligence", "Version")} #{@incident.app_version}"}
            </span>
            <h1>{@incident.title}</h1>
            <p>
              <span class="ixRowMeta ixHeaderPills">
                <.pill tone={severity_tone(@incident.severity)}>
                  {UILabels.severity_label(@incident.severity, @locale)}
                </.pill>
                <.pill tone={status_tone(@incident.status)}>
                  {UILabels.workflow_state_label(@incident.status, @locale)}
                </.pill>
                <.pill :if={@intel && @intel.regression_of_known_issue_id} tone="warn">
                  {dgettext("intelligence", "Possible regression")}
                </.pill>
                <span>
                  {dgettext("intelligence", "detected")}
                  <time datetime={iso(@incident.created_at)}>{Format.date_time(@incident.created_at, @locale)}</time>
                </span>
              </span>
            </p>
          </div>
          <div :if={MetriOwlWeb.Format.external_href(@incident.github_issue_url)} class="inline pageHeaderActions">
            <a
              class="button secondary sm"
              href={MetriOwlWeb.Format.external_href(@incident.github_issue_url)}
              target="_blank"
              rel="noreferrer"
            >
              {github_issue_label(@incident, @github_repos)}
            </a>
          </div>
        </header>

        <section aria-labelledby="summary" class="ixDisclosureStack">
          <h2 id="summary" class="ixSrOnly">{dgettext("intelligence", "Summary")}</h2>
          <dl class="ixKeyVals">
            <div>
              <dt>{dgettext("intelligence", "Affected reviews")}</dt>
              <dd>{Format.int(@incident.review_count, @locale)}</dd>
            </div>
            <div>
              <dt>{dgettext("intelligence", "Hypothesis confidence")}</dt>
              <dd>{if @confidence != nil, do: "#{Format.int(@confidence, @locale)} / 100", else: "—"}</dd>
            </div>
            <div>
              <dt>{dgettext("intelligence", "Time to signal")}</dt>
              <dd>
                {if @brief && @brief["timeToSignalMinutes"] != nil,
                  do: Format.minutes(@brief["timeToSignalMinutes"], @locale),
                  else: "—"}
              </dd>
            </div>
            <div>
              <dt>{dgettext("intelligence", "Last updated")}</dt>
              <dd>{Format.relative(@incident.updated_at, @locale)}</dd>
            </div>
          </dl>
          <div class="ixCard">
            <.section_head
              title={dgettext("intelligence", "What is happening")}
              description={
                @brief_row &&
                  dgettext("intelligence", "Investigation summary generated %{when}",
                    when: Format.relative(@brief_row.generated_at, @locale)
                  )
              }
            />
            <%= if @brief do %>
              <div class="ixDisclosureStack">
                <div>
                  <h3 class="ixMiniHead">{dgettext("intelligence", "Observation")}</h3>
                  <p class="ixNoMargin">
                    {@brief["what"] || (@incident.summary && IntelI18n.text(@incident.summary, @locale)) || "—"}
                  </p>
                </div>
                <div>
                  <h3 class="ixMiniHead">{dgettext("intelligence", "Possible cause")}</h3>
                  <p class="ixNoMargin">
                    {@brief["rootCauseHypothesis"] || dgettext("intelligence", "Not narrowed down yet.")}
                  </p>
                </div>
                <dl class="ixKeyVals">
                  <div>
                    <dt>{dgettext("intelligence", "Territories")}</dt>
                    <dd>{summarize(@brief["territories"])}</dd>
                  </div>
                  <div>
                    <dt>{dgettext("intelligence", "Devices")}</dt>
                    <dd>{summarize(@brief["devices"])}</dd>
                  </div>
                  <div>
                    <dt>{dgettext("intelligence", "Platforms")}</dt>
                    <dd>{summarize(platforms(@brief["platforms"]))}</dd>
                  </div>
                </dl>
                <small :if={@brief["disclaimer"]} class="ixMuted">
                  {dgettext(
                    "intelligence",
                    "Root-cause and regression fields are hypotheses until confirmed by a human or authoritative engineering source."
                  )}
                </small>
              </div>
            <% else %>
              <p :if={@incident.summary} class="ixQuote">{IntelI18n.text(@incident.summary, @locale)}</p>
              <.ix_empty
                compact
                title={dgettext("intelligence", "No investigation summary yet")}
                body={dgettext("intelligence", "It will be created automatically during the next analysis run.")}
              />
            <% end %>
          </div>
        </section>

        <div class="ixSplit">
          <section class="ixCard" aria-labelledby="evidence">
            <.section_head
              id="evidence"
              title={dgettext("intelligence", "Evidence")}
              count={if @representative != [], do: length(@representative)}
              description={dgettext("intelligence", "Representative reviews of this issue cluster.")}
            />
            <%= if @representative != [] do %>
              <div class="ixDisclosureStack">
                <.link
                  :for={r <- Enum.take(@representative, 4)}
                  navigate={"/reviews/#{r["id"]}"}
                  class="ixQuote ixQuoteLink"
                >
                  <strong>{r["rating"]}★{if r["title"], do: " · #{r["title"]}"}</strong>
                  <br />{String.slice(to_string(r["body"] || ""), 0, 220)}{if String.length(to_string(r["body"] || "")) >
                                                                                220,
                                                                              do: "…"}
                </.link>
              </div>
            <% else %>
              <.ix_empty
                compact
                title={dgettext("intelligence", "No representative reviews selected yet")}
                body={
                  if @review_events != [],
                    do: dgettext("intelligence", "The linked reviews are listed in the timeline.")
                }
              />
            <% end %>
          </section>
          <section class="ixCard" aria-labelledby="timeline">
            <.section_head
              id="timeline"
              title={dgettext("intelligence", "Timeline")}
              count={length(@events)}
              description={
                if @review_events != [],
                  do: dgettext("intelligence", "%{count} linked reviews", count: length(@review_events))
              }
            />
            <%= if @events != [] do %>
              <ol class="ixTimeline">
                <li :for={e <- @events} class={"ixTone-#{event_tone(e)}"}>
                  <time datetime={iso(e.at)}>{Format.date_time(e.at, @locale)}</time>
                  <div>
                    <strong class="ixSmall">{event_title(e, @locale)}</strong>
                    <%= cond do %>
                      <% e[:review_id] -> %>
                        <br /><.link navigate={"/reviews/#{e.review_id}"} class="ixLink">
                          {e[:title] || dgettext("intelligence", "Open review")}
                        </.link>
                      <% e.type == "incident_created" -> %>
                      <% e[:title] -> %>
                        <br /><small>{e.title}</small>
                      <% true -> %>
                    <% end %>
                  </div>
                </li>
              </ol>
            <% else %>
              <.ix_empty compact title={dgettext("intelligence", "No events yet")} />
            <% end %>
          </section>
        </div>

        <section class="ixCard" aria-labelledby="related">
          <.section_head
            id="related"
            title={dgettext("intelligence", "Related signals")}
            count={@node_count}
            description={dgettext("intelligence", "Linked reviews, topics and other signals around this incident.")}
          />
          <%= if @nodes_by_type != [] do %>
            <div class="ixDisclosureStack">
              <div :for={{type, nodes} <- @nodes_by_type}>
                <h3 class="ixMiniHead">
                  {AuditLabels.entity_label(type, @locale)} <span class="ixMuted">({length(nodes)})</span>
                </h3>
                <div class="ixChips">
                  <%= for n <- Enum.take(nodes, 30) do %>
                    <.link :if={node_href(n)} class="badge" navigate={node_href(n)}>{g(n, :label)}</.link>
                    <span :if={!node_href(n)} class="badge">{g(n, :label)}</span>
                  <% end %>
                  <span :if={length(nodes) > 30} class="badge">+{length(nodes) - 30}</span>
                </div>
              </div>
              <.disclosure
                :if={@edges != []}
                class="plain"
                summary={dgettext("intelligence", "Show relationships")}
                meta={Format.int(length(@edges), @locale)}
              >
                <ul class="ixRows">
                  <li :for={e <- @edges} class="ixRow">
                    <div class="ixRowMeta noDots ixEdge">
                      <strong>{g(e, :from_label)}</strong>&nbsp;<span>→ {UILabels.humanize(g(e, :relation))} →</span>&nbsp;<strong>{g(
                        e,
                        :to_label
                      )}</strong>
                    </div>
                  </li>
                </ul>
              </.disclosure>
            </div>
          <% else %>
            <.ix_empty compact title={dgettext("intelligence", "No additional relationships detected yet")} />
          <% end %>
        </section>

        <section class="ixCard" aria-labelledby="next-steps">
          <.section_head
            id="next-steps"
            title={dgettext("intelligence", "Next steps")}
            description={dgettext("intelligence", "Recommendations from the analysis and what has been decided already.")}
          />
          <div class="ixDisclosureStack">
            <%= if @steps != [] do %>
              <ol class="ixSteps">
                <li :for={x <- @steps}>{x}</li>
              </ol>
            <% else %>
              <p class="ixMuted ixNoMargin">
                {dgettext("intelligence", "No recommendations yet – they come with the investigation summary.")}
              </p>
            <% end %>
            <dl class="ixKeyVals">
              <div>
                <dt>{dgettext("intelligence", "Known issue")}</dt>
                <dd>
                  <%= if @known_issue do %>
                    <.link class="ixLink" navigate="/intelligence?tab=incidents#known-issues">{@known_issue.title}</.link>
                    <small class="ixMuted">
                      · {UILabels.workflow_state_label(@known_issue.status, @locale)}{if @known_issue.fixed_version,
                        do: " · #{@known_issue.fixed_version}"}
                    </small>
                  <% else %>
                    —
                  <% end %>
                </dd>
              </div>
              <div>
                <dt>{dgettext("intelligence", "Latest decision")}</dt>
                <dd>
                  <%= if @decision do %>
                    {UILabels.decision_label(@decision.decision, @locale)}<small :if={@decision.rationale} class="ixMuted"> · {@decision.rationale}</small>
                  <% else %>
                    —
                  <% end %>
                </dd>
              </div>
            </dl>
            <div :if={@is_admin && @incident.status != "resolved"} class="ixActions">
              <.action_form
                :if={@incident.status == "open"}
                action="incident_monitor"
                id={@incident.id}
                label={dgettext("intelligence", "Monitor")}
              />
              <.action_form
                :if={!@incident.known_issue_id}
                action="incident_promote"
                id={@incident.id}
                label={dgettext("intelligence", "Promote to known issue")}
              />
              <.github_issue_actions
                :if={!@incident.github_issue_number}
                action="incident_github"
                id={@incident.id}
                repos={@github_repos}
              />
              <.evidence_pack_button entity_type="incident" entity_id={@incident.id} />
              <.action_form
                action="incident_resolve"
                id={@incident.id}
                class="button sm"
                label={dgettext("intelligence", "Mark resolved")}
              />
            </div>
            <.decision_form
              :if={@is_admin}
              entity_type="incident"
              entity_id={@incident.id}
              current={@decision && @decision.decision}
              locale={@locale}
            />
          </div>
        </section>
      </div>
    </Layouts.app>
    """
  end
end
