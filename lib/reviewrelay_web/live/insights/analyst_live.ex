defmodule ReviewRelayWeb.InsightsLive.Analyst do
  @moduledoc """
  Analyst (`/intelligence/analyst`, port of `src/app/intelligence/analyst/page.tsx`): questions and natural-language
  review search with evidence, product health, release risks, unanswered questions, decision support, response
  effectiveness, stale/contradictory replies and the knowledge base. Admins get the tools of the former
  `POST /api/intelligence/analyst` route as LiveView events: refresh, fact_save/fact_reject, policy_sim/sla_sim and
  evidence share links (share_create/share_revoke).
  """
  use ReviewRelayWeb, :live_view

  import ReviewRelayWeb.InsightsComponents

  require Ash.Query

  alias ReviewRelay.Insights.{
    Analyst,
    AnalystActions,
    KnowledgeFact,
    Predictive,
    ProductAnalyst,
    SimulationRun,
    SQL
  }

  alias ReviewRelayWeb.Format
  alias ReviewRelayWeb.UILabels

  @component_labels %{
    "rating" => {"Bewertung", "Rating"},
    "lowRatingShare" => {"Anteil 1–2★", "Share of 1–2★"},
    "openIncidents" => {"Offene Incidents", "Open incidents"},
    "regressions" => {"Regressionen", "Regressions"},
    "slaBreaches" => {"SLA-Überschreitungen", "SLA breaches"},
    "churnRisk" => {"Kündigungsrisiko", "Churn risk"},
    "coverage" => {"Bearbeitungsabdeckung", "Handling coverage"},
    "productDebt" => {"Produktschulden", "Product debt"},
    "incidents" => {"Incidents", "Incidents"},
    "openKnownIssues" => {"Offene bekannte Probleme", "Open known issues"},
    "baselineAnomaly" => {"Abweichung vom Normalwert", "Baseline anomaly"},
    "canary" => {"Frühsignal", "Early signal"},
    "reviewCount" => {"Reviews", "Reviews"}
  }

  @funnel_labels %{
    "install" => {"Installation", "Install"},
    "onboarding" => {"Einstieg", "Onboarding"},
    "registration" => {"Registrierung", "Registration"},
    "login" => {"Anmeldung", "Sign-in"},
    "core_use" => {"Kernnutzung", "Core use"},
    "sync" => {"Synchronisierung", "Sync"},
    "export" => {"Export", "Export"},
    "purchase" => {"Kauf / Abo", "Purchase"},
    "cancellation" => {"Kündigung", "Cancellation"},
    "support" => {"Support", "Support"},
    "unknown" => {"Nicht zugeordnet", "Unassigned"}
  }

  @impl true
  def mount(_params, _session, socket) do
    {:ok, assign(socket, page_title: "Analyst", share_url: nil)}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    socket =
      socket
      |> assign(q: params |> one("q") |> String.trim(), mode: one(params, "mode"), app_param: one(params, "app"))
      |> load()

    {:noreply, socket}
  end

  defp one(params, key) do
    case Map.get(params, key) do
      [value | _] when is_binary(value) -> value
      value when is_binary(value) -> value
      _ -> ""
    end
  end

  defp load(socket) do
    %{current_actor: actor, locale: locale, q: q, mode: mode, app_param: app_param} = socket.assigns
    tenant_id = actor.tenant_id
    admin? = ReviewRelay.Actor.admin?(actor)
    allowed = apps(tenant_id, actor)
    ids = Enum.map(allowed, & &1.id)
    selected = Enum.find(allowed, &(&1.id == app_param)) || List.first(allowed)

    query_result =
      cond do
        q == "" or ids == [] -> nil
        mode == "search" -> ProductAnalyst.search_reviews(tenant_id, q, ids, 100, user_id: actor.user_id)
        true -> ProductAnalyst.ask(tenant_id, q, ids, locale, user_id: actor.user_id)
      end

    assign(socket,
      is_admin: admin?,
      allowed: allowed,
      selected: selected,
      query_result: query_result,
      health: Predictive.health_list(tenant_id, ids),
      risks: Predictive.release_risk_list(tenant_id, ids),
      questions: Predictive.unanswered_question_queue(tenant_id, 30, ids),
      stale: Predictive.stale_responses(tenant_id, ids),
      facts: facts(actor, allowed),
      packs: if(admin? and ids != [], do: packs(actor, ids, allowed), else: []),
      snapshot: selected && ProductAnalyst.snapshot_for_app(tenant_id, selected.id),
      simulations: if(admin?, do: simulations(actor), else: []),
      effectiveness: Predictive.response_effectiveness(tenant_id, if(selected, do: selected.id, else: []), locale)
    )
  end

  defp apps(tenant_id, actor) do
    ids = Analyst.allowed_app_ids(tenant_id, actor)

    SQL.run(tenant_id, fn ->
      ReviewRelay.Repo.query!("SELECT id,name FROM apps WHERE id=ANY($1) ORDER BY name,id", [ids])
      |> SQL.rows()
      |> Enum.map(&%{id: &1["id"], name: &1["name"]})
    end)
  end

  defp facts(_actor, []), do: []

  defp facts(actor, allowed) do
    names = Map.new(allowed, &{&1.id, &1.name})

    KnowledgeFact
    |> Ash.Query.filter(status != "rejected")
    |> Ash.Query.sort(status: :asc, confidence: :desc, updated_at: :desc)
    |> Ash.Query.limit(80)
    |> Ash.read!(ReviewRelay.Tenancy.opts(actor))
    |> Enum.filter(&(is_nil(&1.app_id) or Map.has_key?(names, &1.app_id)))
    |> Enum.map(&Map.put(Map.from_struct(&1), :app_name, Map.get(names, &1.app_id)))
  end

  defp packs(actor, ids, allowed) do
    names = Map.new(allowed, &{&1.id, &1.name})

    ReviewRelay.Intelligence.EvidencePack
    |> Ash.Query.filter(is_nil(app_id) or app_id in ^ids)
    |> Ash.Query.sort(created_at: :desc)
    |> Ash.Query.limit(50)
    |> Ash.read!(ReviewRelay.Tenancy.opts(actor))
    |> Enum.map(&%{id: &1.id, title: &1.title, created_at: &1.created_at, app_name: Map.get(names, &1.app_id)})
  end

  defp simulations(actor) do
    SimulationRun
    |> Ash.Query.sort(created_at: :desc)
    |> Ash.Query.limit(20)
    |> Ash.read!(ReviewRelay.Tenancy.opts(actor))
  end

  # ------------------------------------------------------------------ events

  @impl true
  def handle_event("ask", params, socket) do
    query =
      [{"q", String.trim(params["q"] || "")}, {"mode", params["mode"] || "analyst"}] ++
        if(params["app"] in [nil, ""], do: [], else: [{"app", params["app"]}])

    {:noreply, push_patch(socket, to: "/intelligence/analyst?" <> URI.encode_query(query))}
  end

  def handle_event("select_app", params, socket) do
    %{q: q, mode: mode} = socket.assigns
    query = if(q != "", do: [{"q", q}, {"mode", mode}], else: []) ++ [{"app", params["app"] || ""}]
    {:noreply, push_patch(socket, to: "/intelligence/analyst?" <> URI.encode_query(query))}
  end

  def handle_event("refresh", _params, socket) do
    respond(socket, AnalystActions.refresh(socket.assigns.current_actor), fn _ ->
      dgettext("insights", "Product analysis, knowledge graph, governance and reports recalculated.")
    end)
  end

  def handle_event("fact_save", params, socket) do
    respond(socket, AnalystActions.save_fact(socket.assigns.current_actor, params), fn _ ->
      dgettext("insights", "Fact saved with provenance.")
    end)
  end

  def handle_event("fact_reject", %{"id" => id}, socket) do
    respond(socket, AnalystActions.reject_fact(socket.assigns.current_actor, id), fn _ ->
      dgettext("insights", "Fact rejected.")
    end)
  end

  def handle_event("policy_sim", params, socket) do
    respond(socket, AnalystActions.policy_simulation(socket.assigns.current_actor, params), fn r ->
      dgettext("insights", "Policy simulation: %{affected}/%{total} reviews would be affected.",
        affected: r.affected,
        total: r.totalReviews
      )
    end)
  end

  def handle_event("sla_sim", params, socket) do
    respond(socket, AnalystActions.sla_simulation(socket.assigns.current_actor, params), fn r ->
      dgettext("insights", "SLA what-if: %{met} met, %{breached} breached, %{unanswered} unanswered.",
        met: r.wouldMeet,
        breached: r.wouldBreach,
        unanswered: r.unanswered
      )
    end)
  end

  def handle_event("share", %{"action" => "share_revoke"} = params, socket) do
    respond(socket, AnalystActions.revoke_shares(socket.assigns.current_actor, params), fn count ->
      dgettext("insights", "%{count} share link(s) revoked.", count: count)
    end)
  end

  def handle_event("share", params, socket) do
    case AnalystActions.create_share(socket.assigns.current_actor, params) do
      {:ok, url} -> {:noreply, socket |> assign(share_url: url) |> load()}
      error -> respond(socket, error, fn _ -> "" end)
    end
  end

  defp respond(socket, {:ok, value}, message) do
    {:noreply, socket |> put_flash(:info, message.(value)) |> assign(share_url: nil) |> load()}
  end

  defp respond(socket, {:error, %ReviewRelay.UserError{} = error}, _message) do
    {:noreply, put_flash(socket, :error, ReviewRelayWeb.I18n.error_message(error, socket.assigns.locale))}
  end

  defp respond(socket, {:error, :forbidden}, _message) do
    {:noreply, put_flash(socket, :error, dgettext("insights", "Admin permission required."))}
  end

  defp respond(socket, _error, _message) do
    {:noreply, put_flash(socket, :error, dgettext("insights", "The action could not be completed."))}
  end

  # ------------------------------------------------------------------ view helpers

  defp risk_tone(risk) when risk >= 60, do: "bad"
  defp risk_tone(risk) when risk >= 35, do: "warn"
  defp risk_tone(_), do: "good"

  defp score_tone(score) do
    cond do
      score >= 75 -> "good"
      score >= 55 -> "warn"
      true -> "bad"
    end
  end

  defp label(locale, {de, en}), do: if(locale == "en", do: en, else: de)

  defp funnel_label(stage, locale) do
    case Map.get(@funnel_labels, stage) do
      nil -> UILabels.humanize(stage)
      pair -> label(locale, pair)
    end
  end

  @doc false
  def component_rows(raw, locale) do
    case SQL.decode(raw, %{}) do
      %{} = value ->
        value
        |> Enum.filter(fn {_k, v} -> is_nil(v) or is_number(v) or is_binary(v) or is_boolean(v) end)
        |> Enum.sort_by(fn {k, _} -> k end)
        |> Enum.map(fn {key, v} ->
          name =
            case Map.get(@component_labels, key),
              do: (
                nil -> UILabels.humanize(key)
                pair -> label(locale, pair)
              )

          %{key: key, name: name, text: component_text(key, v, locale)}
        end)

      _ ->
        []
    end
  end

  defp component_text(key, v, locale) when is_number(v) do
    cond do
      Regex.match?(~r/share/i, key) -> Format.pct(v, locale)
      is_integer(v) or v == trunc(v) -> Format.int(v, locale)
      true -> Format.num(v, locale, 1)
    end
  end

  defp component_text(_key, true, _locale), do: "✓"
  defp component_text(_key, false, _locale), do: "—"
  defp component_text(_key, nil, _locale), do: "—"
  defp component_text(_key, v, _locale), do: to_string(v)

  defp source_key("AI-assisted"), do: dgettext("insights", "AI-assisted")
  defp source_key("Manual"), do: dgettext("insights", "Manual")
  defp source_key("Other"), do: dgettext("insights", "Other")
  defp source_key(key), do: key

  defp evidence_visible?(true, _href), do: true
  defp evidence_visible?(false, href), do: not String.starts_with?(to_string(href), "/intelligence/automation")

  defp examples do
    [
      dgettext("insights", "Why did the rating drop since the last release?"),
      dgettext("insights", "Which problems do users report most often?"),
      dgettext("insights", "Which feature requests are growing fastest?")
    ]
  end

  defp issues_text(raw, locale) do
    case raw |> SQL.decode([]) |> ReviewRelayWeb.IntelI18n.value(locale) do
      list when is_list(list) and list != [] -> Enum.join(list, " · ")
      _ -> nil
    end
  end

  defp simulation_entries(raw) do
    raw
    |> SQL.decode(%{})
    |> case do
      %{} = map -> map |> Enum.filter(fn {_k, v} -> is_number(v) or is_binary(v) end) |> Enum.take(6)
      _ -> []
    end
  end

  # ------------------------------------------------------------------ render

  attr :n, :integer, required: true
  attr :text, :string, required: true
  attr :tone, :string, default: "warn"

  defp attention(assigns) do
    ~H"""
    <.status_pill tone={if @n > 0, do: @tone, else: "neutral"} dot={@n > 0}>{@text}</.status_pill>
    """
  end

  attr :rows, :list, required: true
  attr :caption, :string, required: true
  attr :key_label, :any, default: nil
  attr :locale, :string, required: true

  defp effectiveness_table(assigns) do
    ~H"""
    <div :if={@rows != []} class="ixTableWrap tableWrap">
      <table class="ixTable">
        <caption class="ixSrOnly">{@caption}</caption>
        <thead>
          <tr>
            <th scope="col">{@caption}</th>
            <th scope="col" class="num">{dgettext("insights", "Responses")}</th>
            <th scope="col" class="num">{dgettext("insights", "Avg. rating change")}</th>
            <th scope="col" class="barCell">{dgettext("insights", "Share improved")}</th>
          </tr>
        </thead>
        <tbody>
          <tr :for={r <- @rows}>
            <th scope="row">{if @key_label, do: @key_label.(r.key), else: r.key}</th>
            <td class="num">{Format.int(r.count, @locale)}</td>
            <td class="num"><.delta value={r.average_delta} text={Format.signed(r.average_delta, @locale)} /></td>
            <td>
              <div style="display: grid; grid-template-columns: minmax(0,1fr) 44px; gap: 8px; align-items: center">
                <.meter value={r.improved_share} tone="good" /><span class="ixNum" style="font-size: 12px">{Format.pct(
                  r.improved_share,
                  @locale
                )}</span>
              </div>
            </td>
          </tr>
        </tbody>
      </table>
    </div>
    <.ix_empty :if={@rows == []} compact title={dgettext("insights", "No data yet")} />
    """
  end

  @impl true
  def render(assigns) do
    assigns =
      assign(assigns,
        at_risk: Enum.filter(assigns.risks, &(SQL.num(&1["risk_score"]) >= 60)),
        low_health: Enum.count(assigns.health, &(SQL.num(&1["score"]) < 55)),
        stale_facts: Enum.count(assigns.facts, &(&1.status == "stale"))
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
        <.page_header
          title="Analyst"
          description={
            dgettext(
              "insights",
              "Ask questions about your review data or search reviews in plain language – with evidence and limitations."
            )
          }
        >
          <:actions :if={@is_admin}>
            <button type="button" class="button secondary sm" phx-click="refresh">{dgettext("insights", "Refresh analyses")}</button>
          </:actions>
        </.page_header>

        <section :if={@share_url} class="ixCard ixResult" aria-labelledby="share-link">
          <h2 id="share-link" class="ixResultTitle">{dgettext("insights", "New evidence share link")}</h2>
          <p>{dgettext("insights", "This value is shown only now.")}</p>
          <code class="ixShareLink">{@share_url}</code>
        </section>

        <.ix_empty
          :if={@allowed == []}
          title={dgettext("insights", "No apps available yet")}
          body={dgettext("insights", "Once you have access to an app with reviews, you can ask questions here.")}
        >
          <:action :if={@is_admin}>
            <.link class="button" navigate="/connections">{dgettext("insights", "Manage review sources")}</.link>
          </:action>
        </.ix_empty>

        <%= if @allowed != [] do %>
          <section class="ixCard ixAsk" aria-labelledby="ask">
            <h2 id="ask" class="ixAskTitle">{dgettext("insights", "What would you like to know?")}</h2>
            <form phx-submit="ask" class="ixAskForm" id="analyst-ask">
              <label for="analyst-q" class="ixSrOnly">{dgettext("insights", "Question or search")}</label>
              <textarea
                id="analyst-q"
                name="q"
                rows="3"
                placeholder={
                  dgettext(
                    "insights",
                    "e.g. Why did the rating drop since version 4.2? Or: all 1–2 star reviews from Germany indicating churn intent."
                  )
                }
                required
                aria-describedby="analyst-q-hint"
              >{@q}</textarea>
              <p id="analyst-q-hint" class="ixMuted ixSmall">
                {dgettext(
                  "insights",
                  "“Ask the analyst” summarizes the data into an answer with evidence. “Search reviews” lists matching reviews."
                )}
              </p>
              <input :if={@selected && @app_param != ""} type="hidden" name="app" value={@selected.id} />
              <div class="ixActions">
                <button class="button" name="mode" value="analyst">{dgettext("insights", "Ask the analyst")}</button>
                <button class="button secondary" name="mode" value="search">{dgettext("insights", "Search reviews")}</button>
              </div>
            </form>
            <div class="ixAskExamples">
              <span class="ixMuted ixSmall">{dgettext("insights", "Examples:")}</span>
              <ul class="ixChips">
                <li :for={ex <- examples()}>
                  <.link
                    class="badge"
                    patch={"/intelligence/analyst?" <> URI.encode_query(%{"mode" => "analyst", "q" => ex})}
                  >{ex}</.link>
                </li>
              </ul>
            </div>
          </section>

          <section :if={@query_result} class="ixCard ixResult" aria-labelledby="result" aria-live="polite">
            <%= if @mode == "search" do %>
              <h2 id="result" class="ixResultTitle">
                {if length(@query_result.reviews) > 50,
                  do: dgettext("insights", "50 of %{count} matching reviews", count: length(@query_result.reviews)),
                  else: dgettext("insights", "%{count} matching reviews", count: length(@query_result.reviews))}
              </h2>
              <p class="ixMuted ixSmall">{dgettext("insights", "Search for:")} „{@q}“</p>
              <ul :if={@query_result.reviews != []} class="ixRows ixResultRows">
                <li :for={r <- Enum.take(@query_result.reviews, 50)} class="ixRow">
                  <div class="ixRowMain">
                    <div class="ixRowTitle">
                      <.link navigate={"/reviews/#{r["id"]}"}>{r["rating"]}★ · {r["title"] ||
                        dgettext("insights", "Untitled")}</.link>
                    </div>
                    <div class="ixRowMeta">
                      <span>{r["app_name"]}</span>
                      <span :if={r["territory"]}>{r["territory"]}</span>
                      <span :if={r["app_version"]}>{r["app_version"]}</span>
                      <span :if={r["severity_score"] != nil}>{dgettext("insights", "Severity")} {Format.int(
                        r["severity_score"],
                        @locale
                      )}/100</span>
                    </div>
                    <p class="ixRowText">
                      {String.slice(r["body"] || "", 0, 280)}{if String.length(r["body"] || "") > 280, do: "…"}
                    </p>
                  </div>
                </li>
              </ul>
              <.ix_empty
                :if={@query_result.reviews == []}
                compact
                title={dgettext("insights", "No matching reviews found")}
                body={dgettext("insights", "Try a broader search or ask the analyst.")}
              />
            <% else %>
              <h2 id="result" class="ixResultTitle">{dgettext("insights", "Answer")}</h2>
              <p class="ixMuted ixSmall">{dgettext("insights", "Question:")} „{@q}“</p>
              <div class="ixAnswer">
                <p>{@query_result.answer}</p>
              </div>
              <div class="ixResultGrid">
                <div>
                  <h3 class="ixMiniHead">
                    {dgettext("insights", "Evidence")}<span :if={@query_result.evidence != []} class="badge ixCount">{length(
                      @query_result.evidence
                    )}</span>
                  </h3>
                  <ul :if={@query_result.evidence != []} class="ixChips">
                    <li :for={e <- @query_result.evidence}>
                      <.link :if={evidence_visible?(@is_admin, e.href)} class="badge" navigate={e.href}>{e.label}</.link>
                      <span :if={!evidence_visible?(@is_admin, e.href)} class="badge">{e.label}</span>
                    </li>
                  </ul>
                  <p :if={@query_result.evidence == []} class="ixMuted ixSmall">
                    {dgettext("insights", "No individual evidence linked.")}
                  </p>
                </div>
                <div>
                  <h3 class="ixMiniHead">{dgettext("insights", "Limitations")}</h3>
                  <ul :if={@query_result.caveats != []} class="ixCaveats">
                    <li :for={c <- @query_result.caveats}>{c}</li>
                  </ul>
                  <p :if={@query_result.caveats == []} class="ixMuted ixSmall">
                    {dgettext("insights", "No particular limitations known.")}
                  </p>
                </div>
              </div>
            <% end %>
          </section>

          <h2 class="ixGroupTitle">{dgettext("insights", "Ongoing analyses")}</h2>

          <.section
            id="product-health"
            class="ixSection"
            title={dgettext("insights", "Product health per app")}
            description={dgettext("insights", "Overall score from ratings, incidents, deadlines and churn risk.")}
          >
            <:status :if={@health != []}>
              <.attention
                n={@low_health}
                tone="bad"
                text={
                  if @low_health > 0,
                    do: dgettext("insights", "%{count} below 55", count: @low_health),
                    else: dgettext("insights", "%{count} apps", count: length(@health))
                }
              />
            </:status>
            <div class="ixSectionPad">
              <.kpi_row :if={@health != []} label={dgettext("insights", "Product health per app")}>
                <.kpi_tile
                  :for={h <- @health}
                  label={h["app_name"]}
                  value={Format.int(h["score"], @locale)}
                  unit="/100"
                  tone={if score_tone(SQL.num(h["score"])) in ["bad", "warn"], do: score_tone(SQL.num(h["score"]))}
                >
                  <:spark>
                    <.meter
                      value={SQL.num(h["score"])}
                      max={100}
                      tone={score_tone(SQL.num(h["score"]))}
                      label={dgettext("insights", "Product health %{score} of 100", score: h["score"])}
                    />
                  </:spark>
                  <:foot>
                    <% rows = component_rows(h["components_json"], @locale) %>
                    <.disclosure :if={rows != []} class="plain">
                      <:summary>{dgettext("insights", "Components")}</:summary>
                      <dl class="ixKeyVals ixKeyValsList">
                        <div :for={r <- rows}>
                          <dt>{r.name}</dt><dd>{r.text}</dd>
                        </div>
                      </dl>
                    </.disclosure>
                    <span :if={rows == []}>{dgettext("insights", "Product health")}</span>
                  </:foot>
                </.kpi_tile>
              </.kpi_row>
              <.ix_empty
                :if={@health == []}
                compact
                title={dgettext("insights", "No product scores yet")}
                body={dgettext("insights", "They are calculated during the next analysis run.")}
              />
            </div>
          </.section>

          <.section
            id="release-risks"
            class="ixSection"
            title={dgettext("insights", "Release risks")}
            description={dgettext("insights", "Risk per version from ratings, incidents and anomalies.")}
          >
            <:status>
              <.attention
                n={length(@at_risk)}
                text={
                  if @at_risk != [],
                    do: dgettext("insights", "%{count} at risk", count: length(@at_risk)),
                    else: dgettext("insights", "No high risk")
                }
              />
            </:status>
            <ul :if={@risks != []} class="ixRows">
              <li :for={r <- Enum.take(@risks, 8)} class="ixRow">
                <% rows = component_rows(r["components_json"], @locale) %>
                <% review_count = Enum.find(rows, &(&1.key == "reviewCount")) %>
                <div class="ixRowMain">
                  <div class="ixRowTitle"><span>{r["app_name"]} · {r["version"]}</span></div>
                  <div class="ixRowMeta">
                    <span>{Format.platform_label(r["platform"])}</span>
                    <span :if={review_count}>{review_count.text} Reviews</span>
                  </div>
                </div>
                <div class="ixRowSide">
                  <span
                    class={"ixScore #{risk_tone(SQL.num(r["risk_score"]))}"}
                    role="img"
                    aria-label={dgettext("insights", "Risk %{score} out of 100", score: r["risk_score"])}
                    title={dgettext("insights", "Risk out of 100")}
                  >{Format.int(r["risk_score"], @locale)}</span>
                </div>
                <.disclosure :if={rows != []} class="plain">
                  <:summary>{dgettext("insights", "Risk factors")}</:summary>
                  <div class="ixChips"><span :for={x <- rows} class="badge">{x.name}: {x.text}</span></div>
                </.disclosure>
              </li>
            </ul>
            <.ix_empty :if={@risks == []} compact title={dgettext("insights", "No release risks detected")} />
            <div :if={length(@risks) > 8} class="ixCardFoot">
              <.disclosure class="plain">
                <:summary>{dgettext("insights", "Show all versions")}</:summary>
                <:meta>{Format.int(length(@risks), @locale)}</:meta>
                <div class="ixTableWrap tableWrap">
                  <table class="ixTable">
                    <caption class="ixSrOnly">{dgettext("insights", "Release risks")}</caption>
                    <thead>
                      <tr>
                        <th scope="col">{dgettext("insights", "Version")}</th>
                        <th scope="col" class="num">{dgettext("insights", "Risk")}</th>
                      </tr>
                    </thead>
                    <tbody>
                      <tr :for={r <- Enum.drop(@risks, 8)}>
                        <th scope="row">
                          {r["app_name"]} · {r["version"]}<small>{Format.platform_label(r["platform"])}</small>
                        </th>
                        <td class="num">{Format.int(r["risk_score"], @locale)}</td>
                      </tr>
                    </tbody>
                  </table>
                </div>
              </.disclosure>
            </div>
          </.section>

          <.section
            id="questions"
            class="ixSection"
            title={dgettext("insights", "Unanswered customer questions")}
            description={dgettext("insights", "Reviews containing a concrete question that have not been answered.")}
          >
            <:status>
              <.attention
                n={length(@questions)}
                text={
                  if @questions != [],
                    do: dgettext("insights", "%{count} open", count: length(@questions)),
                    else: dgettext("insights", "All answered")
                }
              />
            </:status>
            <ul :if={@questions != []} class="ixRows">
              <li :for={qq <- Enum.take(@questions, 8)} class="ixRow">
                <div class="ixRowMain">
                  <div class="ixRowTitle">
                    <.link class="ixClamp2" navigate={"/reviews/#{qq["id"]}"}>{qq["question_text"] ||
                      dgettext("insights", "View question")}</.link>
                  </div>
                  <div class="ixRowMeta"><span>{qq["app_name"]}</span><span>{qq["rating"]}★</span></div>
                </div>
                <div class="ixRowSide">
                  <.link class="button secondary sm" navigate={"/reviews/#{qq["id"]}"}>{dgettext("insights", "Respond")}</.link>
                </div>
              </li>
            </ul>
            <.ix_empty
              :if={@questions == []}
              compact
              title={dgettext("insights", "No open questions")}
              body={dgettext("insights", "All detected customer questions have been answered.")}
            />
          </.section>

          <.section
            :if={@selected && @snapshot}
            id="decision-support"
            open={@app_param != ""}
            class="ixSection"
            title={dgettext("insights", "Decision support · %{app}", app: @selected.name)}
            description={dgettext("insights", "Summarizes review signals into product indicators you can prioritize.")}
          >
            <:status>
              <.status_pill
                tone={if @snapshot.product_debt.score >= 60, do: "warn", else: "neutral"}
                dot={@snapshot.product_debt.score >= 60}
              >
                {dgettext("insights", "Product debt %{score}", score: Format.int(@snapshot.product_debt.score, @locale))}
              </.status_pill>
            </:status>
            <div class="ixSectionPad ixDisclosureStack">
              <form :if={length(@allowed) > 1} phx-submit="select_app" class="ixInlineForm" id="analyst-app-form">
                <label for="analyst-app" class="ixInlineLabel">App</label>
                <select id="analyst-app" name="app">
                  <option :for={a <- @allowed} value={a.id} selected={a.id == @selected.id}>{a.name}</option>
                </select>
                <button class="button secondary sm">{dgettext("insights", "Show")}</button>
              </form>
              <.kpi_row label={dgettext("insights", "Product indicators")}>
                <.kpi_tile
                  label={dgettext("insights", "Product debt")}
                  value={Format.int(@snapshot.product_debt.score, @locale)}
                  unit="/100"
                  tone={if @snapshot.product_debt.score >= 60, do: "warn"}
                >
                  <:foot>{dgettext("insights", "higher = more unresolved problems")}</:foot>
                </.kpi_tile>
                <.kpi_tile
                  label={dgettext("insights", "Roadmap coverage")}
                  value={Format.pct(@snapshot.roadmap_impact.top3_coverage, @locale)}
                >
                  <:foot>{dgettext("insights", "of negative reviews covered by the top 3 feature requests")}</:foot>
                </.kpi_tile>
                <.kpi_tile
                  label={dgettext("insights", "Incident threshold")}
                  value={Format.int(@snapshot.adaptive_threshold.threshold, @locale)}
                >
                  <:foot>{dgettext("insights", "reviews needed before a cluster becomes an incident")}</:foot>
                </.kpi_tile>
              </.kpi_row>
              <div class="ixSplit even">
                <div>
                  <h3 class="ixMiniHead">{dgettext("insights", "Customer friction by stage")}</h3>
                  <% max_friction = Enum.max([1 | Enum.map(@snapshot.friction_map, &SQL.num(&1["count"]))]) %>
                  <ul :if={@snapshot.friction_map != []} class="ixBarList">
                    <li :for={r <- @snapshot.friction_map} class="ixBarRow">
                      <span class="ixBarLabel">{funnel_label(r["funnel_stage"], @locale)}</span>
                      <span class="ixBarValue"><strong>{Format.int(r["count"], @locale)}</strong>
                      · {dgettext("insights", "severity")} {Format.int(r["severity"], @locale)}</span>
                      <.meter
                        value={SQL.num(r["count"])}
                        max={max_friction}
                        tone={if SQL.num(r["severity"]) >= 60, do: "bad", else: "accent"}
                        label={
                          dgettext("insights", "%{stage}: %{count} reviews",
                            stage: funnel_label(r["funnel_stage"], @locale),
                            count: r["count"]
                          )
                        }
                      />
                    </li>
                  </ul>
                  <.ix_empty :if={@snapshot.friction_map == []} compact title={dgettext("insights", "No data")} />
                </div>
                <div>
                  <h3 class="ixMiniHead">{dgettext("insights", "Incidents by impact")}</h3>
                  <ul :if={@snapshot.issue_costs != []} class="ixBarList">
                    <li :for={i <- Enum.take(@snapshot.issue_costs, 8)} class="ixBarRow">
                      <.link class="ixBarLabel ixLink" navigate={"/intelligence/incidents/#{i["id"]}"}>{i["title"]}</.link>
                      <span class="ixBarValue"><strong>{Format.int(i["cost_score"], @locale)}</strong>/100</span>
                      <.meter
                        value={i["cost_score"]}
                        max={100}
                        tone={if i["cost_score"] >= 60, do: "bad", else: "warn"}
                        label={dgettext("insights", "Impact %{score} of 100", score: i["cost_score"])}
                      />
                    </li>
                  </ul>
                  <.ix_empty :if={@snapshot.issue_costs == []} compact title={dgettext("insights", "No active incidents")} />
                </div>
              </div>
            </div>
          </.section>

          <.section
            id="response-impact"
            class="ixSection"
            title={dgettext("insights", "Response effectiveness")}
            description={
              if(@selected, do: "#{@selected.name} · ", else: "") <>
                dgettext(
                  "insights",
                  "%{count} answered reviews with a later rating change. Observed correlations, not causal tests.",
                  count: @effectiveness.count
                )
            }
          >
            <:status>
              <.status_pill tone="neutral" dot={false}>{Format.int(@effectiveness.count, @locale)}</.status_pill>
            </:status>
            <div class="ixSectionPad ixDisclosureStack">
              <.effectiveness_table
                rows={@effectiveness.answer_ab}
                caption={dgettext("insights", "Response source")}
                key_label={&source_key/1}
                locale={@locale}
              />
              <.disclosure>
                <:summary>{dgettext("insights", "By response length (characters)")}</:summary>
                <.effectiveness_table
                  rows={@effectiveness.reply_length}
                  caption={dgettext("insights", "Length")}
                  locale={@locale}
                />
              </.disclosure>
              <.disclosure>
                <:summary>{dgettext("insights", "By response time")}</:summary>
                <.effectiveness_table
                  rows={@effectiveness.response_timing}
                  caption={dgettext("insights", "Response time")}
                  locale={@locale}
                />
              </.disclosure>
            </div>
          </.section>

          <.section
            id="stale-responses"
            class="ixSection"
            title={dgettext("insights", "Stale or contradictory responses")}
            description={dgettext("insights", "Published responses that contradict current facts or are out of date.")}
          >
            <:status>
              <.attention
                n={length(@stale)}
                text={
                  if @stale != [],
                    do: dgettext("insights", "%{count} to check", count: length(@stale)),
                    else: dgettext("insights", "All clear")
                }
              />
            </:status>
            <ul :if={@stale != []} class="ixRows">
              <li :for={r <- Enum.take(@stale, 10)} class="ixRow">
                <div class="ixRowMain">
                  <div class="ixRowTitle">
                    <.link navigate={"/reviews/#{r["review_id"]}"}>{r["title"] || dgettext("insights", "Untitled")}</.link>
                  </div>
                  <div class="ixRowMeta"><span>{r["app_name"]}</span><span>{r["rating"]}★</span></div>
                  <p :if={issues_text(r["issues_json"], @locale)} class="ixRowText">
                    {issues_text(r["issues_json"], @locale)}
                  </p>
                </div>
                <div class="ixRowSide">
                  <.pill :if={SQL.num(r["contradiction_score"]) > 0} tone="bad">
                    {dgettext("insights", "Contradiction")} {Format.int(r["contradiction_score"], @locale)}
                  </.pill>
                  <.pill :if={SQL.num(r["stale_score"]) > 0} tone="warn">
                    {dgettext("insights", "Stale")} {Format.int(r["stale_score"], @locale)}
                  </.pill>
                </div>
              </li>
            </ul>
            <.ix_empty
              :if={@stale == []}
              compact
              title={dgettext("insights", "No problematic responses")}
              body={dgettext("insights", "Published responses do not contradict current facts.")}
            />
          </.section>

          <.section
            id="knowledge"
            class="ixSection"
            title={dgettext("insights", "Knowledge base")}
            description={dgettext("insights", "Confirmed facts used in response drafts. Stale entries are flagged.")}
          >
            <:status>
              <.attention n={@stale_facts} text={dgettext("insights", "%{count} facts", count: length(@facts))} />
            </:status>
            <ul :if={@facts != []} class="ixRows">
              <li :for={fact <- @facts} class="ixRow">
                <div class="ixRowMain">
                  <p class="ixRowText ixRowTextStrong">{ReviewRelayWeb.IntelI18n.text(fact.value, @locale)}</p>
                  <div class="ixRowMeta">
                    <span>{fact.app_name || dgettext("insights", "All apps")}</span>
                    <span>{dgettext("insights", "Confidence")} {Format.int(fact.confidence, @locale)}</span>
                    <span :if={fact.updated_at}>{Format.relative(fact.updated_at, @locale)}</span>
                    <span :if={fact.expires_at}>{dgettext("insights", "expires")} {Format.date(fact.expires_at, @locale)}</span>
                  </div>
                </div>
                <div class="ixRowSide">
                  <.pill tone={if fact.status == "stale", do: "warn", else: "good"}>
                    {UILabels.workflow_state_label(fact.status, @locale)}
                  </.pill>
                  <details :if={@is_admin} class="menu">
                    <summary class="button secondary sm icon" aria-label={dgettext("insights", "More actions")}>⋯</summary>
                    <div class="menuPanel">
                      <button type="button" class="menuItem" phx-click="fact_reject" phx-value-id={fact.id}>{dgettext(
                        "insights",
                        "Mark invalid"
                      )}</button>
                    </div>
                  </details>
                </div>
                <.disclosure :if={@is_admin} class="plain">
                  <:summary>{dgettext("insights", "Provenance")}</:summary>
                  <dl class="ixKeyVals">
                    <div>
                      <dt>{dgettext("insights", "Key")}</dt><dd><code>{fact.fact_key}</code></dd>
                    </div>
                    <div>
                      <dt>{dgettext("insights", "Source")}</dt><dd>{UILabels.humanize(fact.source_type)}</dd>
                    </div>
                    <div :if={fact.verified_at}>
                      <dt>{dgettext("insights", "Verified")}</dt><dd>{Format.date_time(fact.verified_at, @locale)}</dd>
                    </div>
                  </dl>
                </.disclosure>
              </li>
            </ul>
            <.ix_empty
              :if={@facts == []}
              compact
              title={dgettext("insights", "No knowledge entries yet")}
              body={
                if @is_admin,
                  do: dgettext("insights", "Add verified facts under “Tools & settings” or create known issues.")
              }
            />
          </.section>

          <.section
            :if={@is_admin}
            id="analyst-tools"
            class="ixSection"
            title={dgettext("insights", "Tools & settings")}
            description={
              dgettext(
                "insights",
                "Maintain facts, simulate approval rules and deadlines, share evidence packs. Slack & Teams: Settings → API & webhooks."
              )
            }
          >
            <div class="ixSectionPad ixDisclosureStack">
              <.disclosure>
                <:summary>{dgettext("insights", "Add verified fact")}</:summary>
                <form phx-submit="fact_save" class="ixFormGrid" id="fact-form">
                  <label>App<select name="appId"><option value="">{dgettext("insights", "All apps")}</option><option
                    :for={a <- @allowed}
                    value={a.id}
                  >
                    {a.name}
                  </option></select></label>
                  <label>{dgettext("insights", "Internal key")}<input
                    name="factKey"
                    required
                    placeholder="support.response_time"
                  /></label>
                  <label>{dgettext("insights", "Confidence (0–100)")}<input
                    name="confidence"
                    type="number"
                    min="0"
                    max="100"
                    value="100"
                  /></label>
                  <label>
                    {dgettext("insights", "Expires at")}
                    <span class="fieldOptional">({dgettext("insights", "optional")})</span><input
                      name="expiresAt"
                      type="datetime-local"
                    />
                  </label>
                  <label class="spanAll">
                    {dgettext("insights", "Fact")}<textarea
                      name="value"
                      required
                      placeholder={dgettext("insights", "e.g. Support replies within 24 hours on business days.")}
                    ></textarea>
                  </label>
                  <div class="spanAll"><button class="button">{dgettext("insights", "Save fact")}</button></div>
                </form>
              </.disclosure>
              <.disclosure>
                <:summary>{dgettext("insights", "Simulate approval rule")}</:summary>
                <form phx-submit="policy_sim" class="ixFormGrid" id="policy-sim-form">
                  <label>App<select name="appId"><option value="">{dgettext("insights", "All apps")}</option><option
                    :for={a <- @allowed}
                    value={a.id}
                  >
                    {a.name}
                  </option></select></label>
                  <label>{dgettext("insights", "Min rating")}<input name="minRating" type="number" min="1" max="5" /></label>
                  <label>{dgettext("insights", "Max rating")}<input name="maxRating" type="number" min="1" max="5" /></label>
                  <label>{dgettext("insights", "Churn risk from")}<input name="churnMin" type="number" min="0" max="100" /></label>
                  <label>{dgettext("insights", "Severity from")}<input name="severityMin" type="number" min="0" max="100" /></label>
                  <label>{dgettext("insights", "Period in days")}<input
                    name="days"
                    type="number"
                    min="1"
                    max="365"
                    value="90"
                  /></label>
                  <label class="checkRow"><input type="checkbox" name="billing" value="1" /> {dgettext(
                    "insights",
                    "Billing-related reviews only"
                  )}</label>
                  <label class="checkRow"><input type="checkbox" name="requireAdmin" value="1" checked /> {dgettext(
                    "insights",
                    "Simulate admin approval"
                  )}</label>
                  <div class="spanAll">
                    <button class="button">{dgettext("insights", "Run historical simulation")}</button>
                  </div>
                </form>
              </.disclosure>
              <.disclosure>
                <:summary>{dgettext("insights", "Calculate SLA scenario")}</:summary>
                <form phx-submit="sla_sim" class="ixFormGrid" id="sla-sim-form">
                  <label>App<select name="appId" required><option :for={a <- @allowed} value={a.id}>{a.name}</option></select></label>
                  <label>{dgettext("insights", "Target hours")}<input name="hours" type="number" min="1" value="12" /></label>
                  <label>{dgettext("insights", "Severity from")}<input name="severityMin" type="number" min="0" max="100" /></label>
                  <label>{dgettext("insights", "Churn risk from")}<input name="churnMin" type="number" min="0" max="100" /></label>
                  <label class="checkRow spanAll"><input name="billingOnly" type="checkbox" value="1" /> {dgettext(
                    "insights",
                    "Billing-related reviews only"
                  )}</label>
                  <div class="spanAll"><button class="button">{dgettext("insights", "Calculate scenario")}</button></div>
                </form>
              </.disclosure>
              <.disclosure :if={@simulations != []}>
                <:summary>{dgettext("insights", "Simulation history")}</:summary>
                <:meta>{Format.int(length(@simulations), @locale)}</:meta>
                <ul class="ixRows">
                  <li :for={s <- @simulations} class="ixRow">
                    <div class="ixRowMain">
                      <div class="ixRowTitle">{UILabels.humanize(s.simulation_type)}</div>
                      <div class="ixRowMeta">
                        <span>{Format.date_time(s.created_at, @locale)}</span>
                        <span :for={{k, v} <- simulation_entries(s.result_json)}>
                          {UILabels.humanize(k)}: {if is_number(v),
                            do: if(is_integer(v), do: Format.int(v, @locale), else: Format.num(v, @locale, 2)),
                            else: v}
                        </span>
                      </div>
                    </div>
                  </li>
                </ul>
              </.disclosure>
              <.disclosure>
                <:summary>{dgettext("insights", "Share evidence pack")}</:summary>
                <:meta :if={@packs != []}>{Format.int(length(@packs), @locale)}</:meta>
                <form :if={@packs != []} phx-submit="share" class="ixFormGrid" id="share-form">
                  <label class="span2">
                    {dgettext("insights", "Evidence pack")}
                    <select name="evidencePackId" required>
                      <option :for={p <- @packs} value={p.id}>
                        {p.app_name || dgettext("insights", "All apps")} · {p.title} · {Format.date(p.created_at, @locale)}
                      </option>
                    </select>
                  </label>
                  <label>
                    {dgettext("insights", "Password")}
                    <span class="fieldOptional">({dgettext("insights", "optional")})</span><input
                      name="password"
                      type="password"
                      autocomplete="new-password"
                    />
                  </label>
                  <label>
                    {dgettext("insights", "Expires at")}
                    <span class="fieldOptional">({dgettext("insights", "optional")})</span><input
                      name="expiresAt"
                      type="datetime-local"
                    />
                  </label>
                  <div class="spanAll ixActions">
                    <button class="button" name="action" value="share_create">{dgettext("insights", "Create share link")}</button>
                    <button
                      class="button danger"
                      name="action"
                      value="share_revoke"
                      data-confirm={dgettext("insights", "Revoke all share links for this evidence pack?")}
                    >{dgettext("insights", "Revoke all links for this pack")}</button>
                  </div>
                </form>
                <.ix_empty :if={@packs == []} compact title={dgettext("insights", "No evidence packs yet")}>
                  {dgettext("insights", "Create evidence packs on ")}<.link navigate="/intelligence?tab=incidents">{dgettext("insights", "Issues & releases")}</.link>.
                </.ix_empty>
              </.disclosure>
            </div>
          </.section>
        <% end %>
      </div>
    </Layouts.app>
    """
  end
end
