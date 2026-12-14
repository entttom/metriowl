defmodule MetriOwl.Insights.Predictive do
  @moduledoc """
  Predictive intelligence (port of `src/lib/predictive-intelligence.ts`): v7 review insights (platform, devices,
  funnel stage, questions, anomalies), release risk scores (one row per release, also for unmapped NULL platforms),
  investigation briefs, feature adoption, issue cost, product debt, response effectiveness, draft intelligence,
  response audits, app health, executive briefs, board packs and the adaptive incident threshold.

  `app_ids` arguments follow the TS contract: `nil` = all apps, a list = only these apps (an empty list returns
  nothing, never tenant-wide data).
  """

  import MetriOwl.Insights.SQL, only: [rows: 1, one: 1, scalar: 1, column: 1, num: 1, clamp: 1, js_round: 1, avg: 1]

  alias MetriOwl.Insights.{SQL, Text}
  alias MetriOwl.Repo

  @device_pairs [
    {"iPhone", ["iphone"]},
    {"iPad", ["ipad", "tablet"]},
    {"Apple Watch", ["apple watch", "watchos"]},
    {"CarPlay", ["carplay"]},
    {"Android Auto", ["android auto"]},
    {"Android", ["android", "pixel", "galaxy", "samsung"]},
    {"Mac", ["macbook", "macos", "imac"]},
    {"Apple TV", ["apple tv", "tvos"]}
  ]
  @funnel_stages [
    {"cancellation", ["kündig", "cancel", "subscription end", "deinstall", "uninstall"]},
    {"purchase", ["abo", "subscription", "payment", "zahlung", "kauf", "purchase", "refund", "rückerstatt"]},
    {"registration", ["login", "sign in", "anmeld", "konto", "account", "registr"]},
    {"onboarding", ["onboarding", "einrichtung", "setup", "first start", "erster start"]},
    {"install", ["install", "download", "update lässt sich nicht"]},
    {"sync", ["sync", "synchron", "icloud", "cloud"]},
    {"export", ["export", "pdf", "csv", "download file"]},
    {"support", ["support", "helpdesk", "ticket", "hilfe"]},
    {"core_use", ["funktion", "feature", "works", "funktioniert", "nutzung", "use"]}
  ]

  # ------------------------------------------------------------------ inference helpers

  @doc "Devices mentioned in a review text."
  def infer_devices(body) do
    lower = String.downcase(body || "")
    for {label, words} <- @device_pairs, Enum.any?(words, &String.contains?(lower, &1)), do: label
  end

  @doc "Platform from the review or inferred from mentioned devices."
  def infer_platform(_body, existing) when existing not in [nil, ""], do: existing

  def infer_platform(body, _existing) do
    devices = infer_devices(body)

    cond do
      Enum.any?(devices, &(&1 in ["iPhone", "iPad", "Apple Watch", "CarPlay", "Mac", "Apple TV"])) -> "Apple"
      Enum.any?(devices, &(&1 in ["Android", "Android Auto"])) -> "Android"
      true -> nil
    end
  end

  @doc "Customer-journey stage of a review."
  def infer_funnel(body) do
    lower = String.downcase(body || "")

    Enum.find_value(@funnel_stages, "unknown", fn {stage, words} ->
      if Enum.any?(words, &String.contains?(lower, &1)), do: stage
    end)
  end

  @doc "The question a review asks (≤600 chars) or nil."
  def detect_question(body) do
    normalized = String.trim(body || "")

    cond do
      normalized == "" ->
        nil

      String.contains?(normalized, "?") ->
        normalized
        |> String.split(~r/(?<=[?])/u)
        |> Enum.find(&String.contains?(&1, "?"))
        |> case do
          nil -> String.slice(normalized, 0, 600)
          sentence -> sentence |> String.trim() |> String.slice(0, 600) |> blank_to(String.slice(normalized, 0, 600))
        end

      Regex.match?(
        ~r/\b(wie|warum|wann|wo|wer|welche|kann ich|könnt ihr|how|why|when|where|who|which|can i|could you|is there)\b/iu,
        normalized
      ) ->
        String.slice(normalized, 0, 600)

      true ->
        nil
    end
  end

  defp blank_to("", fallback), do: fallback
  defp blank_to(value, _), do: value

  # ------------------------------------------------------------------ v7 review insights

  @doc "Platform/device/funnel/question/anomaly insights for reviews of the last 90 days that changed."
  def enrich_v7_insights(tenant_id, limit \\ 500) do
    SQL.run(tenant_id, fn ->
      reviews =
        rows(
          Repo.query!(
            "SELECT r.* FROM reviews r LEFT JOIN review_v7_insights i ON i.review_id=r.id WHERE COALESCE(r.apple_created_at,r.created_at)>=$1 AND (i.review_id IS NULL OR i.updated_at<r.updated_at) ORDER BY r.updated_at DESC LIMIT $2",
            [SQL.days_ago(90), limit |> max(1) |> min(2000)]
          )
        )

      stats = app_stats()

      Enum.each(reviews, fn r -> write_v7(r, Map.get(stats, r["app_id"])) end)
      %{processed: length(reviews)}
    end)
  end

  defp app_stats do
    now = SQL.ms(SQL.now())
    day = SQL.day_ms()

    Repo.query!("SELECT id FROM apps", [])
    |> column()
    |> Map.new(fn app_id ->
      all =
        Repo.query!(
          "SELECT rating,territory,COALESCE(apple_created_at,created_at) at FROM reviews WHERE app_id=$1 AND COALESCE(apple_created_at,created_at)>=$2",
          [app_id, SQL.days_ago(35)]
        )
        |> rows()
        |> Enum.map(&Map.put(&1, "t", SQL.ms(&1["at"])))

      current = Enum.filter(all, &(&1["t"] >= now - 7 * day))
      base = Enum.filter(all, &(&1["t"] < now - 7 * day and &1["t"] >= now - 35 * day))
      thirty = Enum.filter(all, &(&1["t"] >= now - 30 * day))
      low = fn list -> Enum.count(list, &(num(&1["rating"]) <= 2)) end

      countries =
        Enum.reduce(thirty, %{}, fn r, acc ->
          key = to_string(r["territory"] || "unknown")

          Map.update(acc, key, {1, if(num(r["rating"]) <= 2, do: 1, else: 0)}, fn {c, l} ->
            {c + 1, l + if(num(r["rating"]) <= 2, do: 1, else: 0)}
          end)
        end)

      {app_id,
       %{
         current_count: length(current),
         current_low: low.(current),
         base_count: length(base),
         base_low: low.(base),
         global30: length(thirty),
         global_low30: low.(thirty),
         countries: countries
       }}
    end)
  end

  defp write_v7(r, stats) do
    body = "#{r["title"] || ""} #{r["body"] || ""}"
    {baseline, country} = anomaly_scores(r, stats)
    q = detect_question(body)

    Repo.query!(
      """
      INSERT INTO review_v7_insights (review_id,inferred_platform,devices_json,funnel_stage,question_detected,question_text,baseline_anomaly_score,country_anomaly_score,updated_at)
      VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9)
      ON CONFLICT (review_id) DO UPDATE SET inferred_platform=excluded.inferred_platform,devices_json=excluded.devices_json,funnel_stage=excluded.funnel_stage,question_detected=excluded.question_detected,question_text=excluded.question_text,baseline_anomaly_score=excluded.baseline_anomaly_score,country_anomaly_score=excluded.country_anomaly_score,updated_at=excluded.updated_at
      """,
      [
        r["id"],
        infer_platform(body, r["platform"]),
        Jason.encode!(infer_devices(body)),
        infer_funnel(body),
        q != nil,
        q,
        baseline,
        country,
        SQL.now()
      ]
    )
  end

  defp anomaly_scores(_r, nil), do: {0, 0}

  defp anomaly_scores(r, s) do
    current_share = if s.current_count > 0, do: s.current_low / s.current_count, else: 0
    base_share = if s.base_count > 0, do: s.base_low / s.base_count, else: current_share
    current_daily = s.current_count / 7
    base_daily = s.base_count / 28

    baseline =
      clamp(
        js_round(
          max(0, current_share - base_share) * 130 + max(0, current_daily - base_daily) / max(1, base_daily) * 20
        )
      )

    country =
      case Map.get(s.countries, to_string(r["territory"] || "unknown")) do
        {count, low} when count >= 3 and s.global30 > 0 ->
          cs = low / count
          gs = s.global_low30 / s.global30
          clamp(js_round(max(0, cs - gs) * 160 + max(0, 3 - count / 5) * 5))

        _ ->
          0
      end

    {baseline, country}
  end

  # ------------------------------------------------------------------ questions + threshold

  @doc "Unanswered reviews with a detected question, most severe first."
  def unanswered_question_queue(tenant_id, limit \\ 100, app_ids \\ nil) do
    SQL.run(tenant_id, fn -> question_queue(limit, app_ids) end)
  end

  defp question_queue(limit, app_ids) do
    rows(
      Repo.query!(
        "SELECT r.id,r.app_id,a.name app_name,r.rating,r.title,r.body,r.territory,r.app_version,v.question_text,i.severity_score FROM review_v7_insights v JOIN reviews r ON r.id=v.review_id JOIN apps a ON a.id=r.app_id LEFT JOIN review_insights i ON i.review_id=r.id WHERE v.question_detected AND r.published_response_body IS NULL AND r.status NOT IN ('ignored','published','pending_publish','no_reply') AND ($1::text[] IS NULL OR r.app_id=ANY($1)) ORDER BY COALESCE(i.severity_score,0) DESC,COALESCE(r.apple_created_at,r.created_at) DESC LIMIT $2",
        [app_ids, limit |> max(1) |> min(500)]
      )
    )
  end

  @doc """
  Adaptive incident threshold of an app: `max(3, min(20, ceil(e7 + 2·√(e7+1))))` where e7 is the expected number of
  1–2★ reviews in 7 days from the last 60 days.
  """
  def adaptive_incident_threshold(tenant_id, app_id) do
    SQL.run(tenant_id, fn -> threshold(app_id) end)
  end

  defp threshold(app_id) do
    since = SQL.days_ago(60)

    row =
      one(
        Repo.query!(
          "SELECT COUNT(*) count,COUNT(*) FILTER (WHERE rating<=2) low,MIN(COALESCE(apple_created_at,created_at)) first FROM reviews WHERE app_id=$1 AND COALESCE(apple_created_at,created_at)>=$2",
          [app_id, since]
        )
      )

    first = row["first"] || since
    days = ((SQL.ms(SQL.now()) - SQL.ms(first)) / SQL.day_ms()) |> max(7) |> min(60)
    count = num(row["count"])
    daily = count / days
    low_share = if count > 0, do: num(row["low"]) / count, else: 0.2
    expected7 = daily * 7 * low_share
    threshold = expected7 |> Kernel.+(2 * :math.sqrt(expected7 + 1)) |> Float.ceil() |> trunc() |> min(20) |> max(3)

    %{threshold: threshold, daily_reviews: daily, negative_share: low_share, expected_negative7d: expected7}
  end

  # ------------------------------------------------------------------ release risk

  @doc """
  One risk row per (app, version, platform). The unique index does not dedupe NULL platforms, so this updates the
  newest matching row (NULL-safe comparison), deletes duplicates and inserts only when none exists.
  """
  def upsert_release_risk_score(tenant_id, app_id, version, platform, risk, components) do
    SQL.run(tenant_id, fn -> upsert_risk(app_id, version, platform, risk, components) end)
  end

  defp upsert_risk(app_id, version, platform, risk, components) do
    json = SQL.encode(components)
    at = SQL.now()

    ids =
      column(
        Repo.query!(
          "SELECT id FROM release_risk_scores WHERE app_id=$1 AND version=$2 AND platform IS NOT DISTINCT FROM $3 ORDER BY updated_at DESC",
          [app_id, version, platform]
        )
      )

    case ids do
      [] ->
        Repo.query!(
          "INSERT INTO release_risk_scores (id,app_id,version,platform,risk_score,components_json,updated_at) VALUES ($1,$2,$3,$4,$5,$6,$7)",
          [Ash.UUID.generate(), app_id, version, platform, risk, json, at]
        )

      [id | extra] ->
        Repo.query!("UPDATE release_risk_scores SET risk_score=$1,components_json=$2,updated_at=$3 WHERE id=$4", [
          risk,
          json,
          at,
          id
        ])

        if extra != [], do: Repo.query!("DELETE FROM release_risk_scores WHERE id=ANY($1)", [extra])
    end

    :ok
  end

  @doc "Release risk of every version seen in the last 120 days."
  def calculate_release_risk_scores(tenant_id) do
    SQL.run(tenant_id, fn ->
      versions =
        rows(
          Repo.query!(
            "SELECT r.app_id,r.app_version AS version,r.platform,COUNT(*) count,AVG(r.rating)::float8 average,COUNT(*) FILTER (WHERE r.rating<=2) low FROM reviews r WHERE r.app_id IN (SELECT id FROM apps) AND r.app_version IS NOT NULL AND COALESCE(r.apple_created_at,r.created_at)>=$1 GROUP BY r.app_id,r.app_version,r.platform",
            [SQL.days_ago(120)]
          )
        )

      Enum.each(versions, &release_risk/1)
      %{updated: length(versions)}
    end)
  end

  defp release_risk(v) do
    params = [v["app_id"], v["version"]]

    incidents =
      scalar(
        Repo.query!("SELECT COUNT(*) FROM incidents WHERE app_id=$1 AND app_version=$2 AND status!='resolved'", params)
      )

    regressions =
      scalar(
        Repo.query!(
          "SELECT COUNT(*) FROM incidents i JOIN incident_intelligence x ON x.incident_id=i.id WHERE i.app_id=$1 AND i.app_version=$2 AND i.status!='resolved' AND x.regression_of_known_issue_id IS NOT NULL",
          params
        )
      )

    known =
      scalar(
        Repo.query!(
          "SELECT COUNT(*) FROM known_issues WHERE app_id=$1 AND status!='fixed' AND (affected_versions IS NULL OR affected_versions LIKE $2)",
          [v["app_id"], "%#{v["version"]}%"]
        )
      )

    anomaly =
      scalar(
        Repo.query!(
          "SELECT AVG(x.baseline_anomaly_score)::float8 FROM review_v7_insights x JOIN reviews r ON r.id=x.review_id WHERE r.app_id=$1 AND r.app_version=$2",
          params
        )
      )

    canary =
      scalar(
        Repo.query!(
          "SELECT MAX(x.canary_score) FROM incidents i JOIN incident_intelligence x ON x.incident_id=i.id WHERE i.app_id=$1 AND i.app_version=$2",
          params
        )
      )

    count = num(v["count"])
    low_share = if count > 0, do: num(v["low"]) / count, else: 0

    components = %{
      lowRatingShare: low_share,
      incidents: num(incidents),
      regressions: num(regressions),
      openKnownIssues: num(known),
      baselineAnomaly: num(anomaly),
      canary: num(canary),
      reviewCount: count
    }

    risk =
      clamp(
        js_round(
          low_share * 45 + components.incidents * 10 + components.regressions * 18 + components.openKnownIssues * 6 +
            components.baselineAnomaly * 0.18 + components.canary * 0.18
        )
      )

    upsert_risk(v["app_id"], v["version"], blank_nil(v["platform"]), risk, components)
  end

  defp blank_nil(""), do: nil
  defp blank_nil(value), do: value

  # ------------------------------------------------------------------ incident timeline + briefs

  @doc "Chronological events of an incident (reviews, audit events, known issue, follow-ups) or nil."
  def incident_timeline(tenant_id, incident_id) do
    SQL.run(tenant_id, fn -> timeline(incident_id) end)
  end

  defp timeline(incident_id) do
    case one(Repo.query!("SELECT * FROM incidents WHERE id=$1", [incident_id])) do
      nil ->
        nil

      incident ->
        reviews =
          Repo.query!(
            "SELECT r.id,r.rating,r.title,COALESCE(r.apple_created_at,r.created_at) at FROM incident_reviews x JOIN reviews r ON r.id=x.review_id WHERE x.incident_id=$1 ORDER BY 4 LIMIT 50",
            [incident_id]
          )
          |> rows()
          |> Enum.map(
            &%{at: &1["at"], type: "review", reviewId: &1["id"], title: "#{&1["rating"]}★ #{&1["title"] || "Review"}"}
          )

        audits =
          Repo.query!(
            "SELECT event,detail,created_at FROM audit_logs WHERE (entity_type='incident' AND entity_id=$1) OR (entity_type='known_issue' AND entity_id=$2) ORDER BY created_at",
            [incident_id, incident["known_issue_id"] || ""]
          )
          |> rows()
          |> Enum.map(&%{at: &1["created_at"], type: &1["event"], detail: SQL.decode(&1["detail"], %{})})

        known = known_issue_events(incident["known_issue_id"])

        events =
          ([%{at: incident["created_at"], type: "incident_created", title: incident["title"]}] ++
             reviews ++ audits ++ known)
          |> Enum.filter(& &1.at)
          |> Enum.sort_by(&(SQL.ms(&1.at) || 0))

        %{incident: incident, events: events}
    end
  end

  defp known_issue_events(nil), do: []

  defp known_issue_events(known_issue_id) do
    issue =
      case one(
             Repo.query!("SELECT status,fixed_version,resolved_at,updated_at FROM known_issues WHERE id=$1", [
               known_issue_id
             ])
           ) do
        nil ->
          []

        k ->
          [
            %{
              at: k["resolved_at"] || k["updated_at"],
              type: "known_issue",
              status: k["status"],
              fixedVersion: k["fixed_version"]
            }
          ]
      end

    followups =
      Repo.query!("SELECT status,created_at,updated_at FROM followup_campaigns WHERE known_issue_id=$1", [
        known_issue_id
      ])
      |> rows()
      |> Enum.map(&%{at: &1["updated_at"] || &1["created_at"], type: "followup", status: &1["status"]})

    issue ++ followups
  end

  @doc "Investigation brief of every open incident."
  def generate_investigation_briefs(tenant_id) do
    SQL.run(tenant_id, fn ->
      incidents =
        rows(
          Repo.query!(
            "SELECT i.*,x.root_cause_hypothesis,x.confidence_score,x.time_to_signal_minutes,x.regression_of_known_issue_id,x.suggested_actions_json FROM incidents i LEFT JOIN incident_intelligence x ON x.incident_id=i.id WHERE i.status!='resolved'",
            []
          )
        )

      Enum.each(incidents, &write_brief/1)
      %{generated: length(incidents)}
    end)
  end

  defp write_brief(i) do
    reviews =
      rows(
        Repo.query!(
          "SELECT r.id,r.rating,r.territory,r.app_version,r.title,r.body,r.apple_created_at,r.created_at,v.inferred_platform,v.devices_json,v.funnel_stage FROM incident_reviews x JOIN reviews r ON r.id=x.review_id LEFT JOIN review_v7_insights v ON v.review_id=r.id WHERE x.incident_id=$1",
          [i["id"]]
        )
      )

    sorted_counts = fn values ->
      values |> SQL.count_ordered() |> SQL.sort_counts_desc() |> Enum.map(&Tuple.to_list/1)
    end

    first_signal =
      reviews
      |> Enum.map(&(&1["apple_created_at"] || &1["created_at"]))
      |> Enum.reject(&is_nil/1)
      |> Enum.min_by(&SQL.ms/1, fn -> nil end)

    brief = %{
      what: i["summary"] || i["title"],
      firstSignal: first_signal,
      version: i["app_version"],
      confidence: i["confidence_score"] || 0,
      rootCauseHypothesis: i["root_cause_hypothesis"],
      regressionOf: i["regression_of_known_issue_id"],
      timeToSignalMinutes: i["time_to_signal_minutes"],
      territories: reviews |> Enum.map(& &1["territory"]) |> Enum.reject(&(&1 in [nil, ""])) |> sorted_counts.(),
      devices: reviews |> Enum.flat_map(&List.wrap(SQL.decode(&1["devices_json"], []))) |> sorted_counts.(),
      platforms: reviews |> Enum.map(& &1["inferred_platform"]) |> Enum.reject(&(&1 in [nil, ""])) |> sorted_counts.(),
      representativeReviews:
        reviews
        |> Enum.sort_by(&num(&1["rating"]))
        |> Enum.take(8)
        |> Enum.map(
          &%{id: &1["id"], rating: &1["rating"], title: &1["title"], body: String.slice(&1["body"] || "", 0, 500)}
        ),
      suggestedActions: SQL.decode(i["suggested_actions_json"], []),
      openQuestions: [
        "Ist das Problem reproduzierbar?",
        "Ist es auf eine Version/Region/Plattform begrenzt?",
        "Gibt es passende Backend-/Crash-/Support-Signale?"
      ],
      timeline:
        case timeline(i["id"]) do
          nil -> []
          t -> Enum.take(t.events, 80)
        end,
      disclaimer:
        "Root-cause and regression fields are hypotheses until confirmed by a human or authoritative engineering source."
    }

    Repo.query!(
      "INSERT INTO investigation_briefs (incident_id,body_json,generated_at) VALUES ($1,$2,$3) ON CONFLICT (incident_id) DO UPDATE SET body_json=excluded.body_json,generated_at=excluded.generated_at",
      [i["id"], SQL.encode(brief), SQL.now()]
    )
  end

  # ------------------------------------------------------------------ feature adoption + roadmap

  @doc "Observational before/after comparison around the first review of a roadmap feature's target version."
  def calculate_feature_adoption(tenant_id) do
    SQL.run(tenant_id, fn ->
      features =
        rows(
          Repo.query!(
            "SELECT f.id,f.app_id,f.title,f.status,r.target_version FROM feature_requests f JOIN feature_roadmap_links r ON r.feature_request_id=f.id WHERE r.target_version IS NOT NULL AND r.target_version!='' AND r.roadmap_status IN ('shipped','in_progress','planned')",
            []
          )
        )

      %{updated: Enum.count(features, &feature_adoption/1)}
    end)
  end

  defp feature_adoption(f) do
    first =
      scalar(
        Repo.query!(
          "SELECT MIN(COALESCE(apple_created_at,created_at)) FROM reviews WHERE app_id=$1 AND app_version=$2",
          [
            f["app_id"],
            f["target_version"]
          ]
        )
      )

    if is_nil(first) do
      false
    else
      pivot = SQL.ms(first)
      start = NaiveDateTime.add(first, -30, :day)
      stop = NaiveDateTime.add(first, 30, :day)

      reviews =
        rows(
          Repo.query!(
            "SELECT rating,title,body,COALESCE(apple_created_at,created_at) at FROM reviews WHERE app_id=$1 AND COALESCE(apple_created_at,created_at)>=$2 AND COALESCE(apple_created_at,created_at)<$3",
            [f["app_id"], start, stop]
          )
        )

      terms = f["title"] |> Text.sig() |> Enum.take(5)

      contains = fn r ->
        body = String.downcase("#{r["title"] || ""} #{r["body"] || ""}")
        Enum.any?(terms, &String.contains?(body, &1))
      end

      before = Enum.filter(reviews, &(SQL.ms(&1["at"]) < pivot and contains.(&1)))
      after_ = Enum.filter(reviews, &(SQL.ms(&1["at"]) >= pivot and contains.(&1)))
      before_rating = avg(Enum.map(before, &num(&1["rating"])))
      after_rating = avg(Enum.map(after_, &num(&1["rating"])))

      body = %{
        terms: terms,
        pivot: first,
        beforeWindow: start,
        afterWindow: stop,
        mentionsDelta: length(after_) - length(before),
        ratingDelta: after_rating - before_rating,
        interpretation: "Observational before/after comparison; not causal attribution."
      }

      Repo.query!(
        """
        INSERT INTO feature_adoption_snapshots (id,feature_request_id,app_id,version,before_mentions,after_mentions,before_rating,after_rating,sentiment_score,body_json,generated_at)
        VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11)
        ON CONFLICT (feature_request_id,version) DO UPDATE SET before_mentions=excluded.before_mentions,after_mentions=excluded.after_mentions,before_rating=excluded.before_rating,after_rating=excluded.after_rating,sentiment_score=excluded.sentiment_score,body_json=excluded.body_json,generated_at=excluded.generated_at
        """,
        [
          Ash.UUID.generate(),
          f["id"],
          f["app_id"],
          f["target_version"],
          length(before),
          length(after_),
          nonzero(before_rating),
          nonzero(after_rating),
          if(after_rating != 0 and before_rating != 0, do: (after_rating - before_rating) / 1, else: nil),
          SQL.encode(body),
          SQL.now()
        ]
      )

      true
    end
  end

  defp nonzero(value) when value == 0, do: nil
  defp nonzero(value), do: value / 1

  @doc "Share of negative reviews (90 days) covered by the top feature requests."
  def roadmap_impact_forecast(tenant_id, app_id), do: SQL.run(tenant_id, fn -> roadmap(app_id) end)

  defp roadmap(app_id) do
    negative =
      Repo.query!(
        "SELECT id FROM reviews WHERE app_id=$1 AND rating<=3 AND COALESCE(apple_created_at,created_at)>=$2",
        [app_id, SQL.days_ago(90)]
      )
      |> column()
      |> MapSet.new()

    features =
      Repo.query!(
        "SELECT f.id,f.title,f.demand_score,x.review_id FROM feature_requests f LEFT JOIN feature_request_reviews x ON x.feature_request_id=f.id WHERE f.app_id=$1 AND f.status!='shipped'",
        [app_id]
      )
      |> rows()
      |> Enum.reduce({[], %{}}, fn r, {order, acc} ->
        item =
          Map.get(acc, r["id"], %{id: r["id"], title: r["title"], demand: num(r["demand_score"]), ids: MapSet.new()})

        item =
          if r["review_id"] && MapSet.member?(negative, r["review_id"]),
            do: %{item | ids: MapSet.put(item.ids, r["review_id"])},
            else: item

        order = if Map.has_key?(acc, r["id"]), do: order, else: [r["id"] | order]
        {order, Map.put(acc, r["id"], item)}
      end)
      |> then(fn {order, acc} -> order |> Enum.reverse() |> Enum.map(&Map.fetch!(acc, &1)) end)

    ranked = features |> Enum.sort_by(& &1.demand, :desc) |> Enum.take(10)
    total = MapSet.size(negative)
    top3 = ranked |> Enum.take(3) |> Enum.reduce(MapSet.new(), &MapSet.union(&2, &1.ids))

    %{
      negative_reviews: total,
      top_features:
        Enum.map(ranked, fn f ->
          %{
            id: f.id,
            title: f.title,
            demand_score: f.demand,
            affected_negative_reviews: MapSet.size(f.ids),
            share: if(total > 0, do: MapSet.size(f.ids) / total, else: 0)
          }
        end),
      top3_coverage: if(total > 0, do: MapSet.size(top3) / total, else: 0),
      disclaimer:
        "Coverage is based on linked review evidence and does not predict guaranteed rating or retention gains."
    }
  end

  # ------------------------------------------------------------------ issue cost, debt, friction

  @doc "Cost score of every open incident (volume × severity × churn × recency)."
  def issue_cost_scores(tenant_id, app_id \\ nil), do: SQL.run(tenant_id, fn -> issue_costs(app_id) end)

  defp issue_costs(app_id) do
    now = SQL.ms(SQL.now())

    Repo.query!(
      "SELECT i.id,i.app_id,i.title,i.review_count,i.updated_at,a.name app_name,AVG(COALESCE(r.severity_score,0))::float8 severity,AVG(COALESCE(r.churn_risk,0))::float8 churn FROM incidents i JOIN apps a ON a.id=i.app_id LEFT JOIN incident_reviews x ON x.incident_id=i.id LEFT JOIN review_insights r ON r.review_id=x.review_id WHERE i.status!='resolved' AND ($1::text IS NULL OR i.app_id=$1) GROUP BY i.id,a.name",
      [app_id]
    )
    |> rows()
    |> Enum.map(fn i ->
      age = max(0, (now - SQL.ms(i["updated_at"])) / SQL.day_ms())
      recency = max(0.2, 1 - age / 60)

      cost =
        clamp(
          js_round(
            :math.log2(num(i["review_count"]) + 1) * 12 + num(i["severity"]) * 0.35 + num(i["churn"]) * 0.25 +
              recency * 20
          )
        )

      Map.merge(i, %{"cost_score" => cost, "formula" => "volume × severity × churn risk × recency (normalized 0–100)"})
    end)
    |> Enum.sort_by(& &1["cost_score"], :desc)
  end

  @doc "Product debt of an app: open known issues, old incidents/features, regressions."
  def product_debt_score(tenant_id, app_id), do: SQL.run(tenant_id, fn -> debt(app_id) end)

  defp debt(app_id) do
    open_known =
      num(scalar(Repo.query!("SELECT COUNT(*) FROM known_issues WHERE app_id=$1 AND status!='fixed'", [app_id])))

    old_incidents =
      num(
        scalar(
          Repo.query!("SELECT COUNT(*) FROM incidents WHERE app_id=$1 AND status!='resolved' AND created_at<$2", [
            app_id,
            SQL.days_ago(14)
          ])
        )
      )

    old_features =
      num(
        scalar(
          Repo.query!("SELECT COUNT(*) FROM feature_requests WHERE app_id=$1 AND status!='shipped' AND created_at<$2", [
            app_id,
            SQL.days_ago(90)
          ])
        )
      )

    regressions = open_regressions(app_id)
    score = clamp(open_known * 10 + old_incidents * 12 + old_features * 4 + regressions * 20)

    %{
      score: score,
      open_known: open_known,
      old_incidents: old_incidents,
      old_features: old_features,
      regressions: regressions
    }
  end

  defp open_regressions(app_id) do
    num(
      scalar(
        Repo.query!(
          "SELECT COUNT(*) FROM incidents i JOIN incident_intelligence x ON x.incident_id=i.id WHERE i.app_id=$1 AND i.status!='resolved' AND x.regression_of_known_issue_id IS NOT NULL",
          [app_id]
        )
      )
    )
  end

  @doc "Reviews per funnel stage (90 days) with average severity and rating."
  def customer_friction_map(tenant_id, app_id), do: SQL.run(tenant_id, fn -> friction(app_id) end)

  defp friction(app_id) do
    rows(
      Repo.query!(
        "SELECT v.funnel_stage,COUNT(*) count,AVG(COALESCE(i.severity_score,0))::float8 severity,AVG(r.rating)::float8 rating FROM review_v7_insights v JOIN reviews r ON r.id=v.review_id LEFT JOIN review_insights i ON i.review_id=r.id WHERE r.app_id=$1 AND COALESCE(r.apple_created_at,r.created_at)>=$2 GROUP BY v.funnel_stage ORDER BY severity DESC,count DESC",
        [app_id, SQL.days_ago(90)]
      )
    )
  end

  # ------------------------------------------------------------------ response effectiveness

  defp outcome_rows([]), do: []

  defp outcome_rows(app_ids) do
    reviews =
      rows(
        Repo.query!(
          "SELECT r.id,r.app_id,r.rating,r.published_response_body,COALESCE(r.apple_created_at,r.created_at) created_at FROM reviews r WHERE r.published_response_body IS NOT NULL AND ($1::text[] IS NULL OR r.app_id=ANY($1))",
          [app_ids]
        )
      )

    if reviews == [], do: [], else: build_outcomes(reviews)
  end

  defp build_outcomes(reviews) do
    published =
      Repo.query!(
        "SELECT entity_id,MIN(created_at) published_at FROM audit_logs WHERE entity_type='review' AND entity_id IS NOT NULL AND event IN ('review.web_published','review.submitted','review.api_published') GROUP BY entity_id",
        []
      )
      |> rows()
      |> Map.new(&{&1["entity_id"], &1["published_at"]})

    revisions =
      Repo.query!(
        "SELECT review_id,previous_rating,new_rating,detected_at FROM review_revisions ORDER BY review_id,detected_at",
        []
      )
      |> rows()
      |> Enum.group_by(& &1["review_id"])

    sources =
      Repo.query!("SELECT review_id,source,created_at FROM review_drafts WHERE status='submitted'", [])
      |> rows()
      |> Enum.reduce(%{}, fn row, acc ->
        Map.update(acc, row["review_id"], row, fn current ->
          if NaiveDateTime.compare(row["created_at"], current["created_at"]) == :gt, do: row, else: current
        end)
      end)

    Enum.flat_map(reviews, fn r ->
      case Map.get(published, r["id"]) do
        nil ->
          []

        pub ->
          list = Map.get(revisions, r["id"], [])

          after_rating =
            Enum.reduce(list, nil, fn v, acc ->
              if NaiveDateTime.compare(v["detected_at"], pub) == :gt, do: num(v["new_rating"]), else: acc
            end)

          initial = if list == [], do: num(r["rating"]), else: num(List.first(list)["previous_rating"])

          [
            Map.merge(r, %{
              "published_at" => pub,
              "initial_rating" => initial,
              "after_rating" => after_rating,
              "delta" => if(is_nil(after_rating), do: 0, else: after_rating - initial),
              "source" => (Map.get(sources, r["id"]) || %{})["source"] || "unknown",
              "length" => String.length(r["published_response_body"] || ""),
              "response_hours" => max(0, (SQL.ms(pub) - SQL.ms(r["created_at"])) / 3_600_000)
            })
          ]
      end
    end)
  end

  @doc "Observed rating change after replies by source, length and timing (`app_ids`: one id, a list or nil)."
  def response_effectiveness(tenant_id, app_ids \\ nil, locale \\ "de") do
    ids =
      case app_ids do
        nil -> nil
        id when is_binary(id) -> [id]
        list -> list
      end

    SQL.run(tenant_id, fn ->
      outcomes = outcome_rows(ids)

      group = fn selector ->
        outcomes
        |> Enum.group_by(selector)
        |> Enum.map(fn {key, list} ->
          %{
            key: key,
            count: length(list),
            average_delta: avg(Enum.map(list, & &1["delta"])),
            improved_share: Enum.count(list, &(&1["delta"] > 0)) / length(list)
          }
        end)
        |> Enum.sort_by(& &1.average_delta, :desc)
      end

      length_groups = group.(&length_bucket(&1["length"]))
      timing = group.(&timing_bucket(&1["response_hours"]))
      source = group.(&source_bucket(&1["source"]))

      %{
        count: length(outcomes),
        answer_ab: source,
        reply_length: length_groups,
        response_timing: timing,
        best_length: List.first(length_groups),
        best_timing: List.first(timing),
        disclaimer:
          MetriOwlWeb.IntelI18n.text(
            "Nur beobachtete Korrelation; MetriOwl randomisiert keine Nutzer und behauptet keine Kausalität.",
            locale
          )
      }
    end)
  end

  defp length_bucket(n) when n < 200, do: "<200"
  defp length_bucket(n) when n < 400, do: "200–399"
  defp length_bucket(n) when n < 700, do: "400–699"
  defp length_bucket(_), do: "700+"

  defp timing_bucket(h) when h < 6, do: "<6h"
  defp timing_bucket(h) when h < 12, do: "6–12h"
  defp timing_bucket(h) when h < 24, do: "12–24h"
  defp timing_bucket(h) when h < 48, do: "24–48h"
  defp timing_bucket(_), do: "48h+"

  defp source_bucket(source) do
    cond do
      String.contains?(to_string(source), "ai") -> "AI-assisted"
      String.contains?(to_string(source), "manual") -> "Manual"
      true -> "Other"
    end
  end

  # ------------------------------------------------------------------ draft intelligence

  @lev_max_chars 1000

  @doc "Edit-distance ratio of two texts (capped at 1000 characters each)."
  def lev_ratio(a, b) do
    x = a |> to_string() |> String.slice(0, @lev_max_chars) |> String.to_charlist()
    y = b |> to_string() |> String.slice(0, @lev_max_chars) |> String.to_charlist()

    cond do
      x == [] and y == [] -> 0
      x == [] or y == [] -> 1
      x == y -> 0
      true -> levenshtein(x, y) / max(length(x), length(y))
    end
  end

  defp levenshtein(x, y) do
    first = Enum.to_list(0..length(y))

    x
    |> Enum.with_index(1)
    |> Enum.reduce(first, fn {xc, i}, prev -> lev_row(xc, y, prev, [i], i) end)
    |> List.last()
  end

  defp lev_row(_xc, [], _prev, acc, _left), do: Enum.reverse(acc)

  defp lev_row(xc, [yc | ys], [diag, up | rest], acc, left) do
    value = min(up + 1, min(left + 1, diag + if(xc == yc, do: 0, else: 1)))
    lev_row(xc, ys, [up | rest], [value | acc], value)
  end

  @doc "AI confidence, fact coverage, human effort and prompt quality of the newest drafts."
  def calculate_draft_intelligence(tenant_id, limit \\ 300) do
    SQL.run(tenant_id, fn ->
      drafts =
        rows(
          Repo.query!(
            "SELECT d.*,r.app_id,r.published_response_body,r.updated_at review_updated_at,x.edit_distance_ratio previous_ratio,x.updated_at intelligence_updated_at FROM review_drafts d JOIN reviews r ON r.id=d.review_id LEFT JOIN draft_intelligence x ON x.draft_id=d.id ORDER BY d.updated_at DESC LIMIT $1",
            [limit |> max(1) |> min(1000)]
          )
        )

      {count, _} =
        Enum.reduce(drafts, {0, %{}}, fn d, {count, facts_by_app} ->
          facts_by_app = Map.put_new_lazy(facts_by_app, d["app_id"], fn -> app_facts(d["app_id"]) end)
          draft_intelligence(d, Map.fetch!(facts_by_app, d["app_id"]))
          {count + 1, facts_by_app}
        end)

      %{updated: count}
    end)
  end

  defp app_facts(app_id) do
    one(
      Repo.query!(
        "SELECT COUNT(*) count,AVG(confidence)::float8 confidence FROM knowledge_facts WHERE (app_id=$1 OR app_id IS NULL) AND status='current'",
        [app_id]
      )
    ) || %{}
  end

  defp draft_intelligence(d, facts) do
    fresh =
      d["intelligence_updated_at"] != nil and d["previous_ratio"] != nil and
        gte?(d["intelligence_updated_at"], d["updated_at"]) and
        gte?(d["intelligence_updated_at"], d["review_updated_at"])

    fact_count = num(facts["count"])
    fact_coverage = clamp(js_round(min(100, fact_count * 12) * 0.6 + num(facts["confidence"]) * 0.4))

    gate =
      one(
        Repo.query!("SELECT status FROM quality_gate_results WHERE draft_id=$1 ORDER BY checked_at DESC LIMIT 1", [
          d["id"]
        ])
      )

    quality =
      one(
        Repo.query!("SELECT brand_voice_score,diversity_score FROM draft_quality_scores WHERE draft_id=$1", [d["id"]])
      )

    ai_source = String.contains?(to_string(d["source"]), "ai")
    gate_status = gate && gate["status"]

    gate_points =
      case gate_status do
        "pass" -> 30
        "warning" -> 18
        "block" -> 0
        _ -> 12
      end

    brand_voice = if quality && quality["brand_voice_score"], do: num(quality["brand_voice_score"]), else: 70
    ai_confidence = clamp(js_round(fact_coverage * 0.55 + gate_points + brand_voice * 0.15))
    ratio = edit_ratio(d, fresh, ai_source)
    effort = clamp(js_round(ratio * 100))
    prompt_quality = clamp(js_round(ai_confidence * 0.65 + (100 - effort) * 0.35))

    detail = %{
      gate: gate_status,
      brandVoice: num(quality && quality["brand_voice_score"]),
      diversity: num(quality && quality["diversity_score"]),
      factCount: fact_count,
      source: d["source"]
    }

    at = SQL.now()

    Repo.query!(
      """
      INSERT INTO draft_intelligence (draft_id,ai_confidence,fact_coverage,human_effort_score,edit_distance_ratio,prompt_quality_score,detail_json,created_at,updated_at)
      VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9)
      ON CONFLICT (draft_id) DO UPDATE SET ai_confidence=excluded.ai_confidence,fact_coverage=excluded.fact_coverage,human_effort_score=excluded.human_effort_score,edit_distance_ratio=excluded.edit_distance_ratio,prompt_quality_score=excluded.prompt_quality_score,detail_json=excluded.detail_json,updated_at=excluded.updated_at
      """,
      [
        d["id"],
        ai_confidence,
        fact_coverage,
        effort,
        ratio / 1,
        prompt_quality,
        SQL.encode(detail),
        d["created_at"] || at,
        at
      ]
    )
  end

  defp edit_ratio(d, true, _ai_source), do: num(d["previous_ratio"])

  defp edit_ratio(d, false, true) do
    if d["published_response_body"], do: lev_ratio(d["body"], d["published_response_body"]), else: 0
  end

  defp edit_ratio(d, false, false) do
    case one(
           Repo.query!(
             "SELECT body FROM review_drafts WHERE review_id=$1 AND source LIKE '%ai%' AND created_at<=$2 ORDER BY created_at DESC LIMIT 1",
             [d["review_id"], d["created_at"]]
           )
         ) do
      nil -> 0
      ai -> lev_ratio(ai["body"], d["body"])
    end
  end

  defp gte?(a, b), do: NaiveDateTime.compare(a, b) != :lt

  @doc "Prompt quality per app over AI drafts."
  def prompt_quality_analytics(tenant_id) do
    SQL.run(tenant_id, fn ->
      rows(
        Repo.query!(
          "SELECT a.id app_id,a.name,COUNT(*) drafts,AVG(x.ai_confidence)::float8 ai_confidence,AVG(x.fact_coverage)::float8 fact_coverage,AVG(x.human_effort_score)::float8 human_effort,AVG(x.prompt_quality_score)::float8 prompt_quality FROM draft_intelligence x JOIN review_drafts d ON d.id=x.draft_id JOIN reviews r ON r.id=d.review_id JOIN apps a ON a.id=r.app_id WHERE d.source LIKE '%ai%' GROUP BY a.id,a.name ORDER BY prompt_quality",
          []
        )
      )
    end)
  end

  # ------------------------------------------------------------------ response audits

  @doc "Flags published replies that contradict unsupported capabilities, stale facts or newer release notes."
  def audit_published_responses(tenant_id, limit \\ 500) do
    SQL.run(tenant_id, fn ->
      replies =
        rows(
          Repo.query!(
            "SELECT id,app_id,published_response_body FROM reviews WHERE published_response_body IS NOT NULL ORDER BY updated_at DESC LIMIT $1",
            [limit |> max(1) |> min(2000)]
          )
        )

      Enum.each(replies, &audit_reply/1)
      %{checked: length(replies)}
    end)
  end

  defp audit_reply(r) do
    body = String.downcase(r["published_response_body"] || "")

    meta =
      one(Repo.query!("SELECT unsupported_capabilities FROM app_metadata_expectations WHERE app_id=$1", [r["app_id"]])) ||
        %{}

    caps =
      (meta["unsupported_capabilities"] || "")
      |> String.split(~r/[\n,;]/)
      |> Enum.map(&(&1 |> String.trim() |> String.downcase()))
      |> Enum.reject(&(&1 == ""))

    supported? =
      Regex.match?(~r/\b(support|supports|supported|verfügbar|unterstützt|funktioniert|available|works)\b/iu, body)

    {contradiction, issues} =
      Enum.reduce(caps, {0, []}, fn cap, {score, issues} ->
        if String.contains?(body, cap) and supported?,
          do:
            {max(score, 80),
             issues ++
               ["Antwort könnte '#{cap}' als unterstützt darstellen, obwohl es als nicht unterstützt hinterlegt ist."]},
          else: {score, issues}
      end)

    stale_facts =
      rows(Repo.query!("SELECT fact_key,value FROM knowledge_facts WHERE app_id=$1 AND status='stale'", [r["app_id"]]))

    {stale, issues} =
      Enum.reduce(stale_facts, {0, issues}, fn f, {score, issues} ->
        terms = f["value"] |> to_string() |> Text.sig() |> Enum.take(3)

        if length(terms) >= 2 and Enum.all?(terms, &String.contains?(body, &1)),
          do: {max(score, 70), issues ++ ["Antwort ähnelt einem abgelaufenen Fakt: #{f["fact_key"]}."]},
          else: {score, issues}
      end)

    latest =
      scalar(
        Repo.query!("SELECT MAX(COALESCE(released_at,synced_at)) FROM release_notes WHERE app_id=$1", [r["app_id"]])
      )

    pub = published_at(r["id"])

    {stale, issues} =
      if pub != nil and latest != nil and SQL.ms(latest) - SQL.ms(pub) > 120 * SQL.day_ms() and
           Regex.match?(~r/\b(version|release|fixed|behoben|update)\b/iu, body),
         do:
           {max(stale, 40),
            issues ++
              ["Antwort enthält Release-/Fix-Aussagen und ist deutlich älter als die aktuellsten Release Notes."]},
         else: {stale, issues}

    Repo.query!(
      "INSERT INTO response_audits (review_id,contradiction_score,stale_score,issues_json,checked_at) VALUES ($1,$2,$3,$4,$5) ON CONFLICT (review_id) DO UPDATE SET contradiction_score=excluded.contradiction_score,stale_score=excluded.stale_score,issues_json=excluded.issues_json,checked_at=excluded.checked_at",
      [r["id"], contradiction, stale, Jason.encode!(issues), SQL.now()]
    )
  end

  defp published_at(review_id) do
    scalar(
      Repo.query!(
        "SELECT MIN(created_at) FROM audit_logs WHERE entity_type='review' AND entity_id=$1 AND event IN ('review.web_published','review.submitted','review.api_published')",
        [review_id]
      )
    )
  end

  # ------------------------------------------------------------------ alert fatigue

  @doc "Notification types with many unread notifications in 30 days (restricted viewers: only their apps)."
  def alert_fatigue_report(tenant_id, app_ids \\ nil) do
    SQL.run(tenant_id, fn ->
      Repo.query!(
        "SELECT type,COUNT(*) count,COUNT(*) FILTER (WHERE read_at IS NOT NULL) read_count,ROUND(100.0*COUNT(*) FILTER (WHERE read_at IS NOT NULL)/COUNT(*),1)::float8 read_pct FROM notifications WHERE created_at>=$1 AND ($2::text[] IS NULL OR app_id=ANY($2)) GROUP BY type HAVING COUNT(*)>=3 ORDER BY count DESC",
        [SQL.days_ago(30), app_ids]
      )
      |> rows()
      |> Enum.map(fn r ->
        fatigue = num(r["count"]) >= 10 and num(r["read_pct"]) < 25

        Map.merge(r, %{
          "fatigue" => fatigue,
          "suggestion" => if(fatigue, do: "Schwellenwert erhöhen oder Kanal reduzieren", else: nil)
        })
      end)
    end)
  end

  # ------------------------------------------------------------------ app health

  @doc "Product health per enabled app (0–100) with its components."
  def calculate_app_health_scores(tenant_id) do
    SQL.run(tenant_id, fn ->
      apps = rows(Repo.query!("SELECT id,name FROM apps WHERE enabled", []))
      Enum.each(apps, &app_health(&1["id"]))
      %{updated: length(apps)}
    end)
  end

  defp app_health(app_id) do
    since = SQL.days_ago(30)

    r =
      one(
        Repo.query!(
          "SELECT COUNT(*) count,AVG(rating)::float8 avg,COUNT(*) FILTER (WHERE rating<=2) low FROM reviews WHERE app_id=$1 AND COALESCE(apple_created_at,created_at)>=$2",
          [app_id, since]
        )
      )

    incidents =
      num(scalar(Repo.query!("SELECT COUNT(*) FROM incidents WHERE app_id=$1 AND status!='resolved'", [app_id])))

    regressions = open_regressions(app_id)

    sla =
      num(
        scalar(
          Repo.query!(
            "SELECT COUNT(*) FROM reviews WHERE app_id=$1 AND sla_breached_at IS NOT NULL AND sla_breached_at>=$2",
            [app_id, since]
          )
        )
      )

    churn =
      num(
        scalar(
          Repo.query!(
            "SELECT AVG(i.churn_risk)::float8 FROM review_insights i JOIN reviews r ON r.id=i.review_id WHERE r.app_id=$1 AND COALESCE(r.apple_created_at,r.created_at)>=$2",
            [app_id, since]
          )
        )
      )

    debt = debt(app_id)
    coverage = app_coverage(app_id)
    average = r["avg"]
    rating_score = if average, do: clamp((average - 1) / 4 * 100), else: 100
    count = num(r["count"])
    low_share = if count > 0, do: num(r["low"]) / count, else: 0

    components = %{
      rating: rating_score,
      lowRatingShare: low_share,
      openIncidents: incidents,
      regressions: regressions,
      slaBreaches: sla,
      churnRisk: churn,
      coverage: coverage * 100,
      productDebt: debt.score
    }

    score =
      clamp(
        js_round(
          rating_score * 0.35 + (1 - low_share) * 100 * 0.15 + coverage * 100 * 0.15 + (100 - debt.score) * 0.1 +
            (100 - churn) * 0.1 + max(0, 100 - incidents * 12 - regressions * 20 - sla * 3) * 0.15
        )
      )

    Repo.query!(
      "INSERT INTO app_health_scores (app_id,score,components_json,updated_at) VALUES ($1,$2,$3,$4) ON CONFLICT (app_id) DO UPDATE SET score=excluded.score,components_json=excluded.components_json,updated_at=excluded.updated_at",
      [app_id, score, SQL.encode(components), SQL.now()]
    )
  end

  defp app_coverage(app_id) do
    row =
      one(
        Repo.query!(
          "SELECT COUNT(*) FILTER (WHERE rating<=2) critical,COUNT(*) FILTER (WHERE rating<=2 AND published_response_body IS NOT NULL) answered FROM reviews WHERE app_id=$1 AND COALESCE(apple_created_at,created_at)>=$2",
          [app_id, SQL.days_ago(30)]
        )
      )

    critical = num(row["critical"])
    if critical > 0, do: num(row["answered"]) / critical, else: 1
  end

  # ------------------------------------------------------------------ briefs + board packs

  @doc "Daily executive brief per enabled app (write-once per day)."
  def generate_executive_briefs(tenant_id) do
    SQL.run(tenant_id, fn ->
      date = SQL.day_key(SQL.now())

      created =
        Repo.query!("SELECT id,name FROM apps WHERE enabled", [])
        |> rows()
        |> Enum.count(fn app ->
          if scalar(Repo.query!("SELECT 1 FROM executive_briefs WHERE app_id=$1 AND brief_date=$2", [app["id"], date])) do
            false
          else
            executive_brief(app, date)
          end
        end)

      %{created: created}
    end)
  end

  defp executive_brief(app, date) do
    health = one(Repo.query!("SELECT score,components_json FROM app_health_scores WHERE app_id=$1", [app["id"]]))
    issues = app["id"] |> issue_costs() |> Enum.take(3)

    risk =
      rows(
        Repo.query!(
          "SELECT version,platform,risk_score,components_json FROM release_risk_scores WHERE app_id=$1 ORDER BY updated_at DESC,risk_score DESC LIMIT 3",
          [app["id"]]
        )
      )

    questions = question_queue(5, [app["id"]])

    anomalies =
      scalar(
        Repo.query!(
          "SELECT COUNT(*) FROM review_v7_insights v JOIN reviews r ON r.id=v.review_id WHERE r.app_id=$1 AND (v.baseline_anomaly_score>=50 OR v.country_anomaly_score>=50)",
          [app["id"]]
        )
      )

    top_issue = List.first(issues)

    summary =
      [
        if(health && num(health["score"]) < 70, do: "Product Health #{health["score"]}/100"),
        if(top_issue && top_issue["cost_score"] >= 60,
          do: "Hoher Issue Cost: #{top_issue["title"]} (#{top_issue["cost_score"]}/100)"
        ),
        if(Enum.any?(risk, &(num(&1["risk_score"]) >= 60)), do: "Mindestens ein Release mit erhöhtem Risiko"),
        question_line(length(questions))
      ]
      |> Enum.reject(&is_nil/1)

    body = %{
      health: health && %{score: health["score"], components: SQL.decode(health["components_json"], %{})},
      topIssueCosts: issues,
      releaseRisks: Enum.map(risk, &Map.put(&1, "components", SQL.decode(&1["components_json"], %{}))),
      unansweredQuestions: questions,
      roadmapImpact: roadmap(app["id"]),
      anomalyCount: num(anomalies),
      generatedAt: SQL.now(),
      summary: summary
    }

    result =
      Repo.query!(
        "INSERT INTO executive_briefs (id,app_id,brief_date,body_json,created_at) VALUES ($1,$2,$3,$4,$5) ON CONFLICT DO NOTHING",
        [Ash.UUID.generate(), app["id"], date, SQL.encode(body), SQL.now()]
      )

    SQL.affected(result) > 0
  end

  defp question_line(0), do: nil
  defp question_line(1), do: "1 priorisierte unbeantwortete Frage"
  defp question_line(count), do: "#{count} priorisierte unbeantwortete Fragen"

  @doc "Monthly board pack per enabled app for the previous calendar month (write-once)."
  def generate_board_packs(tenant_id) do
    SQL.run(tenant_id, fn ->
      today = Date.utc_today()
      stop = NaiveDateTime.new!(Date.beginning_of_month(today), ~T[00:00:00.000])

      start =
        NaiveDateTime.new!(
          today |> Date.beginning_of_month() |> Date.add(-1) |> Date.beginning_of_month(),
          ~T[00:00:00.000]
        )

      start_key = SQL.js_iso(start)
      stop_key = SQL.js_iso(stop)

      created =
        Repo.query!("SELECT id,name FROM apps WHERE enabled", [])
        |> rows()
        |> Enum.count(fn app ->
          if scalar(
               Repo.query!("SELECT 1 FROM board_packs WHERE app_id=$1 AND period_start=$2 AND period_end=$3", [
                 app["id"],
                 start_key,
                 stop_key
               ])
             ) do
            false
          else
            board_pack(tenant_id, app, start, stop, start_key, stop_key)
          end
        end)

      %{created: created}
    end)
  end

  defp board_pack(tenant_id, app, start, stop, start_key, stop_key) do
    health = one(Repo.query!("SELECT score,components_json FROM app_health_scores WHERE app_id=$1", [app["id"]]))

    ratings =
      one(
        Repo.query!(
          "SELECT COUNT(*) count,AVG(rating)::float8 average,COUNT(*) FILTER (WHERE rating<=2) low FROM reviews WHERE app_id=$1 AND COALESCE(apple_created_at,created_at)>=$2 AND COALESCE(apple_created_at,created_at)<$3",
          [app["id"], start, stop]
        )
      )

    count = num(ratings["count"])

    body = %{
      period: %{start: start_key, end: stop_key},
      health: health && %{score: health["score"], components: SQL.decode(health["components_json"], %{})},
      ratings: %{
        count: count,
        average: num(ratings["average"]),
        lowShare: if(count > 0, do: num(ratings["low"]) / count, else: 0)
      },
      issueCosts: app["id"] |> issue_costs() |> Enum.take(10),
      productDebt: debt(app["id"]),
      roadmapImpact: roadmap(app["id"]),
      frictionMap: friction(app["id"]),
      responseEffectiveness: response_effectiveness(tenant_id, [app["id"]]),
      featureAdoption:
        rows(
          Repo.query!("SELECT * FROM feature_adoption_snapshots WHERE app_id=$1 ORDER BY generated_at DESC LIMIT 10", [
            app["id"]
          ])
        ),
      disclaimer: "Correlations and automated hypotheses are decision support, not causal proof."
    }

    result =
      Repo.query!(
        "INSERT INTO board_packs (id,app_id,period_start,period_end,title,body_json,created_at) VALUES ($1,$2,$3,$4,$5,$6,$7) ON CONFLICT DO NOTHING",
        [
          Ash.UUID.generate(),
          app["id"],
          start_key,
          stop_key,
          "#{app["name"]} · Board Pack #{String.slice(start_key, 0, 7)}",
          SQL.encode(body),
          SQL.now()
        ]
      )

    SQL.affected(result) > 0
  end

  # ------------------------------------------------------------------ dashboard sections

  @doc "App health rows (lowest first) for the given apps."
  def health_list(tenant_id, app_ids) do
    SQL.run(tenant_id, fn ->
      rows(
        Repo.query!(
          "SELECT h.*,a.name app_name FROM app_health_scores h JOIN apps a ON a.id=h.app_id WHERE ($1::text[] IS NULL OR h.app_id=ANY($1)) ORDER BY h.score",
          [app_ids]
        )
      )
    end)
  end

  @doc "Release risk rows (highest first, 30) for the given apps."
  def release_risk_list(tenant_id, app_ids) do
    SQL.run(tenant_id, fn ->
      rows(
        Repo.query!(
          "SELECT r.*,a.name app_name FROM release_risk_scores r JOIN apps a ON a.id=r.app_id WHERE ($1::text[] IS NULL OR r.app_id=ANY($1)) ORDER BY r.risk_score DESC,r.updated_at DESC LIMIT 30",
          [app_ids]
        )
      )
    end)
  end

  @doc "Replies flagged by the response audit for the given apps."
  def stale_responses(tenant_id, app_ids) do
    SQL.run(tenant_id, fn ->
      rows(
        Repo.query!(
          "SELECT a.*,r.title,r.rating,r.app_id,p.name app_name FROM response_audits a JOIN reviews r ON r.id=a.review_id JOIN apps p ON p.id=r.app_id WHERE (a.contradiction_score>0 OR a.stale_score>0) AND ($1::text[] IS NULL OR r.app_id=ANY($1)) ORDER BY GREATEST(a.contradiction_score,a.stale_score) DESC LIMIT 30",
          [app_ids]
        )
      )
    end)
  end

  @doc "Executive briefs for the given apps."
  def briefs_list(tenant_id, app_ids) do
    SQL.run(tenant_id, fn ->
      rows(
        Repo.query!(
          "SELECT b.*,a.name app_name FROM executive_briefs b JOIN apps a ON a.id=b.app_id WHERE ($1::text[] IS NULL OR b.app_id=ANY($1)) ORDER BY b.brief_date DESC,a.name LIMIT 30",
          [app_ids]
        )
      )
    end)
  end

  @doc "Board packs for the given apps (workspace-wide packs only for unrestricted viewers)."
  def board_packs_list(tenant_id, app_ids) do
    SQL.run(tenant_id, fn ->
      rows(
        Repo.query!(
          "SELECT b.*,a.name app_name FROM board_packs b LEFT JOIN apps a ON a.id=b.app_id WHERE ($1::text[] IS NULL OR b.app_id=ANY($1)) ORDER BY b.period_end DESC LIMIT 30",
          [app_ids]
        )
      )
    end)
  end

  # ------------------------------------------------------------------ run

  @doc "The hourly predictive pass (`runPredictiveIntelligence`)."
  def run(tenant_id) do
    %{
      reviews: enrich_v7_insights(tenant_id),
      risks: calculate_release_risk_scores(tenant_id),
      investigations: generate_investigation_briefs(tenant_id),
      adoption: calculate_feature_adoption(tenant_id),
      drafts: calculate_draft_intelligence(tenant_id),
      responses: audit_published_responses(tenant_id),
      health: calculate_app_health_scores(tenant_id),
      briefs: generate_executive_briefs(tenant_id),
      board: generate_board_packs(tenant_id)
    }
  end
end
