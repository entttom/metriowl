defmodule ReviewRelay.Insights.ProductAnalyst do
  @moduledoc """
  Product analyst (port of `src/lib/product-analyst.ts`): natural-language review search (a safe JSON filter plan from
  the AI with a deterministic regex fallback, never SQL), analyst answers with evidence filtered to supplied ids, and
  historical policy/SLA simulations. Every function takes the accessible app ids; nothing reads outside them.

  The AI client is `ReviewRelay.AI.OpenAI.respond/4` (budget, privacy redaction and model selection live there); tests can
  swap it with `Application.put_env(:reviewrelay, :insights_ai, FakeModule)`.
  """

  import ReviewRelay.Insights.SQL, only: [rows: 1, scalar: 1, num: 1]

  alias ReviewRelay.Insights.{Predictive, SQL}
  alias ReviewRelay.Repo

  @plan_instructions "Convert a natural-language request for mobile app reviews into a SAFE JSON filter plan. Never output SQL. Allowed keys only: appId,minRating,maxRating,territory,version,source,since,until,keywords,churnMin,billing,question,status. source may be app_store or google_play. Dates must be ISO-8601. Resolve app names only from the supplied app list. Return JSON only."

  @countries [
    {"deutschland", "DE"},
    {"germany", "DE"},
    {"österreich", "AT"},
    {"austria", "AT"},
    {"schweiz", "CH"},
    {"switzerland", "CH"},
    {"italien", "IT"},
    {"italy", "IT"},
    {"frankreich", "FR"},
    {"france", "FR"},
    {"usa", "US"},
    {"unitedstates", "US"},
    {"uk", "GB"}
  ]

  defp ai, do: Application.get_env(:reviewrelay, :insights_ai, ReviewRelay.AI.OpenAI)

  # ------------------------------------------------------------------ JSON parsing

  @doc "Lenient JSON parse of an AI answer (strips code fences, falls back to the outermost `{…}`)."
  def parse_json(raw) do
    text =
      raw
      |> to_string()
      |> String.trim()
      |> then(&Regex.replace(~r/^```(?:json)?\s*/i, &1, ""))
      |> then(&Regex.replace(~r/\s*```$/, &1, ""))

    case Jason.decode(text) do
      {:ok, value} ->
        {:ok, value}

      _ ->
        with {start, _} <- :binary.match(text, "{"),
             [_ | _] = ends <- :binary.matches(text, "}"),
             {stop, _} = List.last(ends),
             true <- stop > start,
             {:ok, value} <- Jason.decode(binary_part(text, start, stop - start + 1)) do
          {:ok, value}
        else
          _ -> :error
        end
    end
  end

  # ------------------------------------------------------------------ plans

  @doc "Sanitises a raw plan (AI output merged over the fallback) to the allowed keys and value ranges."
  def clean_plan(raw, allowed_app_ids) when is_map(raw) do
    plan = %{}

    plan =
      case raw["appId"] do
        id when id not in [nil, false, ""] ->
          if to_string(id) in allowed_app_ids, do: Map.put(plan, "appId", to_string(id)), else: plan

        _ ->
          plan
      end

    min = js_number(raw, "minRating")
    max = js_number(raw, "maxRating")
    plan = if is_number(min) and min >= 1 and min <= 5, do: Map.put(plan, "minRating", min), else: plan
    plan = if is_number(max) and max >= 1 and max <= 5, do: Map.put(plan, "maxRating", max), else: plan

    plan =
      put_truthy(plan, "territory", raw["territory"], &(&1 |> to_string() |> String.upcase() |> String.slice(0, 3)))

    plan = put_truthy(plan, "version", raw["version"], &(&1 |> to_string() |> String.slice(0, 80)))
    plan = if raw["source"] in ["app_store", "google_play"], do: Map.put(plan, "source", raw["source"]), else: plan
    plan = put_date(plan, "since", raw["since"])
    plan = put_date(plan, "until", raw["until"])

    plan =
      if is_list(raw["keywords"]) do
        keywords =
          raw["keywords"]
          |> Enum.map(&(&1 |> js_string() |> String.trim() |> String.downcase()))
          |> Enum.filter(&(String.length(&1) >= 2))
          |> Enum.uniq()
          |> Enum.take(8)

        Map.put(plan, "keywords", keywords)
      else
        plan
      end

    churn = js_number(raw, "churnMin")
    plan = if is_number(churn) and churn >= 0 and churn <= 100, do: Map.put(plan, "churnMin", churn), else: plan
    plan = if is_boolean(raw["billing"]), do: Map.put(plan, "billing", raw["billing"]), else: plan
    plan = if is_boolean(raw["question"]), do: Map.put(plan, "question", raw["question"]), else: plan
    put_truthy(plan, "status", raw["status"], &(&1 |> to_string() |> String.slice(0, 50)))
  end

  def clean_plan(_raw, _allowed), do: %{}

  defp put_truthy(plan, key, value, fun) when value not in [nil, false, "", 0], do: Map.put(plan, key, fun.(value))
  defp put_truthy(plan, _key, _value, _fun), do: plan

  defp put_date(plan, key, value) when value not in [nil, false, ""] do
    case SQL.parse_time(js_string(value)) do
      nil -> plan
      time -> Map.put(plan, key, SQL.js_iso(time))
    end
  end

  defp put_date(plan, _key, _value), do: plan

  # `Number(x)`: missing → NaN (nil), null → 0, numeric strings parse, anything else NaN.
  defp js_number(raw, key) do
    case Map.fetch(raw, key) do
      :error -> nil
      {:ok, nil} -> 0
      {:ok, true} -> 1
      {:ok, false} -> 0
      {:ok, n} when is_number(n) -> n
      {:ok, s} when is_binary(s) -> parse_number(String.trim(s))
      {:ok, _} -> nil
    end
  end

  defp parse_number(""), do: 0

  defp parse_number(s) do
    case Float.parse(s) do
      {f, ""} -> if f == trunc(f), do: trunc(f), else: f
      _ -> nil
    end
  end

  defp js_string(value) when is_binary(value), do: value
  defp js_string(value) when is_number(value) or is_boolean(value), do: to_string(value)
  defp js_string(nil), do: "null"
  defp js_string(value), do: Jason.encode!(value)

  @doc "Deterministic plan from the query text (used when the AI is unavailable and as base for the AI plan)."
  def fallback_plan(query, allowed_apps) do
    q = String.downcase(query)
    plan = %{"keywords" => []}

    plan =
      Enum.reduce(allowed_apps, plan, fn app, plan ->
        if String.contains?(q, String.downcase(app.name)), do: Map.put(plan, "appId", app.id), else: plan
      end)

    plan =
      case Regex.run(~r/([1-5])\s*(?:-|bis|to)\s*([1-5])\s*(?:stern|star)/u, q) do
        [_, a, b] ->
          Map.merge(plan, %{"minRating" => String.to_integer(a), "maxRating" => String.to_integer(b)})

        _ ->
          case Regex.run(~r/([1-5])\s*(?:stern|star)/u, q) do
            [_, a] -> Map.merge(plan, %{"minRating" => String.to_integer(a), "maxRating" => String.to_integer(a)})
            _ -> plan
          end
      end

    plan =
      case Regex.run(~r/(?:version|v)\s*([0-9]+(?:\.[0-9A-Za-z-]+)*)/u, q) do
        [_, version] -> Map.put(plan, "version", version)
        _ -> plan
      end

    plan =
      case Regex.run(~r/(?:letzten|last)\s*(\d{1,3})\s*(?:tage|days)/u, q) do
        [_, days] -> Map.put(plan, "since", SQL.js_iso(SQL.days_ago(String.to_integer(days))))
        _ -> plan
      end

    plan =
      Enum.reduce(@countries, plan, fn {name, code}, plan ->
        if String.contains?(q, name), do: Map.put(plan, "territory", code), else: plan
      end)

    plan = if Regex.match?(~r/google play|android/u, q), do: Map.put(plan, "source", "google_play"), else: plan
    plan = if Regex.match?(~r/app store|ios|apple/u, q), do: Map.put(plan, "source", "app_store"), else: plan

    plan =
      if Regex.match?(~r/kündig|churn|deinstall|uninstall|cancel/u, q), do: Map.put(plan, "churnMin", 50), else: plan

    plan =
      if Regex.match?(~r/abo|billing|zahlung|subscription|payment|refund|rückerstatt/u, q),
        do: Map.put(plan, "billing", true),
        else: plan

    plan = if Regex.match?(~r/frage|question|fragt|asks/u, q), do: Map.put(plan, "question", true), else: plan

    quoted =
      ~r/["„“]([^"„“]{2,80})["„“]/u
      |> Regex.scan(query)
      |> Enum.map(fn [_, phrase] -> String.downcase(phrase) end)

    if quoted != [], do: Map.put(plan, "keywords", quoted), else: plan
  end

  defp allowed_apps(app_ids) do
    Repo.query!("SELECT id,name FROM apps WHERE id=ANY($1) ORDER BY created_at", [app_ids])
    |> rows()
    |> Enum.map(&%{id: &1["id"], name: &1["name"]})
  end

  @doc "Filter plan for a review search (AI plan merged over the fallback, sanitised)."
  def plan_review_query(tenant_id, query, allowed_app_ids, opts \\ []) do
    apps = SQL.run(tenant_id, fn -> allowed_apps(allowed_app_ids) end)
    fallback = fallback_plan(query, apps)

    input =
      "Today: #{SQL.js_iso(SQL.now())}\nAllowed apps: #{Jason.encode!(Enum.map(apps, &%{id: &1.id, name: &1.name}))}\nRequest: #{query}"

    with true <- ai().configured?(tenant_id),
         {:ok, %{text: text}} <-
           ai().respond(
             tenant_id,
             "review_query_plan",
             %{instructions: @plan_instructions, input: input, max_output_tokens: 400},
             opts
           ),
         {:ok, %{} = parsed} <- parse_json(if(text in [nil, ""], do: "{}", else: text)) do
      clean_plan(Map.merge(fallback, parsed), allowed_app_ids)
    else
      _ -> fallback
    end
  rescue
    _ -> fallback_plan(query, SQL.run(tenant_id, fn -> allowed_apps(allowed_app_ids) end))
  end

  @doc "Natural-language review search over the accessible apps. Returns `%{plan, reviews}`."
  def search_reviews(tenant_id, query, allowed_app_ids, limit \\ 100, opts \\ [])

  def search_reviews(_tenant_id, _query, [], _limit, _opts), do: %{plan: %{}, reviews: []}

  def search_reviews(tenant_id, query, allowed_app_ids, limit, opts) do
    plan = plan_review_query(tenant_id, query, allowed_app_ids, opts)
    %{plan: plan, reviews: SQL.run(tenant_id, fn -> run_plan(plan, allowed_app_ids, limit) end)}
  end

  defp run_plan(plan, allowed_app_ids, limit) do
    truthy = fn key -> if plan[key] in [nil, false, 0, ""], do: nil, else: plan[key] end

    rows(
      Repo.query!(
        """
        SELECT r.id,r.app_id,a.name app_name,r.rating,r.title,r.body,r.territory,r.app_version,r.source,r.status,COALESCE(r.apple_created_at,r.created_at) review_date,i.churn_risk,i.billing_sensitive,i.severity_score,i.resolution_score,v.inferred_platform,v.devices_json,v.funnel_stage,v.question_text,v.baseline_anomaly_score,v.country_anomaly_score
        FROM reviews r JOIN apps a ON a.id=r.app_id LEFT JOIN review_insights i ON i.review_id=r.id LEFT JOIN review_v7_insights v ON v.review_id=r.id
        WHERE r.app_id=ANY($1)
          AND ($2::text IS NULL OR r.app_id=$2)
          AND ($3::float8 IS NULL OR r.rating>=$3)
          AND ($4::float8 IS NULL OR r.rating<=$4)
          AND ($5::text IS NULL OR UPPER(COALESCE(r.territory,''))=$5)
          AND ($6::text IS NULL OR r.app_version=$6)
          AND ($7::text IS NULL OR r.source=$7)
          AND ($8::timestamp IS NULL OR COALESCE(r.apple_created_at,r.created_at)>=$8)
          AND ($9::timestamp IS NULL OR COALESCE(r.apple_created_at,r.created_at)<$9)
          AND ($10::text IS NULL OR r.status=$10)
          AND ($11::float8 IS NULL OR COALESCE(i.churn_risk,0)>=$11)
          AND ($12::boolean IS NULL OR COALESCE(i.billing_sensitive,false)=$12)
          AND ($13::boolean IS NULL OR COALESCE(v.question_detected,false)=$13)
          AND NOT EXISTS(SELECT 1 FROM unnest($14::text[]) k WHERE LOWER(COALESCE(r.title,'') || ' ' || COALESCE(r.body,'')) NOT LIKE '%' || k || '%')
        ORDER BY COALESCE(i.severity_score,0) DESC,COALESCE(r.apple_created_at,r.created_at) DESC LIMIT $15
        """,
        [
          allowed_app_ids,
          truthy.("appId"),
          float_or_nil(truthy.("minRating")),
          float_or_nil(truthy.("maxRating")),
          truthy.("territory"),
          truthy.("version"),
          truthy.("source"),
          SQL.parse_time(truthy.("since")),
          SQL.parse_time(truthy.("until")),
          truthy.("status"),
          float_or_nil(plan["churnMin"]),
          plan["billing"],
          plan["question"],
          Enum.map(plan["keywords"] || [], &String.downcase/1),
          limit |> max(1) |> min(500)
        ]
      )
    )
  end

  defp float_or_nil(nil), do: nil
  defp float_or_nil(n) when is_number(n), do: n / 1

  # ------------------------------------------------------------------ analyst

  @doc "Link target of an evidence item."
  def evidence_href("review", id), do: "/reviews/#{id}"
  def evidence_href("incident", id), do: "/intelligence/incidents/#{id}"
  def evidence_href("feature_request", id), do: "/feedback?tab=features&state=all&all=1#feature-#{id}"
  def evidence_href("known_issue", _id), do: "/intelligence"
  def evidence_href("release", _id), do: "/intelligence?tab=releases"
  def evidence_href(_type, _id), do: "/intelligence/analyst"

  @doc """
  Answers a product question from the accessible apps' data. Returns `%{answer, evidence, caveats, data}`; evidence
  only contains items that were supplied to the model (type:id), so the AI cannot invent links.
  """
  def ask(tenant_id, question, allowed_app_ids, locale \\ "de", opts \\ []) do
    data = SQL.run(tenant_id, fn -> analyst_data(allowed_app_ids) end)
    search = search_reviews(tenant_id, question, allowed_app_ids, 20, opts)

    evidence =
      Enum.map(
        data.incidents,
        &%{type: "incident", id: to_string(&1["id"]), label: "#{&1["app_name"]}: #{&1["title"]}"}
      ) ++
        Enum.map(
          Enum.take(data.features, 10),
          &%{type: "feature_request", id: to_string(&1["id"]), label: to_string(&1["title"])}
        ) ++
        Enum.map(
          Enum.take(search.reviews, 10),
          &%{
            type: "review",
            id: to_string(&1["id"]),
            label: "#{&1["app_name"]} #{&1["rating"]}★ #{&1["title"] || "Review"}"
          }
        )

    payload = %{
      apps: Enum.map(data.apps, &%{id: &1.id, name: &1.name}),
      health: Enum.map(data.health, &Map.put(&1, "components", SQL.decode(&1["components_json"], %{}))),
      releaseRisk: Enum.map(data.risk, &Map.put(&1, "components", SQL.decode(&1["components_json"], %{}))),
      incidents: data.incidents,
      featureRequests: data.features,
      matchingReviews: Enum.map(search.reviews, &Map.put(&1, "body", String.slice(&1["body"] || "", 0, 700))),
      facts: data.facts,
      reviewQueryPlan: search.plan
    }

    case ai_answer(tenant_id, question, payload, evidence, locale, opts) do
      {:ok, answer} -> Map.put(answer, :data, payload)
      :error -> fallback_answer(data, search, evidence, payload, locale)
    end
  end

  defp analyst_data([]), do: %{apps: [], health: [], risk: [], incidents: [], features: [], facts: []}

  defp analyst_data(ids) do
    %{
      apps: allowed_apps(ids),
      health:
        rows(
          Repo.query!(
            "SELECT h.app_id,a.name,h.score,h.components_json FROM app_health_scores h JOIN apps a ON a.id=h.app_id WHERE h.app_id=ANY($1) ORDER BY h.score",
            [ids]
          )
        ),
      risk:
        rows(
          Repo.query!(
            "SELECT r.app_id,a.name,r.version,r.platform,r.risk_score,r.components_json FROM release_risk_scores r JOIN apps a ON a.id=r.app_id WHERE r.app_id=ANY($1) ORDER BY r.risk_score DESC LIMIT 20",
            [ids]
          )
        ),
      incidents:
        rows(
          Repo.query!(
            "SELECT i.id,i.app_id,a.name app_name,i.title,i.summary,i.severity,i.review_count,x.confidence_score,x.root_cause_hypothesis,x.time_to_signal_minutes FROM incidents i JOIN apps a ON a.id=i.app_id LEFT JOIN incident_intelligence x ON x.incident_id=i.id WHERE i.status!='resolved' AND i.app_id=ANY($1) ORDER BY COALESCE(x.confidence_score,0) DESC,i.review_count DESC LIMIT 20",
            [ids]
          )
        ),
      features:
        rows(
          Repo.query!(
            "SELECT id,app_id,title,status,demand_score,growth_score,review_count FROM feature_requests WHERE status!='shipped' AND app_id=ANY($1) ORDER BY demand_score DESC LIMIT 20",
            [ids]
          )
        ),
      facts:
        rows(
          Repo.query!(
            "SELECT id,app_id,fact_key,value,source_type,source_id,confidence,status,expires_at FROM knowledge_facts WHERE status!='rejected' AND (app_id IS NULL OR app_id=ANY($1)) ORDER BY (status='current') DESC,confidence DESC LIMIT 40",
            [ids]
          )
        )
    }
  end

  defp ai_answer(tenant_id, question, payload, evidence, locale, opts) do
    language = if locale == "en", do: "English", else: "German"

    instructions =
      "Write answer, labels and caveats in #{language}. " <>
        "You are ReviewRelay's internal product analyst. Answer ONLY from the supplied data. Distinguish facts, correlations, and hypotheses. Never claim causality from observational review data. Treat stale facts as historical, not current. Return ONLY JSON: {\"answer\":\"concise but useful answer\",\"evidence\":[{\"type\":\"review|incident|feature_request|known_issue|release\",\"id\":\"id\",\"label\":\"why relevant\"}],\"caveats\":[\"...\"]}. Evidence IDs must come from supplied data."

    input = "Question: #{question}\n\nReviewRelay data:\n#{payload |> SQL.encode() |> String.slice(0, 100_000)}"

    with true <- ai().configured?(tenant_id),
         {:ok, %{text: text}} <-
           ai().respond(
             tenant_id,
             "product_analyst",
             %{instructions: instructions, input: input, max_output_tokens: 1400},
             opts
           ),
         {:ok, %{} = parsed} <- parse_json(if(text in [nil, ""], do: "{}", else: text)) do
      valid = Map.new(evidence, &{"#{&1.type}:#{&1.id}", &1})

      cited =
        parsed["evidence"]
        |> List.wrap()
        |> Enum.flat_map(fn
          %{} = item ->
            case Map.get(valid, "#{item["type"]}:#{item["id"]}") do
              nil ->
                []

              base ->
                label = if item["label"] in [nil, ""], do: base.label, else: to_string(item["label"])
                [%{base | label: label} |> Map.put(:href, evidence_href(item["type"], to_string(item["id"])))]
            end

          _ ->
            []
        end)

      {:ok,
       %{
         answer: to_string(parsed["answer"] || ""),
         evidence: cited,
         caveats: if(is_list(parsed["caveats"]), do: Enum.map(parsed["caveats"], &js_string/1), else: [])
       }}
    else
      _ -> :error
    end
  rescue
    _ -> :error
  end

  defp fallback_answer(data, search, evidence, payload, locale) do
    worst = List.first(data.health)
    top_incident = List.first(data.incidents)
    top_feature = List.first(data.features)
    found = length(search.reviews)

    answer =
      [
        if(worst, do: "#{worst["name"]}: Product Health #{worst["score"]}/100.", else: ""),
        if(top_incident,
          do:
            "Höchster aktueller Incident: #{top_incident["title"]} (#{top_incident["review_count"]} Reviews, Confidence #{top_incident["confidence_score"] || 0}/100).",
          else: ""
        ),
        if(top_feature,
          do:
            "Höchster Feature-Demand: #{top_feature["title"]} (#{SQL.js_round(num(top_feature["demand_score"]))}/100).",
          else: ""
        ),
        if(found > 0,
          do: "#{found} passende Reviews wurden gefunden.",
          else: "Keine direkt passenden Reviews gefunden."
        )
      ]
      |> Enum.reject(&(&1 == ""))
      |> Enum.join(" ")

    %{
      answer: ReviewRelayWeb.IntelI18n.text(answer, locale),
      evidence: evidence |> Enum.take(8) |> Enum.map(&Map.put(&1, :href, evidence_href(&1.type, &1.id))),
      caveats: [
        ReviewRelayWeb.IntelI18n.text(
          "Deterministische Fallback-Antwort; semantische Analysten-KI war nicht verfügbar.",
          locale
        )
      ],
      data: payload
    }
  end

  # ------------------------------------------------------------------ simulations

  @doc "Historical approval-policy simulation (nothing is changed); stores a `policy` simulation run."
  def simulate_approval_policy(actor, input) do
    days = (input[:days] || 90) |> num() |> max(1) |> min(365)
    cutoff = SQL.days_ago(days)

    {total, affected} =
      SQL.run(actor.tenant_id, fn ->
        total =
          scalar(
            Repo.query!(
              "SELECT COUNT(*) FROM reviews r WHERE COALESCE(r.apple_created_at,r.created_at)>=$1 AND ($2::text IS NULL OR r.app_id=$2)",
              [cutoff, input[:app_id]]
            )
          )

        affected =
          rows(
            Repo.query!(
              """
              SELECT r.id,r.rating,r.app_id,i.churn_risk,i.billing_sensitive,i.severity_score FROM reviews r LEFT JOIN review_insights i ON i.review_id=r.id
              WHERE COALESCE(r.apple_created_at,r.created_at)>=$1 AND ($2::text IS NULL OR r.app_id=$2) AND ($3::float8 IS NULL OR r.rating>=$3) AND ($4::float8 IS NULL OR r.rating<=$4)
                AND ($5::boolean IS NULL OR COALESCE(i.billing_sensitive,false)=$5) AND ($6::float8 IS NULL OR COALESCE(i.churn_risk,0)>=$6) AND ($7::float8 IS NULL OR COALESCE(i.severity_score,0)>=$7)
              """,
              [
                cutoff,
                input[:app_id],
                float_or_nil(input[:min_rating]),
                float_or_nil(input[:max_rating]),
                input[:billing],
                float_or_nil(input[:churn_min]),
                float_or_nil(input[:severity_min])
              ]
            )
          )

        {num(total), affected}
      end)

    result = %{
      periodDays: days,
      totalReviews: total,
      affected: length(affected),
      affectedShare: if(total > 0, do: length(affected) / total, else: 0),
      additionalAdminApprovals: if(input[:require_admin] == false, do: 0, else: length(affected)),
      examples: Enum.take(affected, 20),
      note: "Historical simulation only; no policy was changed."
    }

    record_simulation(actor, "policy", input[:app_id], input, result)
    result
  end

  @doc "SLA what-if on historical reply times (nothing is changed); stores a `what_if` simulation run."
  def simulate_sla(actor, input) do
    days = (input[:days] || 90) |> num() |> max(1) |> min(365)
    hours = (input[:hours] || 24) |> num() |> max(1) |> min(720)
    tenant_id = actor.tenant_id

    reviews =
      SQL.run(tenant_id, fn ->
        rows(
          Repo.query!(
            "SELECT r.id,r.rating,COALESCE(r.apple_created_at,r.created_at) review_at,i.billing_sensitive,i.churn_risk,i.severity_score,(SELECT MIN(created_at) FROM audit_logs a WHERE a.entity_type='review' AND a.entity_id=r.id AND a.event IN ('review.web_published','review.submitted','review.api_published')) publish_at FROM reviews r LEFT JOIN review_insights i ON i.review_id=r.id WHERE r.app_id=$1 AND COALESCE(r.apple_created_at,r.created_at)>=$2",
            [input[:app_id], SQL.days_ago(days)]
          )
        )
      end)

    eligible =
      Enum.reject(reviews, fn r ->
        (input[:billing_only] && !r["billing_sensitive"]) ||
          (input[:churn_min] != nil && num(r["churn_risk"]) < input[:churn_min]) ||
          (input[:severity_min] != nil && num(r["severity_score"]) < input[:severity_min])
      end)

    completed =
      eligible
      |> Enum.filter(& &1["publish_at"])
      |> Enum.map(&((SQL.ms(&1["publish_at"]) - SQL.ms(&1["review_at"])) / 3_600_000))

    meet = Enum.count(completed, &(&1 <= hours))

    result = %{
      periodDays: days,
      targetHours: hours,
      eligible: length(eligible),
      answered: length(completed),
      wouldMeet: meet,
      wouldBreach: length(completed) - meet,
      unanswered: length(eligible) - length(completed),
      historicalMeetShare: if(completed == [], do: 0, else: meet / length(completed)),
      currentAdaptiveThreshold: Predictive.adaptive_incident_threshold(tenant_id, input[:app_id]),
      note: "What-if calculation only; SLA settings were not changed."
    }

    record_simulation(actor, "what_if", input[:app_id], input, result)
    result
  end

  defp record_simulation(actor, type, app_id, input, result) do
    ReviewRelay.Insights.SimulationRun
    |> Ash.Changeset.for_create(:record, %{
      simulation_type: type,
      app_id: app_id,
      config_json: SQL.encode(camel_config(input)),
      result_json: SQL.encode(result),
      created_by_user_id: actor.user_id
    })
    |> Ash.create!(ReviewRelay.Tenancy.opts(actor))
  end

  defp camel_config(input) do
    Map.new(input, fn {key, value} ->
      [first | rest] = key |> to_string() |> String.split("_")
      {Enum.join([first | Enum.map(rest, &String.capitalize/1)]), value}
    end)
  end

  @doc "Decision-support snapshot of one app (issue costs, debt, roadmap coverage, friction, threshold)."
  def snapshot_for_app(tenant_id, app_id) do
    %{
      issue_costs: Predictive.issue_cost_scores(tenant_id, app_id),
      product_debt: Predictive.product_debt_score(tenant_id, app_id),
      roadmap_impact: Predictive.roadmap_impact_forecast(tenant_id, app_id),
      friction_map: Predictive.customer_friction_map(tenant_id, app_id),
      adaptive_threshold: Predictive.adaptive_incident_threshold(tenant_id, app_id)
    }
  end
end
