defmodule MetriOwl.Insights.APIOperations do
  @moduledoc """
  API operations of the insights area (REST `/api/v1/insights/…`, `/api/v1/analyst/…` and MCP), see
  `MetriOwl.Public.Operations`: the analytics overview and reports (`/analytics`) and the analyst page
  (`/intelligence/analyst`). Asking the analyst stays the existing MCP tool `product_analyst`.

  Reads need `analytics:read` and only see the apps the user may access; recalculations, facts, simulations and
  evidence share links need `analytics:manage` (admins) and run through `MetriOwl.Insights.AnalystActions`, the same
  role-checked functions the pages use. Generated texts are German when stored; `locale: "en"` (default) translates
  them like the pages do.
  """

  alias MetriOwl.Insights.{
    AnalystActions,
    AnalystData,
    AnalyticsData,
    InsightEngine,
    Predictive,
    ProductAnalyst,
    SQL
  }

  alias MetriOwl.Public.{APIJSON, Operation}

  @read ["analytics:read"]
  @manage ["analytics:manage"]

  def operations do
    [
      read(
        name: "insights_overview_get",
        path: "/v1/insights/overview",
        summary: "Analytics overview: trends, review and response metrics per period, weekly ratings, open incidents",
        description:
          "With `app_id` every figure covers only that app (capability `insights-app-filter`); apps the caller " <>
            "cannot access are 404. `period=1` (capability `last-day`) is the last report day of the stores (`day`).",
        input: obj(%{period: %{type: "integer", enum: [1, 7, 30, 90]}, app_id: str(200), locale: locale()}),
        run: &__MODULE__.overview/2
      ),
      read(
        name: "insights_report_list",
        path: "/v1/insights/reports",
        summary: "Generated reports (weekly voice of customer, management summaries, release reviews, …)",
        paginated?: true,
        input: obj(%{type: str(100), appId: str(200), locale: locale()}),
        run: &__MODULE__.reports/2
      ),
      read(
        name: "insights_fix_verification_list",
        path: "/v1/insights/fix-verification",
        summary: "Known issues marked fixed and whether the reviews confirm the fix",
        input: obj(%{}),
        run: &__MODULE__.fix_verification/2
      ),
      read(
        name: "insights_app_health_list",
        path: "/v1/insights/app-health",
        summary: "App health scores (lowest first)",
        input: obj(%{locale: locale()}),
        run: &__MODULE__.app_health/2
      ),
      read(
        name: "insights_release_risk_list",
        path: "/v1/insights/release-risks",
        summary: "Release risk scores (highest first)",
        input: obj(%{locale: locale()}),
        run: &__MODULE__.release_risks/2
      ),
      read(
        name: "insights_unanswered_question_list",
        path: "/v1/insights/unanswered-questions",
        summary: "Unanswered reviews that ask a question, most severe first",
        paginated?: true,
        input: obj(%{}),
        run: &__MODULE__.questions/2
      ),
      read(
        name: "insights_stale_response_list",
        path: "/v1/insights/stale-responses",
        summary: "Published responses flagged as stale or contradicting a known issue",
        input: obj(%{locale: locale()}),
        run: &__MODULE__.stale_responses/2
      ),
      read(
        name: "insights_response_effectiveness_get",
        path: "/v1/insights/response-effectiveness",
        summary: "Observed rating change after responses by source, length and timing",
        input: obj(%{appId: str(200), locale: locale()}),
        run: &__MODULE__.effectiveness/2
      ),
      read(
        name: "insights_app_snapshot_get",
        path: "/v1/insights/apps/:app_id/snapshot",
        summary: "Issue costs, product debt, roadmap impact, friction map and incident threshold of an app",
        input: obj(%{app_id: str(200), locale: locale()}, ["app_id"]),
        run: &__MODULE__.snapshot/2
      ),
      read(
        name: "insights_rating_distribution_get",
        path: "/v1/insights/apps/:app_id/rating-distribution",
        summary:
          "Number of reviews per star rating (1 to 5) of an app on the last report day or in the last 7, 30, 90 or 365 days",
        description:
          "Reviews counted by their store date. `total` is the sum of the five counts. Apps the caller cannot " <>
            "access are 404. `period=1` (capability `last-day`) is the last report day of the stores (`day`).",
        input: obj(%{app_id: str(200), period: %{type: "integer", enum: [1, 7, 30, 90, 365]}}, ["app_id"]),
        run: &__MODULE__.rating_distribution/2
      ),
      read(
        name: "analyst_review_search",
        path: "/v1/analyst/reviews",
        summary: "Search reviews in natural language (the analyst's search mode): plan and matching reviews",
        input: obj(%{q: str(1000), maxResults: %{type: "integer", minimum: 1, maximum: 200}}, ["q"]),
        run: &__MODULE__.search/2
      ),
      read(
        name: "analyst_fact_list",
        path: "/v1/analyst/facts",
        summary: "Knowledge facts (active and proposed) of the accessible apps",
        input: obj(%{}),
        run: &__MODULE__.facts/2
      ),
      Operation.new(
        name: "analyst_simulation_list",
        method: :get,
        path: "/v1/analyst/simulations",
        permissions: @read,
        min_role: "admin",
        summary: "Latest approval-policy and SLA simulations (admins)",
        input: obj(%{}),
        run: &__MODULE__.simulations/2
      ),
      manage(
        name: "insights_reports_run",
        method: :post,
        path: "/v1/insights/reports/run",
        summary: "Recalculate insights and reports now",
        run: &__MODULE__.reports_run/2
      ),
      manage(
        name: "analyst_refresh",
        method: :post,
        path: "/v1/analyst/refresh",
        summary: "Recalculate knowledge graph, predictive intelligence and governance",
        run: &__MODULE__.refresh/2
      ),
      manage(
        name: "analyst_fact_create",
        method: :post,
        path: "/v1/analyst/facts",
        summary: "Save a manual knowledge fact (same key updates it)",
        input:
          obj(
            %{
              factKey: str(200),
              value: str(5000),
              appId: str(200),
              sourceId: str(200),
              confidence: %{type: "number", minimum: 0, maximum: 100},
              expiresAt: %{type: "string", format: "date-time"}
            },
            ["factKey", "value"]
          ),
        run: &__MODULE__.fact_create/2
      ),
      manage(
        name: "analyst_fact_reject",
        method: :post,
        path: "/v1/analyst/facts/:id/reject",
        summary: "Reject a knowledge fact",
        idempotent?: true,
        input: obj(%{id: str(200)}, ["id"]),
        run: &__MODULE__.fact_reject/2
      ),
      manage(
        name: "analyst_approval_policy_simulate",
        method: :post,
        path: "/v1/analyst/simulations/approval-policy",
        summary: "Simulate an approval policy on the history of the last days",
        input:
          obj(%{
            appId: str(200),
            minRating: rating(),
            maxRating: rating(),
            billing: bool(),
            churnMin: number(),
            severityMin: number(),
            requireAdmin: bool(),
            days: %{type: "integer", minimum: 1, maximum: 365}
          }),
        run: &__MODULE__.policy_simulation/2
      ),
      manage(
        name: "analyst_sla_simulate",
        method: :post,
        path: "/v1/analyst/simulations/sla",
        summary: "Simulate a response SLA on the history of the last days",
        input:
          obj(
            %{
              appId: str(200),
              hours: %{type: "number", minimum: 1, maximum: 8760},
              billingOnly: bool(),
              churnMin: number(),
              severityMin: number(),
              days: %{type: "integer", minimum: 1, maximum: 365}
            },
            ["appId"]
          ),
        run: &__MODULE__.sla_simulation/2
      ),
      manage(
        name: "analyst_evidence_share_create",
        method: :post,
        path: "/v1/analyst/evidence-packs/:id/shares",
        summary: "Create a password-protected share link for an evidence pack",
        input:
          obj(
            %{
              id: str(200),
              password: %{type: "string", maxLength: 500, writeOnly: true},
              expiresAt: %{type: "string", format: "date-time"}
            },
            ["id", "password"]
          ),
        run: &__MODULE__.share_create/2
      ),
      manage(
        name: "analyst_evidence_share_revoke",
        method: :delete,
        path: "/v1/analyst/evidence-packs/:id/shares",
        summary: "Revoke every share link of an evidence pack",
        destructive?: true,
        idempotent?: true,
        input: obj(%{id: str(200)}, ["id"]),
        run: &__MODULE__.share_revoke/2
      )
    ]
  end

  # -- helpers --------------------------------------------------------------------------------------------------------

  defp str(max), do: %{type: "string", maxLength: max}
  defp bool, do: %{type: "boolean"}
  defp number, do: %{type: "number", minimum: 0, maximum: 100}
  defp rating, do: %{type: "integer", minimum: 1, maximum: 5}
  defp locale, do: %{type: "string", enum: ["de", "en"], description: "Language of generated texts (default en)"}

  defp obj(props, required \\ []),
    do: %{type: "object", properties: props, required: required, additionalProperties: false}

  defp read(opts), do: Operation.new([permissions: @read, read_only?: true, method: :get] ++ opts)
  defp manage(opts), do: Operation.new([permissions: @manage, min_role: "admin", read_only?: false] ++ opts)

  defp lang(input), do: input["locale"] || "en"
  defp localized(value, locale), do: value |> APIJSON.clean() |> MetriOwlWeb.IntelI18n.value(locale)

  defp apps(actor), do: AnalystData.apps(actor.tenant_id, actor)
  defp app_ids(actor), do: actor |> apps() |> Enum.map(& &1.id)

  # SQL rows carry stored JSON columns as text (`…_json`); answers carry them decoded without the suffix.
  defp decode_json(row) when is_map(row) do
    Map.new(row, fn {key, value} ->
      text = to_string(key)

      if String.ends_with?(text, "_json") and is_binary(value),
        do: {String.replace_suffix(text, "_json", ""), SQL.decode(value, nil)},
        else: {key, value}
    end)
  end

  defp params(input), do: Map.new(input, fn {k, v} -> {k, if(is_boolean(v), do: to_string(v), else: v)} end)

  # -- reads ----------------------------------------------------------------------------------------------------------

  @doc false
  def overview(actor, input) do
    case overview_app_ids(actor, input["app_id"]) do
      nil -> {:error, :not_found}
      ids -> overview(actor, input, ids)
    end
  end

  # All accessible apps, or only the one asked for (nil when it is not accessible).
  defp overview_app_ids(actor, app_id) when app_id in [nil, ""], do: app_ids(actor)
  defp overview_app_ids(actor, app_id), do: if(app_id in app_ids(actor), do: [app_id])

  defp overview(actor, input, ids) do
    period = input["period"] || 30
    visible = MapSet.new(ids)

    trends =
      actor.tenant_id
      |> MetriOwl.Intelligence.Analytics.detect_trends()
      |> Enum.filter(&MapSet.member?(visible, &1.app_id))
      |> Enum.sort_by(&if(&1.severity == "critical", do: 0, else: 1))

    day = last_day(actor, period)
    {bucket_days, buckets} = AnalyticsData.buckets(period, day || Date.utc_today())

    metrics =
      MetriOwl.Intelligence.Analytics.page_data(
        actor.tenant_id,
        ids,
        period,
        Enum.map(buckets, &%{from: &1.from_ms, to: &1.to_ms}),
        day: day
      )

    %{weekly: weekly, incidents: incidents} = AnalyticsData.weekly_and_incidents(actor.tenant_id, ids)

    %{
      period: period,
      bucket_days: bucket_days,
      buckets: Enum.map(buckets, &%{from: &1.from, to: &1.to}),
      trends: trends,
      metrics: metrics,
      weekly_ratings:
        weekly
        |> Enum.map(fn {{app_id, weeks_ago}, row} ->
          %{app_id: app_id, weeks_ago: weeks_ago, average: row.avg, count: row.n}
        end)
        |> Enum.sort_by(&{&1.app_id, &1.weeks_ago}),
      open_incidents: Enum.map(incidents, fn {app_id, n} -> %{app_id: app_id, count: n} end)
    }
    |> with_day(day)
    |> localized(lang(input))
    |> then(&{:ok, &1})
  end

  # `period=1` is the same day as in the sales figures, so that every section of the apps shows one day.
  defp last_day(actor, 1), do: MetriOwl.Sales.Home.last_day(actor)
  defp last_day(_actor, _period), do: nil

  defp with_day(answer, nil), do: answer
  defp with_day(answer, day), do: Map.put(answer, :day, day)

  @doc false
  def reports(actor, input) do
    case app_ids(actor) do
      [] ->
        {:ok, []}

      ids ->
        admin? = MetriOwl.Actor.admin?(actor)

        actor.tenant_id
        |> InsightEngine.list_reports(500, ids)
        |> Enum.filter(fn report ->
          # Team quality reports are shown to admins only (team tab).
          (is_nil(input["type"]) or report["type"] == input["type"]) and
            (is_nil(input["appId"]) or report["app_id"] == input["appId"]) and
            (report["type"] != "team_quality" or admin?)
        end)
        |> Enum.map(&decode_json/1)
        |> localized(lang(input))
        |> then(&{:ok, &1})
    end
  end

  @doc false
  def fix_verification(actor, _input) do
    case app_ids(actor) do
      [] -> {:ok, []}
      ids -> {:ok, Enum.map(AnalyticsData.fixed_known_issues(actor.tenant_id, ids), &decode_json/1)}
    end
  end

  @doc false
  def app_health(actor, input),
    do: rows(Predictive.health_list(actor.tenant_id, app_ids(actor)), input)

  @doc false
  def release_risks(actor, input),
    do: rows(Predictive.release_risk_list(actor.tenant_id, app_ids(actor)), input)

  @doc false
  def stale_responses(actor, input),
    do: rows(Predictive.stale_responses(actor.tenant_id, app_ids(actor)), input)

  defp rows(rows, input), do: {:ok, rows |> Enum.map(&decode_json/1) |> localized(lang(input))}

  @doc false
  def questions(actor, _input),
    do: {:ok, Predictive.unanswered_question_queue(actor.tenant_id, 500, app_ids(actor))}

  @doc false
  def effectiveness(actor, input) do
    ids = app_ids(actor)

    selected =
      case input["appId"] do
        nil -> {:ok, ids}
        id -> if id in ids, do: {:ok, [id]}, else: {:error, :not_found}
      end

    with {:ok, scope} <- selected do
      {:ok, actor.tenant_id |> Predictive.response_effectiveness(scope, lang(input)) |> localized(lang(input))}
    end
  end

  @doc false
  def snapshot(actor, %{"app_id" => app_id} = input) do
    if app_id in app_ids(actor) do
      snapshot = ProductAnalyst.snapshot_for_app(actor.tenant_id, app_id)

      snapshot
      |> Map.new(fn
        {key, list} when is_list(list) -> {key, Enum.map(list, &decode_json/1)}
        {key, %{} = map} -> {key, decode_json(map)}
        pair -> pair
      end)
      |> localized(lang(input))
      |> then(&{:ok, &1})
    else
      {:error, :not_found}
    end
  end

  @doc false
  def rating_distribution(actor, %{"app_id" => app_id} = input) do
    if app_id in app_ids(actor) do
      days = input["period"] || 30
      day = last_day(actor, days)

      counts =
        if day,
          do: AnalyticsData.rating_distribution_on(actor.tenant_id, app_id, day),
          else: AnalyticsData.rating_distribution(actor.tenant_id, app_id, days)

      {:ok,
       %{
         app_id: app_id,
         period: days,
         total: counts |> Map.values() |> Enum.sum(),
         ratings: Enum.map(5..1//-1, &%{rating: &1, count: Map.fetch!(counts, &1)})
       }
       |> with_day(day)}
    else
      {:error, :not_found}
    end
  end

  @doc false
  def search(actor, %{"q" => q} = input) do
    result =
      ProductAnalyst.search_reviews(actor.tenant_id, String.trim(q), app_ids(actor), input["maxResults"] || 100,
        user_id: actor.user_id
      )

    {:ok, %{plan: result.plan, reviews: Enum.map(result.reviews, &decode_json/1)}}
  end

  @doc false
  def facts(actor, _input), do: {:ok, AnalystData.facts(actor, apps(actor))}

  @doc false
  def simulations(actor, _input) do
    {:ok,
     actor
     |> AnalystData.simulations()
     |> Enum.map(fn run -> run |> APIJSON.clean() |> decode_json() end)}
  end

  # -- admin actions --------------------------------------------------------------------------------------------------

  @doc false
  def reports_run(actor, _input), do: AnalystActions.run_insights(actor)

  @doc false
  def refresh(actor, _input), do: AnalystActions.refresh(actor)

  @doc false
  def fact_create(actor, input) do
    case AnalystActions.save_fact(actor, params(input)) do
      {:ok, id} -> {:created, %{id: id}}
      other -> other
    end
  end

  @doc false
  def fact_reject(actor, %{"id" => id}) do
    case AnalystActions.reject_fact(actor, id) do
      {:ok, :not_found} -> {:error, :not_found}
      {:ok, :rejected} -> {:ok, %{id: id, status: "rejected"}}
      other -> other
    end
  end

  @doc false
  def policy_simulation(actor, input), do: AnalystActions.policy_simulation(actor, params(input))

  @doc false
  def sla_simulation(actor, input), do: AnalystActions.sla_simulation(actor, params(input))

  @doc false
  def share_create(actor, %{"id" => id} = input) do
    params = input |> Map.delete("id") |> Map.put("evidencePackId", id)

    case AnalystActions.create_share(actor, params) do
      {:ok, url} -> {:created, %{evidence_pack_id: id, url: url}}
      other -> other
    end
  end

  @doc false
  def share_revoke(actor, %{"id" => id}) do
    with {:ok, count} <- AnalystActions.revoke_shares(actor, %{"evidencePackId" => id}),
         do: {:ok, %{evidence_pack_id: id, revoked: count}}
  end
end
