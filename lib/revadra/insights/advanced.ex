defmodule Revadra.Insights.Advanced do
  @moduledoc """
  Advanced review intelligence (port of `src/lib/advanced-intelligence.ts`): per-review severity, churn, billing and
  expectation heuristics, incident intelligence, release watchlists, phrase trends, cross-app signals, release
  evidence and draft quality scores. Runs every 10 minutes (`run/1`).
  """

  import Revadra.Insights.SQL, only: [rows: 1, one: 1, scalar: 1, column: 1, num: 1, clamp: 1, js_round: 1, avg: 1]

  alias Revadra.Insights.{SQL, Text}
  alias Revadra.Repo

  @positive MapSet.new(
              ~w(gut super toll perfekt danke funktioniert schnell liebe great good excellent love thanks works fast fixed helpful happy)
            )
  @negative MapSet.new(
              ~w(schlecht fehler problem crash absturz langsam kaputt unbrauchbar enttäuscht nervig bug bad broken slow crashes issue terrible awful useless annoying error fail failed)
            )
  @churn [
    "deinstall",
    "gekünd",
    "kündig",
    "wechsel",
    "lösche die app",
    "nie wieder",
    "uninstall",
    "cancel",
    "canceled",
    "cancelled",
    "switching",
    "delete the app",
    "never again",
    "moving to"
  ]
  @billing ~w(abo abonnement zahlung bezahlt preis kosten geld refund rückerstatt rechnung billing subscription payment charged charge price money purchase renewal)
  @expectations [
    {"offline", ["offline"]},
    {"sync", ["sync", "synchron"]},
    {"carplay", ["carplay"]},
    {"ipad", ["ipad", "tablet"]},
    {"family_sharing", ["familienfreigabe", "family sharing"]},
    {"free", ["kostenlos", "gratis", "free"]},
    {"widget", ["widget"]},
    {"export", ["export"]},
    {"dark_mode", ["dark mode", "dunkelmodus"]},
    {"watch", ["apple watch", "watch app"]}
  ]
  @meta_words [
    "beschreibung",
    "app store",
    "store text",
    "screenshot",
    "bilder",
    "versprochen",
    "beworben",
    "advertised",
    "description",
    "screenshots",
    "store listing",
    "says that",
    "promised",
    "expected"
  ]

  # ------------------------------------------------------------------ text heuristics

  @doc "Sentiment in -1..1 from positive/negative word counts."
  def sentiment(text) do
    ts = Text.tokens(text)

    if ts == [] do
      0
    else
      score =
        Enum.reduce(ts, 0, fn t, acc ->
          acc + if(MapSet.member?(@positive, t), do: 1, else: 0) - if(MapSet.member?(@negative, t), do: 1, else: 0)
        end)

      score |> Kernel./(max(2, :math.sqrt(length(ts)))) |> max(-1) |> min(1)
    end
  end

  @doc "Hash of up to 30 sorted distinct tokens (nil below 3 tokens)."
  def duplicate_key(text) do
    significant = text |> Text.tokens() |> Enum.uniq() |> Enum.sort() |> Enum.take(30)
    if length(significant) >= 3, do: Text.hash(Enum.join(significant, "|")), else: nil
  end

  @doc "Stable reviewer key per app/source/nickname."
  def reviewer_key(review) do
    nick = Text.norm(to_string(review["reviewer_nickname"] || ""))
    if nick == "", do: nil, else: Text.hash("#{review["app_id"]}|#{review["source"] || "app_store"}|#{nick}")
  end

  defp expectation_signals(lower, unsupported) do
    unsupported_lower = String.downcase(unsupported)

    for {key, words} <- @expectations, Enum.any?(words, &String.contains?(lower, &1)) do
      if unsupported_lower != "" and Enum.any?(words, &String.contains?(unsupported_lower, &1)),
        do: "#{key}:unsupported",
        else: "#{key}:expected"
    end
  end

  # ------------------------------------------------------------------ resolution score

  @doc "Resolution evidence of a review (0–100) and its reasons."
  def resolution_score(tenant_id, review_id) do
    SQL.run(tenant_id, fn -> do_resolution_score(review_id) end)
  end

  defp do_resolution_score(review_id) do
    case one(Repo.query!("SELECT * FROM reviews WHERE id=$1", [review_id])) do
      nil ->
        %{score: 0, reason: "Review not found"}

      review ->
        revisions =
          rows(
            Repo.query!(
              "SELECT previous_rating,new_rating,previous_body,new_body FROM review_revisions WHERE review_id=$1 ORDER BY detected_at",
              [review_id]
            )
          )

        follow =
          scalar(
            Repo.query!(
              "SELECT COUNT(*) FROM followup_campaign_reviews WHERE review_id=$1 AND status='draft_ready'",
              [review_id]
            )
          )

        fixed =
          scalar(
            Repo.query!(
              "SELECT COUNT(*) FROM known_issue_reviews x JOIN known_issues k ON k.id=x.known_issue_id WHERE x.review_id=$1 AND k.status='fixed'",
              [review_id]
            )
          )

        steps = [
          {review["published_response_body"] not in [nil, ""], 15, "public response"},
          {Enum.any?(revisions, &(num(&1["new_rating"]) > num(&1["previous_rating"]))), 35, "rating improved"},
          {Enum.any?(revisions, &(num(&1["new_rating"]) < num(&1["previous_rating"]))), -15, "rating worsened"},
          {Enum.any?(revisions, fn r ->
             num(r["new_rating"]) == num(r["previous_rating"]) and
               sentiment(r["new_body"] || "") > sentiment(r["previous_body"] || "") + 0.2
           end), 15, "text sentiment improved"},
          {num(follow) > 0, 15, "follow-up prepared"},
          {num(fixed) > 0, 20, "linked issue fixed"}
        ]

        {score, reasons} =
          Enum.reduce(steps, {0, []}, fn
            {true, points, reason}, {score, reasons} -> {score + points, [reason | reasons]}
            _, acc -> acc
          end)

        reason = if reasons == [], do: "no resolution evidence yet", else: reasons |> Enum.reverse() |> Enum.join(", ")
        %{score: clamp(score), reason: reason}
    end
  end

  # ------------------------------------------------------------------ insight candidates

  @doc """
  Reviews whose insight must be (re)computed, most urgent first. Only real input changes mark an insight stale (the
  review itself, a new incident link or resolution, a fixed linked known issue, a prepared follow-up, an outage mode
  or store-metadata change for its app) plus a daily refresh of the last 30 days.
  """
  def insight_candidates(tenant_id, limit), do: SQL.run(tenant_id, fn -> candidates(limit) end)

  defp candidates(limit) do
    week = SQL.days_ago(7)
    month = SQL.days_ago(30)
    day = SQL.days_ago(1)

    acc = {[], MapSet.new()}

    acc =
      take(acc, limit, fn n ->
        Repo.query!(
          "SELECT r.id FROM reviews r LEFT JOIN review_insights i ON i.review_id=r.id WHERE r.updated_at>=$1 AND (i.review_id IS NULL OR i.updated_at<r.updated_at) ORDER BY r.updated_at DESC LIMIT $2",
          [week, n]
        )
      end)

    acc =
      take(acc, limit, fn n ->
        Repo.query!(
          "SELECT x.review_id FROM incident_reviews x JOIN incidents n ON n.id=x.incident_id JOIN review_insights i ON i.review_id=x.review_id WHERE x.created_at>i.updated_at OR n.resolved_at>i.updated_at LIMIT $1",
          [n]
        )
      end)

    acc =
      take(acc, limit, fn n ->
        Repo.query!(
          "SELECT x.review_id FROM known_issue_reviews x JOIN known_issues k ON k.id=x.known_issue_id JOIN review_insights i ON i.review_id=x.review_id WHERE x.created_at>i.updated_at OR (k.status='fixed' AND k.resolved_at>i.updated_at) LIMIT $1",
          [n]
        )
      end)

    acc =
      take(acc, limit, fn n ->
        Repo.query!(
          "SELECT x.review_id FROM followup_campaign_reviews x JOIN review_insights i ON i.review_id=x.review_id WHERE x.status='draft_ready' AND x.updated_at>i.updated_at LIMIT $1",
          [n]
        )
      end)

    outages =
      rows(
        Repo.query!(
          "SELECT app_id,GREATEST(MAX(started_at),MAX(ended_at)) changed_at FROM outage_modes GROUP BY app_id HAVING GREATEST(MAX(started_at),MAX(ended_at))>=$1",
          [week]
        )
      )

    acc =
      Enum.reduce(outages, acc, fn o, acc ->
        take(acc, limit, fn n ->
          Repo.query!(
            "SELECT r.id FROM reviews r JOIN review_insights i ON i.review_id=r.id WHERE r.app_id=$1 AND r.status NOT IN ('published','pending_publish','ignored','no_reply','imported') AND i.updated_at<$2 LIMIT $3",
            [o["app_id"], o["changed_at"], n]
          )
        end)
      end)

    acc =
      take(acc, limit, fn n ->
        Repo.query!(
          "SELECT r.id FROM reviews r WHERE COALESCE(r.apple_created_at,r.created_at)>=$1 AND NOT EXISTS(SELECT 1 FROM review_insights i WHERE i.review_id=r.id) ORDER BY COALESCE(r.apple_created_at,r.created_at) DESC LIMIT $2",
          [month, n]
        )
      end)

    acc =
      if MapSet.size(elem(acc, 1)) < limit and
           num(scalar(Repo.query!("SELECT COUNT(*) FROM review_insights", []))) <
             num(scalar(Repo.query!("SELECT COUNT(*) FROM reviews", []))) do
        take(acc, limit, fn n ->
          Repo.query!(
            "SELECT r.id FROM reviews r WHERE r.app_id IN (SELECT id FROM apps) AND NOT EXISTS(SELECT 1 FROM review_insights i WHERE i.review_id=r.id) LIMIT $1",
            [n]
          )
        end)
      else
        acc
      end

    metadata =
      rows(Repo.query!("SELECT app_id,updated_at FROM app_metadata_expectations WHERE updated_at>=$1", [week]))

    acc =
      Enum.reduce(metadata, acc, fn m, acc ->
        take(acc, limit, fn n ->
          Repo.query!(
            "SELECT r.id FROM reviews r JOIN review_insights i ON i.review_id=r.id WHERE r.app_id=$1 AND i.updated_at<$2 LIMIT $3",
            [m["app_id"], m["updated_at"], n]
          )
        end)
      end)

    {ids, _} =
      take(acc, limit, fn n ->
        Repo.query!(
          "SELECT r.id FROM reviews r JOIN review_insights i ON i.review_id=r.id WHERE r.app_id IN (SELECT id FROM apps) AND COALESCE(r.apple_created_at,r.created_at)>=$1 AND i.updated_at<$2 ORDER BY i.updated_at LIMIT $3",
          [month, day, n]
        )
      end)

    Enum.reverse(ids)
  end

  defp take({ids, seen} = acc, limit, query) do
    remaining = limit - MapSet.size(seen)

    if remaining <= 0 do
      acc
    else
      query.(remaining)
      |> column()
      |> Enum.reduce({ids, seen}, fn id, {ids, seen} ->
        if MapSet.member?(seen, id), do: {ids, seen}, else: {[id | ids], MapSet.put(seen, id)}
      end)
    end
  end

  # ------------------------------------------------------------------ review insights

  @doc "Computes (or refreshes) review insights for up to `limit` candidate reviews."
  def enrich_review_insights(tenant_id, limit \\ 100) do
    SQL.run(tenant_id, fn ->
      ids = candidates(limit |> max(1) |> min(500))
      processed = Enum.count(ids, &enrich_review(tenant_id, &1))
      %{processed: processed}
    end)
  end

  defp enrich_review(tenant_id, id) do
    case one(Repo.query!("SELECT * FROM reviews WHERE id=$1", [id])) do
      nil -> false
      review -> enrich_one(tenant_id, review)
    end
  end

  defp enrich_one(_tenant_id, review) do
    meta =
      one(
        Repo.query!(
          "SELECT unsupported_capabilities,store_claims FROM app_metadata_expectations WHERE app_id=$1",
          [review["app_id"]]
        )
      ) || %{}

    text = [review["title"], review["body"]] |> Enum.reject(&(&1 in [nil, ""])) |> Enum.join(" ")
    lower = String.downcase(text)
    rating = num(review["rating"])

    churn =
      clamp(if(Text.includes_any?(lower, @churn), do: 72, else: 0) + rating_churn(rating))

    billing = Text.includes_any?(lower, @billing)
    expectation = expectation_signals(lower, to_string(meta["unsupported_capabilities"] || ""))

    claims =
      (meta["store_claims"] || "")
      |> String.split(~r/[\n,;]/)
      |> Enum.map(&(&1 |> String.trim() |> String.downcase()))
      |> Enum.filter(&(&1 != "" and String.contains?(lower, &1)))
      |> Enum.map(&"claim:#{&1}")

    metadata = Enum.uniq(Enum.filter(@meta_words, &String.contains?(lower, &1)) ++ claims)
    senti = sentiment(text)

    rev =
      one(
        Repo.query!(
          "SELECT previous_body,new_body,previous_rating,new_rating FROM review_revisions WHERE review_id=$1 ORDER BY detected_at DESC LIMIT 1",
          [review["id"]]
        )
      )

    shift =
      if rev && num(rev["previous_rating"]) == num(rev["new_rating"]),
        do: sentiment(rev["new_body"] || "") - sentiment(rev["previous_body"] || ""),
        else: 0

    outage =
      one(
        Repo.query!("SELECT id,sla_hours FROM outage_modes WHERE app_id=$1 AND status='active' LIMIT 1", [
          review["app_id"]
        ])
      )

    incident =
      num(
        scalar(
          Repo.query!(
            "SELECT COUNT(*) FROM incident_reviews x JOIN incidents n ON n.id=x.incident_id WHERE x.review_id=$1 AND n.status!='resolved'",
            [review["id"]]
          )
        )
      )

    severity =
      base_severity(rating) + js_round(churn * 0.35) + if(billing, do: 18, else: 0) +
        if(expectation != [], do: 8, else: 0) + if(incident > 0, do: 18, else: 0) + if(outage, do: 20, else: 0)

    spam = review["spam_state"]
    severity = if spam not in [nil, "", "clean", "unchecked"], do: min(severity, 20), else: severity
    severity = clamp(severity)

    resolution = do_resolution_score(review["id"])
    at = SQL.now()

    Repo.query!(
      """
      INSERT INTO review_insights (review_id,reviewer_key,churn_risk,expectation_gap_json,metadata_feedback_json,billing_sensitive,sentiment_score,sentiment_shift,duplicate_group_key,severity_score,resolution_score,resolution_reason,detected_at,updated_at)
      VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,$13,$13)
      ON CONFLICT (review_id) DO UPDATE SET reviewer_key=excluded.reviewer_key,churn_risk=excluded.churn_risk,expectation_gap_json=excluded.expectation_gap_json,metadata_feedback_json=excluded.metadata_feedback_json,billing_sensitive=excluded.billing_sensitive,sentiment_score=excluded.sentiment_score,sentiment_shift=excluded.sentiment_shift,duplicate_group_key=excluded.duplicate_group_key,severity_score=excluded.severity_score,resolution_score=excluded.resolution_score,resolution_reason=excluded.resolution_reason,updated_at=excluded.updated_at
      """,
      [
        review["id"],
        reviewer_key(review),
        churn,
        Jason.encode!(expectation),
        Jason.encode!(metadata),
        billing,
        senti / 1,
        shift / 1,
        duplicate_key(text),
        severity,
        resolution.score,
        resolution.reason,
        at
      ]
    )

    if outage && severity >= 70, do: escalate_outage(review, outage, at)
    true
  end

  defp rating_churn(rating) when rating <= 1, do: 18
  defp rating_churn(2), do: 8
  defp rating_churn(_), do: 0

  defp base_severity(rating) when rating <= 1, do: 38
  defp base_severity(2), do: 28
  defp base_severity(3), do: 12
  defp base_severity(_), do: 0

  defp escalate_outage(review, outage, at) do
    Repo.query!(
      """
      INSERT INTO review_triage_state (review_id,rule_id,priority,route,applied_at,updated_at) VALUES ($1,NULL,'urgent','support',$2,$2)
      ON CONFLICT (review_id) DO UPDATE SET rule_id=NULL,priority='urgent',route='support',applied_at=excluded.applied_at,updated_at=excluded.updated_at
      WHERE review_triage_state.rule_id IS NOT NULL OR review_triage_state.priority!='urgent' OR review_triage_state.route!='support'
      """,
      [review["id"], at]
    )

    if num(outage["sla_hours"]) > 0 do
      due = NaiveDateTime.add(SQL.now(), num(outage["sla_hours"]) * 3600, :second)

      Repo.query!(
        "UPDATE reviews SET sla_due_at=$1,sla_warned_at=NULL,sla_breached_at=NULL WHERE id=$2 AND status NOT IN ('published','pending_publish','ignored') AND (sla_due_at IS NULL OR sla_due_at>$1)",
        [due, review["id"]]
      )
    end
  end

  # ------------------------------------------------------------------ reviewer journey

  @doc "All reviews of the same reviewer for the app plus the revisions of this review (nil if not found)."
  def reviewer_journey(tenant_id, review_id) do
    SQL.run(tenant_id, fn ->
      case one(
             Repo.query!(
               "SELECT r.*,i.reviewer_key AS insight_reviewer_key FROM reviews r LEFT JOIN review_insights i ON i.review_id=r.id WHERE r.id=$1",
               [review_id]
             )
           ) do
        nil ->
          nil

        row ->
          key = row["insight_reviewer_key"] || reviewer_key(row)

          linked =
            if key do
              rows(
                Repo.query!(
                  "SELECT r.id,r.rating,r.title,r.body,r.status,r.published_response_body,r.source,r.app_version,r.apple_created_at,r.created_at,r.updated_at,i.sentiment_score,i.resolution_score FROM reviews r JOIN review_insights i ON i.review_id=r.id WHERE i.reviewer_key=$1 AND r.app_id=$2 ORDER BY COALESCE(r.apple_created_at,r.created_at)",
                  [key, row["app_id"]]
                )
              )
            else
              []
            end

          journey = if Enum.any?(linked, &(&1["id"] == row["id"])), do: linked, else: linked ++ [row]

          revisions =
            rows(Repo.query!("SELECT * FROM review_revisions WHERE review_id=$1 ORDER BY detected_at", [review_id]))

          %{review_id: review_id, reviewer_key: key, reviews: journey, revisions: revisions}
      end
    end)
  end

  # ------------------------------------------------------------------ incident intelligence

  @doc "Root-cause hypothesis, confidence, time to signal, regression and canary score of every open incident."
  def analyze_incidents(tenant_id) do
    SQL.run(tenant_id, fn ->
      incidents = rows(Repo.query!("SELECT * FROM incidents WHERE status!='resolved'", []))
      updated = Enum.count(incidents, &analyze_incident(tenant_id, &1))
      %{updated: updated}
    end)
  end

  defp analyze_incident(tenant_id, incident) do
    review_rows =
      rows(
        Repo.query!(
          "SELECT r.id,r.rating,r.app_version,r.territory,COALESCE(r.apple_created_at,r.created_at) created_at FROM incident_reviews x JOIN reviews r ON r.id=x.review_id WHERE x.incident_id=$1 ORDER BY 5",
          [incident["id"]]
        )
      )

    if review_rows == [] do
      false
    else
      write_incident_intelligence(tenant_id, incident, review_rows)
      true
    end
  end

  defp write_incident_intelligence(tenant_id, incident, review_rows) do
    count = length(review_rows)
    mean = avg(Enum.map(review_rows, &num(&1["rating"])))

    top_version =
      review_rows
      |> Enum.map(& &1["app_version"])
      |> Enum.reject(&(&1 in [nil, ""]))
      |> SQL.count_ordered()
      |> SQL.sort_counts_desc()
      |> List.first()

    concentration = if top_version, do: elem(top_version, 1) / count, else: 0
    first = List.first(review_rows)["created_at"]
    last = List.last(review_rows)["created_at"]
    hours = max(1, (SQL.ms(last) - SQL.ms(first)) / 3_600_000)
    temporal = min(1, count / max(3, hours))

    confidence =
      clamp(js_round(min(45, count * 8) + (5 - mean) * 8 + concentration * 20 + temporal * 15))

    words = top_keywords(incident["id"])
    word_text = words |> Enum.take(4) |> Enum.map_join(", ", fn {w, c} -> "#{w} (#{c})" end)

    label =
      if incident["label_id"],
        do: one(Repo.query!("SELECT name FROM review_labels WHERE id=$1", [incident["label_id"]])),
        else: nil

    hypothesis =
      [
        if(label && label["name"] not in [nil, ""], do: "Betroffene Funktion: #{label["name"]}.", else: ""),
        if(top_version,
          do: "Starke Häufung in Version #{elem(top_version, 0)} (#{js_round(concentration * 100)}%).",
          else: ""
        ),
        if(word_text != "", do: "Häufige Begriffe: #{word_text}.", else: "")
      ]
      |> Enum.reject(&(&1 == ""))
      |> Enum.join(" ")
      |> case do
        "" -> "Noch zu wenig strukturierte Evidenz für eine Root-Cause-Hypothese."
        text -> text
      end

    previous =
      if incident["label_id"] do
        one(
          Repo.query!(
            "SELECT k.id,k.title,k.resolved_at FROM known_issues k JOIN incidents old ON old.known_issue_id=k.id WHERE k.app_id=$1 AND old.label_id=$2 AND k.status='fixed' AND k.resolved_at<$3 ORDER BY k.resolved_at DESC LIMIT 1",
            [incident["app_id"], incident["label_id"], incident["created_at"]]
          )
        )
      end

    time_to_signal = max(0, js_round((SQL.ms(incident["created_at"]) - SQL.ms(first)) / 60_000))

    version_reviews =
      if incident["app_version"] do
        num(
          scalar(
            Repo.query!("SELECT COUNT(*) FROM reviews WHERE app_id=$1 AND app_version=$2", [
              incident["app_id"],
              incident["app_version"]
            ])
          )
        )
      else
        0
      end

    canary =
      if version_reviews > 0 and version_reviews <= 50,
        do: clamp(js_round(count / version_reviews * 100 + (5 - mean) * 12)),
        else: 0

    actions =
      [
        {confidence >= 70, "Engineering prüfen"},
        {previous != nil, "Regression prüfen"},
        {Enum.any?(words, fn {w, _} -> w in ~w(description beschreibung screenshot advertised versprochen) end),
         "Store-Metadaten prüfen"},
        {mean <= 2, "Support-FAQ/Antwortleitfaden aktualisieren"},
        {count >= 5, "Known Issue anlegen oder aktualisieren"},
        {canary >= 55, "Release engmaschig beobachten"}
      ]
      |> Enum.filter(&elem(&1, 0))
      |> Enum.map(&elem(&1, 1))

    Repo.query!(
      """
      INSERT INTO incident_intelligence (incident_id,root_cause_hypothesis,confidence_score,first_signal_at,time_to_signal_minutes,regression_of_known_issue_id,canary_score,suggested_actions_json,updated_at)
      VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9)
      ON CONFLICT (incident_id) DO UPDATE SET root_cause_hypothesis=excluded.root_cause_hypothesis,confidence_score=excluded.confidence_score,first_signal_at=excluded.first_signal_at,time_to_signal_minutes=excluded.time_to_signal_minutes,regression_of_known_issue_id=excluded.regression_of_known_issue_id,canary_score=excluded.canary_score,suggested_actions_json=excluded.suggested_actions_json,updated_at=excluded.updated_at
      """,
      [
        incident["id"],
        hypothesis,
        confidence,
        first,
        time_to_signal,
        previous && previous["id"],
        canary,
        Jason.encode!(actions),
        SQL.now()
      ]
    )

    if previous && confidence >= 60 do
      Revadra.Audit.log(tenant_id, "incident.regression_detected",
        entity_type: "incident",
        entity_id: incident["id"],
        actor: "worker",
        detail: %{knownIssueId: previous["id"], confidence: confidence}
      )
    end
  end

  defp top_keywords(incident_id) do
    Repo.query!(
      "SELECT r.title,r.body FROM incident_reviews x JOIN reviews r ON r.id=x.review_id WHERE x.incident_id=$1",
      [incident_id]
    )
    |> rows()
    |> Enum.flat_map(&Text.tokens("#{&1["title"] || ""} #{&1["body"] || ""}"))
    |> SQL.count_ordered()
    |> SQL.sort_counts_desc()
    |> Enum.take(8)
  end

  # ------------------------------------------------------------------ watchlists

  @doc "Release watchlists: ≥2 matching reviews in 7 days raise one cross-app signal per watchlist and day."
  def evaluate_watchlists(tenant_id) do
    SQL.run(tenant_id, fn ->
      items = rows(Repo.query!("SELECT * FROM release_watchlists WHERE active", []))
      alerts = Enum.count(items, &evaluate_watchlist/1)
      %{checked: length(items), alerts: alerts}
    end)
  end

  defp evaluate_watchlist(item) do
    keywords =
      item["keywords_json"]
      |> SQL.decode([])
      |> List.wrap()
      |> Enum.map(&String.downcase(to_string(&1)))
      |> Enum.reject(&(&1 == ""))

    if keywords == [] do
      false
    else
      found =
        rows(
          Repo.query!(
            "SELECT id,title,body,rating,app_version FROM reviews WHERE app_id=$1 AND COALESCE(apple_created_at,created_at)>=$2 AND ($3::text IS NULL OR app_version=$3)",
            [item["app_id"], SQL.days_ago(7), item["version"]]
          )
        )

      matches =
        Enum.filter(found, fn r ->
          haystack = String.downcase("#{r["title"] || ""} #{r["body"] || ""}")
          Enum.any?(keywords, &String.contains?(haystack, &1))
        end)

      if length(matches) >= 2 do
        key = "watchlist:#{item["id"]}:#{SQL.day_key(SQL.now())}"

        if is_nil(scalar(Repo.query!("SELECT 1 FROM cross_app_signals WHERE signal_key=$1", [key]))) do
          version_text = if item["version"], do: " für Version #{item["version"]}", else: ""
          at = SQL.now()

          Repo.query!(
            "INSERT INTO cross_app_signals (id,signal_key,title,summary,confidence_score,app_ids_json,review_count,status,created_at,updated_at) VALUES ($1,$2,$3,$4,$5,$6,$7,'open',$8,$8)",
            [
              Ash.UUID.generate(),
              key,
              "Watchlist: #{item["topic"]}",
              "#{length(matches)} passende Reviews in den letzten 7 Tagen#{version_text}.",
              clamp(40 + length(matches) * 10),
              Jason.encode!([item["app_id"]]),
              length(matches),
              at
            ]
          )
        end

        true
      else
        false
      end
    end
  end

  # ------------------------------------------------------------------ canaries + coverage

  @doc "Canary score of the newest five versions per enabled app (versions with at most 50 reviews)."
  def release_canary_scores(tenant_id) do
    SQL.run(tenant_id, fn ->
      apps = rows(Repo.query!("SELECT id,name FROM apps WHERE enabled ORDER BY name", []))

      by_app =
        Repo.query!(
          "SELECT app_id,app_version AS version,MIN(COALESCE(apple_created_at,created_at)) first_seen,COUNT(*) count,AVG(rating)::float8 avg_rating,COUNT(*) FILTER (WHERE rating<=2) low FROM reviews WHERE app_id IN (SELECT id FROM apps WHERE enabled) AND app_version IS NOT NULL GROUP BY app_id,app_version",
          []
        )
        |> rows()
        |> Enum.group_by(& &1["app_id"])

      apps
      |> Enum.flat_map(fn app ->
        by_app
        |> Map.get(app["id"], [])
        |> Enum.sort_by(&SQL.ms(&1["first_seen"]), :desc)
        |> Enum.take(5)
        |> Enum.flat_map(fn v ->
          count = num(v["count"])

          if count == 0 or count > 50 do
            []
          else
            low_share = num(v["low"]) / count
            score = clamp(js_round(low_share * 65 + (5 - num(v["avg_rating"])) * 10 + if(count <= 10, do: 10, else: 0)))

            [
              %{
                app_id: app["id"],
                app_name: app["name"],
                version: v["version"],
                count: count,
                average_rating: num(v["avg_rating"]),
                low_rating_share: low_share,
                canary_score: score,
                stage: canary_stage(count)
              }
            ]
          end
        end)
      end)
      |> Enum.sort_by(& &1.canary_score, :desc)
    end)
  end

  defp canary_stage(count) when count <= 10, do: 10
  defp canary_stage(count) when count <= 25, do: 25
  defp canary_stage(_), do: 50

  @doc "How well critical reviews, incidents, feature requests and fixes are handled per enabled app (lowest first)."
  def review_coverage_by_app(tenant_id) do
    SQL.run(tenant_id, fn ->
      critical =
        Repo.query!(
          "SELECT r.app_id,COUNT(*) total,COUNT(*) FILTER (WHERE r.published_response_body IS NOT NULL) answered FROM reviews r JOIN review_insights i ON i.review_id=r.id WHERE r.app_id IN (SELECT id FROM apps WHERE enabled) AND i.severity_score>=60 GROUP BY r.app_id",
          []
        )
        |> rows()
        |> Map.new(&{&1["app_id"], &1})

      grouped = fn result -> result |> rows() |> Map.new(&{&1["app_id"], num(&1["count"])}) end
      incidents = grouped.(Repo.query!("SELECT app_id,COUNT(*) count FROM incidents GROUP BY app_id", []))

      investigated =
        grouped.(
          Repo.query!(
            "SELECT app_id,COUNT(*) count FROM incidents WHERE known_issue_id IS NOT NULL OR github_issue_number IS NOT NULL OR status!='open' GROUP BY app_id",
            []
          )
        )

      feature_reviews =
        grouped.(
          Repo.query!(
            "SELECT r.app_id,COUNT(*) count FROM reviews r WHERE r.app_id IN (SELECT id FROM apps WHERE enabled) AND r.id IN (SELECT a.review_id FROM review_label_assignments a JOIN review_labels l ON l.id=a.label_id WHERE l.slug='feature-request') GROUP BY r.app_id",
            []
          )
        )

      feature_linked =
        grouped.(
          Repo.query!(
            "SELECT r.app_id,COUNT(*) count FROM reviews r WHERE r.app_id IN (SELECT id FROM apps WHERE enabled) AND r.id IN (SELECT review_id FROM feature_request_reviews) GROUP BY r.app_id",
            []
          )
        )

      fixed =
        grouped.(Repo.query!("SELECT app_id,COUNT(*) count FROM known_issues WHERE status='fixed' GROUP BY app_id", []))

      campaigns =
        grouped.(
          Repo.query!(
            "SELECT app_id,COUNT(DISTINCT known_issue_id) count FROM followup_campaigns GROUP BY app_id",
            []
          )
        )

      Repo.query!("SELECT id,name FROM apps WHERE enabled", [])
      |> rows()
      |> Enum.map(fn app ->
        id = app["id"]
        total_critical = num(get_in(critical, [id, "total"]))
        answered = num(get_in(critical, [id, "answered"]))
        inc = Map.get(incidents, id, 0)
        inv = Map.get(investigated, id, 0)
        fr = Map.get(feature_reviews, id, 0)
        fl = Map.get(feature_linked, id, 0)
        fx = Map.get(fixed, id, 0)
        cp = Map.get(campaigns, id, 0)

        score =
          clamp(
            js_round(rate(answered, total_critical) * 35 + rate(inv, inc) * 25 + rate(fl, fr) * 20 + rate(cp, fx) * 20)
          )

        %{
          app_id: id,
          app_name: app["name"],
          score: score,
          total_critical: total_critical,
          answered: answered,
          incidents: inc,
          investigated: inv,
          feature_reviews: fr,
          feature_linked: fl,
          fixed_eligible: fx,
          campaigns: cp
        }
      end)
      |> Enum.sort_by(& &1.score)
    end)
  end

  defp rate(_n, 0), do: 1
  defp rate(n, d), do: n / d

  # ------------------------------------------------------------------ phrase trends

  @doc """
  Hot phrases per enabled app: rolling 7-day window vs. the 7 days before, top 40 tokens with count ≥ 2. Stored with
  day-granular keys; a re-run on the same day replaces that day's snapshot (no primary-key collision).
  """
  def recalculate_phrase_trends(tenant_id) do
    SQL.run(tenant_id, fn ->
      now = SQL.now()
      period_start = SQL.days_ago(7)
      previous_start = SQL.days_ago(14)
      start_key = SQL.day_key(period_start)
      end_key = SQL.day_key(now)

      updated =
        Repo.query!("SELECT id FROM apps WHERE enabled", [])
        |> column()
        |> Enum.reduce(0, fn app_id, updated ->
          current = phrase_counts(app_id, period_start, now)
          previous = phrase_counts(app_id, previous_start, period_start) |> Map.new()
          top = current |> SQL.sort_counts_desc() |> Enum.take(40) |> Enum.filter(fn {_, n} -> n >= 2 end)

          Repo.query!("DELETE FROM phrase_trends WHERE app_id=$1 AND period_end>=$2", [app_id, end_key])

          Enum.each(top, fn {phrase, n} ->
            prev = Map.get(previous, phrase, 0)

            Repo.query!(
              """
              INSERT INTO phrase_trends (id,app_id,phrase,period_start,period_end,count,previous_count,delta,updated_at) VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9)
              ON CONFLICT (app_id,phrase,period_start,period_end) DO UPDATE SET count=excluded.count,previous_count=excluded.previous_count,delta=excluded.delta,updated_at=excluded.updated_at
              """,
              [
                Text.hash("#{app_id}:#{phrase}:#{start_key}:#{end_key}"),
                app_id,
                phrase,
                start_key,
                end_key,
                n,
                prev,
                n - prev,
                SQL.now()
              ]
            )
          end)

          updated + length(top)
        end)

      %{updated: updated}
    end)
  end

  defp phrase_counts(app_id, from, to) do
    Repo.query!(
      "SELECT title,body FROM reviews WHERE app_id=$1 AND COALESCE(apple_created_at,created_at)>=$2 AND COALESCE(apple_created_at,created_at)<$3",
      [app_id, from, to]
    )
    |> rows()
    |> Enum.flat_map(&Enum.uniq(Text.tokens("#{&1["title"] || ""} #{&1["body"] || ""}")))
    |> SQL.count_ordered()
  end

  # ------------------------------------------------------------------ cross-app patterns

  @doc "A label with ≥2 negative reviews in ≥2 apps within 7 days becomes one cross-app signal (updated in place)."
  def detect_cross_app_patterns(tenant_id) do
    SQL.run(tenant_id, fn ->
      groups =
        Repo.query!(
          "SELECT l.id label_id,l.name label_name,r.app_id,COUNT(DISTINCT r.id) count FROM review_label_assignments x JOIN review_labels l ON l.id=x.label_id JOIN reviews r ON r.id=x.review_id WHERE r.rating<=3 AND l.enabled AND COALESCE(r.apple_created_at,r.created_at)>=$1 GROUP BY l.id,l.name,r.app_id HAVING COUNT(DISTINCT r.id)>=2 ORDER BY l.id,r.app_id",
          [SQL.days_ago(7)]
        )
        |> rows()
        |> Enum.chunk_by(& &1["label_id"])

      signals =
        Enum.count(groups, fn rows ->
          if length(rows) < 2 do
            false
          else
            upsert_cross_app_signal(rows)
            true
          end
        end)

      %{signals: signals}
    end)
  end

  defp upsert_cross_app_signal(groups) do
    first = List.first(groups)
    review_count = groups |> Enum.map(&num(&1["count"])) |> Enum.sum()
    app_ids = Enum.map(groups, & &1["app_id"])
    confidence = clamp(35 + length(groups) * 15 + review_count * 4)
    key = "label:#{first["label_id"]}"
    title = "App-übergreifendes Muster: #{first["label_name"]}"
    summary = "#{review_count} negative Reviews in #{length(groups)} Apps innerhalb von 7 Tagen."
    at = SQL.now()

    case scalar(Repo.query!("SELECT id FROM cross_app_signals WHERE signal_key=$1", [key])) do
      nil ->
        Repo.query!(
          "INSERT INTO cross_app_signals (id,signal_key,title,summary,confidence_score,app_ids_json,review_count,status,created_at,updated_at) VALUES ($1,$2,$3,$4,$5,$6,$7,'open',$8,$8)",
          [Ash.UUID.generate(), key, title, summary, confidence, Jason.encode!(app_ids), review_count, at]
        )

      id ->
        Repo.query!(
          "UPDATE cross_app_signals SET title=$1,summary=$2,confidence_score=$3,app_ids_json=$4,review_count=$5,updated_at=$6 WHERE id=$7",
          [title, summary, confidence, Jason.encode!(app_ids), review_count, at, id]
        )
    end
  end

  # ------------------------------------------------------------------ release evidence

  @doc "Internal evidence per app version and platform (incidents, feature requests, known issues)."
  def build_release_evidence(tenant_id) do
    SQL.run(tenant_id, fn ->
      versions =
        rows(
          Repo.query!(
            "SELECT DISTINCT app_id,app_version,COALESCE(platform,'') platform FROM reviews WHERE app_version IS NOT NULL",
            []
          )
        )

      key = fn row -> {row["app_id"], row["app_version"]} end

      counts =
        Repo.query!(
          "SELECT app_id,app_version,COUNT(*) count FROM reviews WHERE app_version IS NOT NULL GROUP BY app_id,app_version",
          []
        )
        |> rows()
        |> Map.new(&{key.(&1), num(&1["count"])})

      group = fn result ->
        result
        |> rows()
        |> Enum.group_by(key, &Map.drop(&1, ["app_id", "app_version"]))
      end

      incidents =
        group.(
          Repo.query!(
            "SELECT app_id,app_version,id,title,severity,review_count,status FROM incidents WHERE app_version IS NOT NULL",
            []
          )
        )

      features =
        group.(
          Repo.query!(
            "SELECT r.app_id,r.app_version,f.id,f.title,f.review_count,f.demand_score FROM feature_request_reviews x JOIN reviews r ON r.id=x.review_id JOIN feature_requests f ON f.id=x.feature_request_id WHERE r.app_version IS NOT NULL GROUP BY r.app_id,r.app_version,f.id ORDER BY f.demand_score DESC",
            []
          )
        )

      known =
        group.(
          Repo.query!(
            "SELECT DISTINCT r.app_id,r.app_version,k.id,k.title,k.status,k.fixed_version FROM known_issue_reviews x JOIN reviews r ON r.id=x.review_id JOIN known_issues k ON k.id=x.known_issue_id WHERE r.app_version IS NOT NULL",
            []
          )
        )

      apps = Repo.query!("SELECT id,name FROM apps", []) |> rows() |> Map.new(&{&1["id"], &1["name"]})

      updated =
        Enum.count(versions, fn row ->
          case Map.fetch(apps, row["app_id"]) do
            :error ->
              false

            {:ok, app_name} ->
              platform = row["platform"] || ""
              k = key.(row)

              evidence = %{
                app: app_name,
                version: row["app_version"],
                platform: if(platform == "", do: nil, else: platform),
                reviewCount: Map.get(counts, k, 0),
                incidents: Map.get(incidents, k, []),
                featureRequests: features |> Map.get(k, []) |> Enum.take(10),
                knownIssues: Map.get(known, k, []),
                note: "Internal evidence only; correlation does not prove causality."
              }

              Repo.query!(
                """
                INSERT INTO release_evidence (id,app_id,version,platform,evidence_json,updated_at) VALUES ($1,$2,$3,$4,$5,$6)
                ON CONFLICT (app_id,version,platform) DO UPDATE SET evidence_json=excluded.evidence_json,updated_at=excluded.updated_at
                """,
                [
                  Text.hash("#{row["app_id"]}:#{row["app_version"]}:#{platform}"),
                  row["app_id"],
                  row["app_version"],
                  platform,
                  SQL.encode(evidence),
                  SQL.now()
                ]
              )

              true
          end
        end)

      %{updated: updated}
    end)
  end

  # ------------------------------------------------------------------ draft quality

  @doc """
  Brand-voice and diversity score of a draft against the app's tone and the last 30 published replies. Persists the
  score (`draft_quality_scores`) and returns `%{draft_id, brand_voice_score, diversity_score, warnings}` or nil.
  """
  def score_draft(tenant_id, draft_id) do
    SQL.run(tenant_id, fn -> do_score_draft(draft_id) end)
  end

  defp do_score_draft(draft_id) do
    with %{} = draft <- one(Repo.query!("SELECT id,review_id,body FROM review_drafts WHERE id=$1", [draft_id])),
         %{} = review <- one(Repo.query!("SELECT id,app_id,rating FROM reviews WHERE id=$1", [draft["review_id"]])),
         %{} = app <- one(Repo.query!("SELECT id,tone FROM apps WHERE id=$1", [review["app_id"]])) do
      quality = quality_for(app, review, draft["body"] || "")

      Repo.query!(
        """
        INSERT INTO draft_quality_scores (draft_id,brand_voice_score,diversity_score,warnings_json,updated_at) VALUES ($1,$2,$3,$4,$5)
        ON CONFLICT (draft_id) DO UPDATE SET brand_voice_score=excluded.brand_voice_score,diversity_score=excluded.diversity_score,warnings_json=excluded.warnings_json,updated_at=excluded.updated_at
        """,
        [draft_id, quality.brand_voice_score, quality.diversity_score, Jason.encode!(quality.warnings), SQL.now()]
      )

      Map.put(quality, :draft_id, draft_id)
    else
      _ -> nil
    end
  end

  @doc "Quality of an arbitrary reply body for a review (not persisted). `review` needs `id`, `app_id`, `rating`."
  def draft_quality(tenant_id, review, body) do
    SQL.run(tenant_id, fn ->
      app_id = review_value(review, :app_id)

      case one(Repo.query!("SELECT id,tone FROM apps WHERE id=$1", [app_id])) do
        nil ->
          nil

        app ->
          quality_for(
            app,
            %{"id" => review_value(review, :id), "app_id" => app_id, "rating" => review_value(review, :rating)},
            body || ""
          )
      end
    end)
  end

  defp review_value(review, key) when is_map(review), do: Map.get(review, key) || Map.get(review, to_string(key))

  defp quality_for(app, review, body) do
    body = String.trim(body)
    rating = num(review["rating"])
    tone = app["tone"] || ""

    checks = [
      {String.length(body) > 700, 15, "Antwort ist relativ lang."},
      {Regex.match?(~r/\b(?:leider|sorry|entschuldig)/iu, body) and rating >= 4, 8,
       "Entschuldigung wirkt bei positiver Bewertung möglicherweise unnötig."},
      {tone != "" and Regex.match?(~r/freund|casual|locker/iu, tone) and
         not Regex.match?(~r/danke|vielen dank|freut|thanks|glad/iu, body), 12,
       "Antwort spiegelt die konfigurierte freundliche Tonalität nur schwach wider."},
      {tone != "" and Regex.match?(~r/formal|profession|sachlich/iu, tone) and
         Regex.match?(~r/[!]{2,}|😀|😊|❤️/u, body), 15, "Antwort wirkt lockerer als die konfigurierte Tonalität."}
    ]

    {voice, warnings} =
      Enum.reduce(checks, {100, []}, fn
        {true, penalty, warning}, {voice, warnings} -> {voice - penalty, [warning | warnings]}
        _, acc -> acc
      end)

    past =
      column(
        Repo.query!(
          "SELECT published_response_body FROM reviews WHERE app_id=$1 AND published_response_body IS NOT NULL AND id IS DISTINCT FROM $2 ORDER BY updated_at DESC LIMIT 30",
          [review["app_id"], review["id"]]
        )
      )

    a = MapSet.new(Text.tokens(body))

    max_similarity =
      Enum.reduce(past, 0, fn p, acc ->
        b = MapSet.new(Text.tokens(p))
        union = MapSet.size(MapSet.union(a, b))
        sim = if union > 0, do: MapSet.size(MapSet.intersection(a, b)) / union, else: 0
        max(acc, sim)
      end)

    diversity = clamp(js_round((1 - max_similarity) * 100))
    warnings = Enum.reverse(warnings)

    warnings =
      if diversity < 35, do: warnings ++ ["Antwort ähnelt stark bereits veröffentlichten Antworten."], else: warnings

    %{brand_voice_score: clamp(voice), diversity_score: diversity, warnings: warnings}
  end

  # ------------------------------------------------------------------ prompt contexts

  @doc "Authoritative guardrail rules for AI prompts (empty string without guardrails)."
  def policy_guardrail_context(tenant_id, app_id) do
    SQL.run(tenant_id, fn ->
      case one(Repo.query!("SELECT * FROM policy_guardrails WHERE app_id=$1", [app_id])) do
        nil ->
          ""

        row ->
          custom =
            (row["custom_rules"] || "") |> String.split("\n") |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == ""))

          rules =
            [
              {row["medical_claims"],
               "Do not make medical or clinical efficacy claims unless explicitly provided as authoritative facts."},
              {row["refund_promises"], "Do not promise refunds or reimbursement."},
              {row["guarantee_promises"], "Do not make guarantee or warranty promises."},
              {row["liability_admissions"], "Do not admit legal liability or fault."},
              {row["pii_publication"], "Never publish personal identifiers."}
            ]
            |> Enum.filter(&elem(&1, 0))
            |> Enum.map(&elem(&1, 1))
            |> Kernel.++(custom)

          if rules == [],
            do: "",
            else: "ReviewRelay policy guardrails (authoritative):\n- " <> Enum.join(rules, "\n- ")
      end
    end)
  end

  @doc "Prompt context of an active outage mode (empty string without one)."
  def active_outage_context(tenant_id, app_id) do
    SQL.run(tenant_id, fn ->
      case one(
             Repo.query!(
               "SELECT title,guidance,sla_hours,started_at FROM outage_modes WHERE app_id=$1 AND status='active' LIMIT 1",
               [app_id]
             )
           ) do
        nil ->
          ""

        row ->
          guidance =
            if row["guidance"] in [nil, ""],
              do: "Acknowledge the incident without inventing ETAs.",
              else: row["guidance"]

          "Active outage mode: #{row["title"]}. #{guidance} SLA #{row["sla_hours"]}h."
      end
    end)
  end

  # ------------------------------------------------------------------ dashboard + run

  @doc "Data of the advanced intelligence dashboard."
  def dashboard(tenant_id) do
    SQL.run(tenant_id, fn ->
      %{
        coverage: review_coverage_by_app(tenant_id),
        canaries: release_canary_scores(tenant_id),
        hot_phrases:
          rows(
            Repo.query!(
              "SELECT p.*,a.name app_name FROM phrase_trends p JOIN apps a ON a.id=p.app_id WHERE p.period_end=(SELECT MAX(x.period_end) FROM phrase_trends x WHERE x.app_id=p.app_id) ORDER BY p.delta DESC,p.count DESC LIMIT 40",
              []
            )
          ),
        cross_app:
          rows(
            Repo.query!(
              "SELECT * FROM cross_app_signals WHERE status!='resolved' ORDER BY confidence_score DESC,updated_at DESC LIMIT 30",
              []
            )
          ),
        incidents:
          rows(
            Repo.query!(
              "SELECT i.id,i.title,i.severity,i.review_count,i.app_version,x.root_cause_hypothesis,x.confidence_score,x.time_to_signal_minutes,x.regression_of_known_issue_id,x.canary_score,x.suggested_actions_json,a.name app_name FROM incidents i JOIN apps a ON a.id=i.app_id LEFT JOIN incident_intelligence x ON x.incident_id=i.id WHERE i.status!='resolved' ORDER BY COALESCE(x.confidence_score,0) DESC,i.review_count DESC LIMIT 50",
              []
            )
          ),
        expectation_gaps:
          rows(
            Repo.query!(
              "SELECT r.id,r.title,r.rating,r.app_id,a.name app_name,i.expectation_gap_json,i.metadata_feedback_json,i.churn_risk,i.billing_sensitive,i.severity_score FROM review_insights i JOIN reviews r ON r.id=i.review_id JOIN apps a ON a.id=r.app_id WHERE i.churn_risk>=50 OR i.billing_sensitive OR i.expectation_gap_json!='[]' OR i.metadata_feedback_json!='[]' ORDER BY i.severity_score DESC,r.updated_at DESC LIMIT 50",
              []
            )
          ),
        duplicate_groups:
          rows(
            Repo.query!(
              "SELECT i.duplicate_group_key,COUNT(*) count,MIN(r.body) sample FROM review_insights i JOIN reviews r ON r.id=i.review_id WHERE i.duplicate_group_key IS NOT NULL GROUP BY i.duplicate_group_key HAVING COUNT(*)>=2 ORDER BY count DESC LIMIT 30",
              []
            )
          )
      }
    end)
  end

  @doc "The 10-minute advanced intelligence pass (`runAdvancedIntelligence`)."
  def run(tenant_id) do
    reviews = enrich_review_insights(tenant_id, 250)
    incidents = analyze_incidents(tenant_id)
    watchlists = evaluate_watchlists(tenant_id)
    phrases = recalculate_phrase_trends(tenant_id)
    cross_app = detect_cross_app_patterns(tenant_id)
    release_evidence = build_release_evidence(tenant_id)

    draft_scores =
      SQL.run(tenant_id, fn ->
        Repo.query!(
          "SELECT id FROM review_drafts WHERE status IN ('draft','awaiting_approval') ORDER BY created_at DESC LIMIT 100",
          []
        )
        |> column()
        |> Enum.reverse()
        |> Enum.count(&do_score_draft/1)
      end)

    %{
      reviews: reviews,
      incidents: incidents,
      watchlists: watchlists,
      phrases: phrases,
      cross_app: cross_app,
      release_evidence: release_evidence,
      draft_scores: draft_scores
    }
  end
end
