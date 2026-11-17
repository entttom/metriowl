defmodule ReviewRelay.Insights.KnowledgeGraph do
  @moduledoc """
  Knowledge graph and fact provenance register (port of `src/lib/knowledge-graph.ts`): nodes/edges for apps, reviews,
  incidents, known issues, feature requests, releases, feedback, decisions, cross-app signals, evidence packs and
  support tickets; facts with source, confidence and expiry. A rejected fact is never revived by a sync with the same
  value. The sync is incremental for reviews (watermark = previous sync start) and back-fills missing review nodes.
  """

  import ReviewRelay.Insights.SQL, only: [rows: 1, one: 1, scalar: 1, num: 1]

  alias ReviewRelay.Insights.SQL
  alias ReviewRelay.Repo

  @review_nodes_per_sync 8000
  @feedback_nodes_per_sync 8000
  @source_types ~w(manual release_note known_issue github support review derived system)

  @node_keys [:id, :node_type, :entity_id, :app_id, :label, :summary, :metadata_json, :updated_at]
  @edge_keys [
    :id,
    :from_node_id,
    :to_node_id,
    :relation,
    :weight,
    :evidence_json,
    :created_at,
    :updated_at,
    :from_type,
    :from_entity,
    :from_label,
    :to_type,
    :to_entity,
    :to_label
  ]

  def review_nodes_per_sync, do: @review_nodes_per_sync

  @doc "Deterministic node id of an entity."
  def node_id(type, entity_id), do: "#{type}:#{entity_id}" |> ReviewRelay.Insights.Text.hash() |> binary_part(0, 32)

  defp upsert_node(type, entity_id, app_id, label, summary, metadata) do
    id = node_id(type, entity_id)

    Repo.query!(
      "INSERT INTO knowledge_nodes (id,node_type,entity_id,app_id,label,summary,metadata_json,updated_at) VALUES ($1,$2,$3,$4,$5,$6,$7,$8) ON CONFLICT (node_type,entity_id) DO UPDATE SET app_id=excluded.app_id,label=excluded.label,summary=excluded.summary,metadata_json=excluded.metadata_json,updated_at=excluded.updated_at",
      [id, type, to_string(entity_id), app_id, to_string(label || ""), blank_nil(summary), json(metadata), SQL.now()]
    )

    id
  end

  defp edge(from, to, relation, weight \\ 1, evidence \\ %{}) do
    if from && to && from != to do
      at = SQL.now()

      Repo.query!(
        "INSERT INTO knowledge_edges (id,from_node_id,to_node_id,relation,weight,evidence_json,created_at,updated_at) SELECT $1::text,$2::text,$3::text,$4::text,$5::float8,$6::text,$7::timestamp,$7::timestamp WHERE EXISTS(SELECT 1 FROM knowledge_nodes WHERE id=$2::text) AND EXISTS(SELECT 1 FROM knowledge_nodes WHERE id=$3::text) ON CONFLICT (from_node_id,to_node_id,relation) DO UPDATE SET weight=excluded.weight,evidence_json=excluded.evidence_json,updated_at=excluded.updated_at WHERE knowledge_edges.weight<>excluded.weight OR knowledge_edges.evidence_json<>excluded.evidence_json",
        [Ash.UUID.generate(), from, to, relation, (weight |> max(0) |> min(1)) / 1, json(evidence), at]
      )
    end

    :ok
  end

  defp json(nil), do: "{}"
  defp json(value), do: SQL.encode(value)

  defp blank_nil(""), do: nil
  defp blank_nil(value), do: value

  # ------------------------------------------------------------------ facts

  @doc """
  Inserts or updates a fact by `(app_id, fact_key, source_type, source_id)`. A fact a human rejected stays rejected as
  long as the synced value is unchanged. Returns the id of the stored fact (the existing one on an update).

  Workspace-wide facts (`app_id` nil) and facts without `source_id` are matched with `IS NOT DISTINCT FROM`: the unique
  index treats NULLs as distinct, so `ON CONFLICT` alone would add a duplicate on every save.
  """
  def upsert_fact(tenant_id, input), do: SQL.run(tenant_id, fn -> do_upsert_fact(input) end)

  defp do_upsert_fact(input) do
    at = SQL.now()
    app_id = blank_nil(input[:app_id])
    fact_key = String.trim(input[:fact_key] || "")
    source_type = if input[:source_type] in @source_types, do: input[:source_type], else: "manual"
    source_id = blank_nil(input[:source_id])
    confidence = (input[:confidence] || 50) |> SQL.js_round() |> max(0) |> min(100)

    value = String.trim(input[:value] || "")
    times = [SQL.parse_time(input[:verified_at]) || at, SQL.parse_time(input[:expires_at]), at]

    case existing_fact_id(app_id, fact_key, source_type, source_id) do
      nil ->
        Repo.query!(
          """
          INSERT INTO knowledge_facts (id,app_id,fact_key,value,source_type,source_id,confidence,status,verified_at,expires_at,created_at,updated_at)
          VALUES ($1,$2,$3,$4,$5,$6,$7,'current',$8,$9,$10,$10)
          ON CONFLICT (app_id,fact_key,source_type,source_id) DO UPDATE SET value=excluded.value,confidence=excluded.confidence,status=CASE WHEN knowledge_facts.status='rejected' AND knowledge_facts.value=excluded.value THEN 'rejected' ELSE 'current' END,verified_at=excluded.verified_at,expires_at=excluded.expires_at,updated_at=excluded.updated_at
          RETURNING id
          """,
          [Ash.UUID.generate(), app_id, fact_key, value, source_type, source_id, confidence | times]
        )
        |> scalar()

      id ->
        Repo.query!(
          "UPDATE knowledge_facts SET value=$2,confidence=$3,status=CASE WHEN status='rejected' AND value=$2 THEN 'rejected' ELSE 'current' END,verified_at=$4,expires_at=$5,updated_at=$6 WHERE id=$1",
          [id, value, confidence | times]
        )

        id
    end
  end

  # Only needed where a key column is NULL (see `upsert_fact/2`); otherwise `ON CONFLICT` finds the row.
  # The transaction-scoped lock serializes concurrent saves of the same key (e.g. a double click), which the unique
  # index cannot catch with NULLs; it is released with the transaction of `SQL.run/2`.
  defp existing_fact_id(app_id, fact_key, source_type, source_id) when is_nil(app_id) or is_nil(source_id) do
    Repo.query!("SELECT pg_advisory_xact_lock(hashtext('knowledge_fact:' || current_schema() || ':' || $1))", [
      fact_key
    ])

    scalar(
      Repo.query!(
        "SELECT id FROM knowledge_facts WHERE app_id IS NOT DISTINCT FROM $1 AND fact_key=$2 AND source_type=$3 AND source_id IS NOT DISTINCT FROM $4 ORDER BY created_at LIMIT 1",
        [app_id, fact_key, source_type, source_id]
      )
    )
  end

  defp existing_fact_id(_app_id, _fact_key, _source_type, _source_id), do: nil

  @doc "Marks a fact as rejected (system use; the page goes through the `:reject` action with policies)."
  def reject_fact(tenant_id, id) do
    SQL.run(tenant_id, fn ->
      Repo.query!("UPDATE knowledge_facts SET status='rejected',updated_at=$1 WHERE id=$2", [SQL.now(), id])
      :ok
    end)
  end

  @doc "Current facts past their expiry become stale."
  def expire_facts(tenant_id), do: SQL.run(tenant_id, &do_expire/0)

  defp do_expire do
    at = SQL.now()

    result =
      Repo.query!(
        "UPDATE knowledge_facts SET status='stale',updated_at=$1 WHERE status='current' AND expires_at IS NOT NULL AND expires_at<=$1",
        [at]
      )

    %{expired: SQL.affected(result)}
  end

  @doc "Human-readable German canonical sentence of a known issue (localised via `ReviewRelayWeb.IntelI18n`)."
  def known_issue_fact_text(k) do
    fixed_version = blank_nil(k["fixed_version"])

    state =
      if k["status"] == "fixed" do
        if fixed_version, do: "behoben in Version #{fixed_version}", else: "behoben"
      else
        base = if k["status"] == "in_progress", do: "in Bearbeitung", else: "wird untersucht"
        base <> if(fixed_version, do: ", Fix für Version #{fixed_version} vorgesehen", else: "")
      end

    description = if k["description"] in [nil, ""], do: "", else: " #{k["description"]}"
    "Known Issue „#{k["title"]}“: #{state}.#{description}"
  end

  # ------------------------------------------------------------------ sync

  @doc "Hourly sync of the whole graph; returns `%{nodes, edges, expired}`."
  def sync(tenant_id) do
    SQL.run(tenant_id, fn ->
      watermark = scalar(Repo.query!("SELECT MIN(updated_at) FROM knowledge_nodes WHERE node_type='app'", []))
      apps = rows(Repo.query!("SELECT id,name,bundle_id,primary_locale FROM apps", []))

      Enum.each(apps, fn app ->
        upsert_node("app", app["id"], app["id"], app["name"], app["bundle_id"], %{locale: app["primary_locale"]})
      end)

      counts = %{nodes: length(apps), edges: 0}
      counts = sync_reviews(watermark, counts)
      counts = sync_incidents(counts)
      counts = sync_known_issues(counts)
      counts = sync_features(counts)
      counts = sync_releases(counts)
      counts = sync_feedback(counts)
      counts = sync_decisions_and_signals(counts)
      counts = sync_packs_and_tickets(counts)
      sync_metadata_facts()
      %{expired: expired} = do_expire()
      Map.put(counts, :expired, expired)
    end)
  end

  defp bump(counts, nodes, edges), do: %{counts | nodes: counts.nodes + nodes, edges: counts.edges + edges}

  defp sync_reviews(watermark, counts) do
    changed =
      if watermark do
        rows(
          Repo.query!(
            "SELECT r.id,r.app_id,r.rating,r.title,r.body,r.app_version,r.source,r.status,r.updated_at FROM reviews r WHERE r.updated_at>=$1 ORDER BY r.updated_at LIMIT $2",
            [watermark, @review_nodes_per_sync]
          )
        )
      else
        []
      end

    capped = if length(changed) >= @review_nodes_per_sync, do: List.last(changed)["updated_at"], else: nil
    node_count = num(scalar(Repo.query!("SELECT COUNT(*) FROM knowledge_nodes WHERE node_type='review'", [])))
    review_count = num(scalar(Repo.query!("SELECT COUNT(*) FROM reviews", [])))
    seen = MapSet.new(changed, & &1["id"])

    missing =
      if node_count < review_count and length(changed) < @review_nodes_per_sync do
        Repo.query!(
          "SELECT r.id,r.app_id,r.rating,r.title,r.body,r.app_version,r.source,r.status,r.updated_at FROM reviews r WHERE NOT EXISTS(SELECT 1 FROM knowledge_nodes n WHERE n.node_type='review' AND n.entity_id=r.id) LIMIT $1",
          [@review_nodes_per_sync - length(changed)]
        )
        |> rows()
        |> Enum.reject(&MapSet.member?(seen, &1["id"]))
      else
        []
      end

    reviews = changed ++ missing

    Enum.each(reviews, fn r ->
      rn =
        upsert_node(
          "review",
          r["id"],
          r["app_id"],
          "#{r["rating"]}★ #{blank_nil(r["title"]) || "Review"}",
          String.slice(r["body"] || "", 0, 600),
          %{version: r["app_version"], source: r["source"], status: r["status"]}
        )

      edge(rn, node_id("app", r["app_id"]), "belongs_to_app")
    end)

    if capped, do: Repo.query!("UPDATE knowledge_nodes SET updated_at=$1 WHERE node_type='app'", [capped])
    bump(counts, length(reviews), length(reviews))
  end

  defp sync_incidents(counts) do
    incidents =
      rows(Repo.query!("SELECT id,app_id,title,summary,status,severity,known_issue_id,app_version FROM incidents", []))

    promoted =
      Enum.count(incidents, fn i ->
        n =
          upsert_node("incident", i["id"], i["app_id"], i["title"], i["summary"], %{
            status: i["status"],
            severity: i["severity"],
            version: i["app_version"]
          })

        edge(n, node_id("app", i["app_id"]), "affects_app")
        if i["known_issue_id"], do: edge(n, node_id("known_issue", i["known_issue_id"]), "promoted_to")
        i["known_issue_id"] != nil
      end)

    links =
      rows(
        Repo.query!(
          "SELECT f.id from_id,t.id to_id FROM incident_reviews x JOIN knowledge_nodes f ON f.node_type='review' AND f.entity_id=x.review_id JOIN knowledge_nodes t ON t.node_type='incident' AND t.entity_id=x.incident_id WHERE NOT EXISTS(SELECT 1 FROM knowledge_edges e WHERE e.from_node_id=f.id AND e.to_node_id=t.id AND e.relation='evidence_for')",
          []
        )
      )

    Enum.each(links, &edge(&1["from_id"], &1["to_id"], "evidence_for"))
    bump(counts, length(incidents), length(incidents) + promoted + length(links))
  end

  defp sync_known_issues(counts) do
    known =
      rows(
        Repo.query!(
          "SELECT id,app_id,title,description,status,severity,fixed_version,github_issue_url FROM known_issues",
          []
        )
      )

    Enum.each(known, fn k ->
      n =
        upsert_node("known_issue", k["id"], k["app_id"], k["title"], k["description"], %{
          status: k["status"],
          severity: k["severity"],
          fixedVersion: k["fixed_version"],
          github: k["github_issue_url"]
        })

      edge(n, node_id("app", k["app_id"]), "affects_app")

      do_upsert_fact(%{
        app_id: k["app_id"],
        fact_key: "known_issue:#{k["id"]}",
        value: known_issue_fact_text(k),
        source_type: "known_issue",
        source_id: k["id"],
        confidence: 100
      })
    end)

    shared = rows(Repo.query!("SELECT known_issue_id,app_id FROM known_issue_app_links", []))

    Enum.each(
      shared,
      &edge(node_id("known_issue", &1["known_issue_id"]), node_id("app", &1["app_id"]), "shared_with_app")
    )

    bump(counts, length(known), length(known) + length(shared))
  end

  defp sync_features(counts) do
    features = rows(Repo.query!("SELECT id,app_id,title,summary,status,demand_score FROM feature_requests", []))

    Enum.each(features, fn f ->
      n =
        upsert_node("feature_request", f["id"], f["app_id"], f["title"], f["summary"], %{
          status: f["status"],
          demandScore: f["demand_score"]
        })

      edge(n, node_id("app", f["app_id"]), "requested_for")
    end)

    links =
      rows(
        Repo.query!(
          "SELECT f.id from_id,t.id to_id FROM feature_request_reviews x JOIN knowledge_nodes f ON f.node_type='review' AND f.entity_id=x.review_id JOIN knowledge_nodes t ON t.node_type='feature_request' AND t.entity_id=x.feature_request_id WHERE NOT EXISTS(SELECT 1 FROM knowledge_edges e WHERE e.from_node_id=f.id AND e.to_node_id=t.id AND e.relation='requests_feature')",
          []
        )
      )

    Enum.each(links, &edge(&1["from_id"], &1["to_id"], "requests_feature"))
    bump(counts, length(features), length(features) + length(links))
  end

  defp sync_releases(counts) do
    releases =
      rows(
        Repo.query!(
          "SELECT app_id,version,platform,MAX(released_at) released_at,string_agg(notes,' | ') notes FROM release_notes GROUP BY app_id,version,platform",
          []
        )
      )

    Enum.each(releases, fn r ->
      eid = "#{r["app_id"]}|#{r["version"]}|#{r["platform"] || ""}"

      n =
        upsert_node("release", eid, r["app_id"], "Release #{r["version"]}", String.slice(r["notes"] || "", 0, 900), %{
          platform: r["platform"],
          releasedAt: r["released_at"]
        })

      edge(n, node_id("app", r["app_id"]), "release_of")

      do_upsert_fact(%{
        app_id: r["app_id"],
        fact_key: "release:#{r["version"]}:notes",
        value: r["notes"] || "",
        source_type: "release_note",
        source_id: eid,
        confidence: 100,
        verified_at: r["released_at"]
      })
    end)

    bump(counts, length(releases), length(releases))
  end

  defp sync_feedback(counts) do
    items =
      rows(
        Repo.query!(
          "SELECT f.id,f.app_id,f.title,f.body,f.status,f.source_id FROM feedback_items f LEFT JOIN knowledge_nodes n ON n.node_type='feedback_item' AND n.entity_id=f.id WHERE n.id IS NULL OR n.updated_at<f.updated_at LIMIT $1",
          [@feedback_nodes_per_sync]
        )
      )

    Enum.each(items, fn f ->
      n =
        upsert_node(
          "feedback_item",
          f["id"],
          f["app_id"],
          blank_nil(f["title"]) || "Feedback",
          String.slice(f["body"] || "", 0, 600),
          %{
            status: f["status"],
            sourceId: f["source_id"]
          }
        )

      if f["app_id"], do: edge(n, node_id("app", f["app_id"]), "feedback_for")
    end)

    links = rows(Repo.query!("SELECT feedback_item_id,entity_type,entity_id FROM feedback_links", []))

    Enum.each(links, fn l ->
      edge(node_id("feedback_item", l["feedback_item_id"]), node_id(l["entity_type"], l["entity_id"]), "linked_to")
    end)

    bump(counts, length(items), length(links))
  end

  defp sync_decisions_and_signals(counts) do
    decisions =
      rows(Repo.query!("SELECT id,entity_type,entity_id,decision,rationale,user_id FROM product_decisions", []))

    Enum.each(decisions, fn d ->
      n = upsert_node("decision", d["id"], nil, d["decision"], d["rationale"], %{userId: d["user_id"]})
      edge(n, node_id(d["entity_type"], d["entity_id"]), "decision_for")
    end)

    signals =
      rows(Repo.query!("SELECT id,title,summary,confidence_score,app_ids_json,status FROM cross_app_signals", []))

    Enum.each(signals, fn s ->
      upsert_node("fact", "cross_app_signal:#{s["id"]}", nil, s["title"], s["summary"], %{
        kind: "cross_app_signal",
        confidence: s["confidence_score"],
        apps: json(s["app_ids_json"]),
        status: s["status"]
      })
    end)

    bump(counts, length(decisions) + length(signals), length(decisions))
  end

  defp sync_packs_and_tickets(counts) do
    packs = rows(Repo.query!("SELECT id,app_id,entity_type,entity_id,title FROM evidence_packs", []))

    Enum.each(packs, fn p ->
      n = upsert_node("evidence_pack", p["id"], p["app_id"], p["title"], nil, %{})

      target =
        if p["entity_type"] == "cross_app_signal",
          do: node_id("fact", "cross_app_signal:#{p["entity_id"]}"),
          else: node_id(p["entity_type"], p["entity_id"])

      edge(n, target, "evidence_pack_for")
    end)

    tickets =
      rows(
        Repo.query!(
          "SELECT t.id,t.review_id,t.external_id,t.external_url,t.state,r.app_id FROM review_external_tickets t JOIN reviews r ON r.id=t.review_id",
          []
        )
      )

    Enum.each(tickets, fn t ->
      n =
        upsert_node("support_ticket", t["id"], t["app_id"], "Support #{t["external_id"]}", t["state"], %{
          url: t["external_url"]
        })

      edge(node_id("review", t["review_id"]), n, "escalated_to")
    end)

    bump(counts, length(packs) + length(tickets), length(packs) + length(tickets))
  end

  defp sync_metadata_facts do
    Repo.query!("SELECT * FROM app_metadata_expectations", [])
    |> rows()
    |> Enum.each(fn m ->
      for key <- ["store_claims", "expected_capabilities", "unsupported_capabilities"], m[key] not in [nil, ""] do
        do_upsert_fact(%{
          app_id: m["app_id"],
          fact_key: key,
          value: m[key],
          source_type: "manual",
          source_id: "metadata",
          confidence: 95
        })
      end
    end)
  end

  # ------------------------------------------------------------------ provenance + traversal

  @doc "Fact provenance register for AI prompts (current and stale facts of the app and workspace-wide facts)."
  def provenance_context(tenant_id, app_id) do
    SQL.run(tenant_id, fn ->
      do_expire()

      facts =
        rows(
          Repo.query!(
            "SELECT fact_key,value,source_type,source_id,confidence,status,verified_at,expires_at FROM knowledge_facts WHERE (app_id=$1 OR app_id IS NULL) AND status IN ('current','stale') ORDER BY (status='current') DESC,confidence DESC,updated_at DESC LIMIT 40",
            [app_id]
          )
        )

      if facts == [] do
        ""
      else
        lines =
          Enum.map_join(facts, "\n", fn f ->
            source = if f["source_id"], do: "#{f["source_type"]}:#{f["source_id"]}", else: f["source_type"]
            expires = if f["expires_at"], do: "; expires=#{SQL.js_iso(f["expires_at"])}", else: ""

            "- [#{f["status"]}; confidence #{f["confidence"]}/100; source=#{source}] #{f["fact_key"]}: #{f["value"]}#{expires}"
          end)

        "Fact provenance register. Facts marked stale must not be stated as current without qualification:\n" <> lines
      end
    end)
  end

  @doc """
  Graph around an entity (`depth` 1–4). With `allowed_app_ids` (a list; nil = all apps) the traversal never returns or
  walks through nodes of apps outside the list, and an edge touching a hidden node is dropped. Returns
  `%{root, nodes, edges}` with atom keys, or nil when the root is missing or not visible.
  """
  def graph_for_entity(tenant_id, type, entity_id, depth \\ 2, allowed_app_ids \\ nil) do
    SQL.run(tenant_id, fn ->
      {lookup_type, lookup_id} =
        if type == "cross_app_signal", do: {"fact", "cross_app_signal:#{entity_id}"}, else: {type, entity_id}

      root =
        one(
          Repo.query!("SELECT * FROM knowledge_nodes WHERE node_type=$1 AND entity_id=$2", [
            lookup_type,
            to_string(lookup_id)
          ])
        )

      if root && visible?(root, allowed_app_ids) do
        traverse(atomize(root, @node_keys), depth |> max(1) |> min(4), allowed_app_ids)
      end
    end)
  end

  defp visible?(node, nil), do: node != nil
  defp visible?(%{"app_id" => nil}, _allowed), do: true
  defp visible?(%{"app_id" => app_id}, allowed), do: app_id in allowed
  defp visible?(_, _), do: false

  defp traverse(root, depth, allowed) do
    state = %{visited: MapSet.new([root.id]), hidden: MapSet.new(), nodes: [root], edges: []}

    {state, _frontier} =
      Enum.reduce_while(1..depth, {state, [root.id]}, fn _level, {state, frontier} ->
        if frontier == [] do
          {:halt, {state, frontier}}
        else
          {state, next} = Enum.reduce(frontier, {state, []}, &expand(&1, &2, allowed))
          {:cont, {state, Enum.reverse(next)}}
        end
      end)

    %{root: root, nodes: Enum.reverse(state.nodes), edges: Enum.reverse(state.edges)}
  end

  defp expand(id, {state, next}, allowed) do
    Repo.query!(
      "SELECT e.*,f.node_type from_type,f.entity_id from_entity,f.label from_label,t.node_type to_type,t.entity_id to_entity,t.label to_label FROM knowledge_edges e JOIN knowledge_nodes f ON f.id=e.from_node_id JOIN knowledge_nodes t ON t.id=e.to_node_id WHERE e.from_node_id=$1 OR e.to_node_id=$1 LIMIT 100",
      [id]
    )
    |> rows()
    |> Enum.reduce({state, next}, fn e, {state, next} ->
      {state, next} = Enum.reduce([e["from_node_id"], e["to_node_id"]], {state, next}, &visit(&1, &2, allowed))

      edge_visible =
        not MapSet.member?(state.hidden, e["from_node_id"]) and not MapSet.member?(state.hidden, e["to_node_id"])

      state = if edge_visible, do: %{state | edges: [atomize(e, @edge_keys) | state.edges]}, else: state
      {state, next}
    end)
  end

  defp visit(nid, {state, next}, allowed) do
    if MapSet.member?(state.visited, nid) do
      {state, next}
    else
      state = %{state | visited: MapSet.put(state.visited, nid)}
      node = one(Repo.query!("SELECT * FROM knowledge_nodes WHERE id=$1", [nid]))

      if node && visible?(node, allowed) do
        state = %{state | nodes: [atomize(node, @node_keys) | state.nodes]}
        next = if node["node_type"] != "app", do: [nid | next], else: next
        {state, next}
      else
        {%{state | hidden: MapSet.put(state.hidden, nid)}, next}
      end
    end
  end

  defp atomize(row, keys), do: Map.new(keys, &{&1, row[Atom.to_string(&1)]})
end
