defmodule Revadra.Intelligence.VocManagement do
  @moduledoc """
  Voice-of-customer configuration (port of `src/lib/voc-management.ts`): release watchlists, outage mode, roadmap
  links, product decisions, known issues shared across apps, policy guardrails, store metadata expectations and
  evidence packs.
  """

  import Ecto.Query
  require Ash.Query
  require Revadra.Intelligence.Util

  alias Revadra.Intelligence.{
    Apps,
    AppMetadataExpectation,
    EvidencePack,
    FeatureRoadmapLink,
    KnownIssueAppLink,
    OutageMode,
    PolicyGuardrail,
    ProductDecision,
    ReleaseWatchlist,
    Util
  }

  alias Revadra.UserError

  @roadmap_statuses ~w(unlinked considering planned in_progress shipped wont_fix)
  @decision_types ~w(review feature_request incident known_issue feedback_item)
  @decisions ~w(accepted rejected wont_fix needs_investigation planned)

  defp get(resource, tenant_id, id) when is_binary(id) and id != "" do
    case Ash.get(resource, id, Util.system(tenant_id, not_found_error?: false)) do
      {:ok, row} -> row
      _ -> nil
    end
  end

  defp get(_resource, _tenant_id, _id), do: nil

  # -- Watchlists ----------------------------------------------------------------------------------------------------

  @doc "Creates or updates a release watchlist (`id`, `app_id`, `version`, `topic`, `keywords`, `severity`, `active`)."
  def save_watchlist(tenant_id, input, actor) do
    topic = String.trim(input[:topic] || "")
    keywords = (input[:keywords] || []) |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == "")) |> Enum.uniq()

    with :ok <- watchlist_valid(topic, keywords),
         {:ok, app} <- Apps.fetch(tenant_id, input[:app_id], actor) do
      severity = if input[:severity] in ["critical", "info"], do: input[:severity], else: "warning"

      attrs = %{
        app_id: app.id,
        version: Util.clean(input[:version]),
        topic: topic,
        keywords_json: Jason.encode!(keywords),
        severity: severity,
        active: input[:active] != false
      }

      opts = Util.ash_opts(tenant_id, actor)
      existing = get(ReleaseWatchlist, tenant_id, input[:id])

      result =
        if existing,
          do: existing |> Ash.Changeset.for_update(:update, attrs) |> Ash.update(opts),
          else: ReleaseWatchlist |> Ash.Changeset.for_create(:create, attrs) |> Ash.create(opts)

      with {:ok, row} <- result do
        Util.audit(tenant_id, if(existing, do: "release_watchlist.updated", else: "release_watchlist.created"),
          entity_type: "release_watchlist",
          entity_id: row.id,
          actor: actor
        )

        {:ok, row.id}
      end
    end
  end

  defp watchlist_valid("", _keywords), do: watchlist_error()
  defp watchlist_valid(_topic, []), do: watchlist_error()
  defp watchlist_valid(_topic, _keywords), do: :ok

  defp watchlist_error,
    do:
      {:error,
       UserError.new(
         "Watchlist benötigt Thema und mindestens ein Schlüsselwort.",
         "A watchlist needs a topic and at least one keyword."
       )}

  @doc "Deletes a watchlist."
  def delete_watchlist(tenant_id, id, actor) do
    destroy(ReleaseWatchlist, tenant_id, id, actor)
    Util.audit(tenant_id, "release_watchlist.deleted", entity_type: "release_watchlist", entity_id: id, actor: actor)
    :ok
  end

  defp destroy(resource, tenant_id, id, actor) do
    case get(resource, tenant_id, id) do
      nil -> :ok
      row -> Ash.destroy(row, Util.ash_opts(tenant_id, actor))
    end
  end

  # -- Outage mode ---------------------------------------------------------------------------------------------------

  @doc "Starts outage mode for an app (`app_id`, `incident_id`, `title`, `guidance`, `sla_hours` 1–72). One per app."
  def start_outage(tenant_id, input, actor) do
    title = Util.clean(input[:title])
    incident_id = Util.clean(input[:incident_id])

    with :ok <- if(title, do: :ok, else: {:error, UserError.new("Titel fehlt.", "Title is missing.")}),
         {:ok, app} <- Apps.fetch(tenant_id, input[:app_id], actor),
         :ok <- incident_belongs(tenant_id, incident_id, app.id),
         :ok <- no_active_outage(tenant_id, app.id) do
      sla = input[:sla_hours] |> to_number(1) |> max(1) |> min(72)

      result =
        OutageMode
        |> Ash.Changeset.for_create(:create, %{
          app_id: app.id,
          incident_id: incident_id,
          title: title,
          guidance: Util.clean(input[:guidance]),
          status: "active",
          sla_hours: sla,
          started_at: Util.now(),
          created_by_user_id: user_id(actor)
        })
        |> Ash.create(Util.ash_opts(tenant_id, actor))

      with {:ok, outage} <- result do
        Util.audit(tenant_id, "outage_mode.started",
          entity_type: "outage_mode",
          entity_id: outage.id,
          actor: actor,
          detail: %{appId: app.id, sla: sla}
        )

        {:ok, outage.id}
      end
    end
  end

  defp to_number(value, default) do
    case value do
      n when is_integer(n) ->
        n

      n when is_float(n) ->
        trunc(n)

      s when is_binary(s) ->
        case Integer.parse(String.trim(s)) do
          {n, _} when n != 0 -> n
          _ -> default
        end

      _ ->
        default
    end
  end

  defp incident_belongs(_tenant_id, nil, _app_id), do: :ok

  defp incident_belongs(tenant_id, incident_id, app_id) do
    if Util.one(tenant_id, from(i in "incidents", where: i.id == ^incident_id and i.app_id == ^app_id, select: 1)),
      do: :ok,
      else: {:error, UserError.new("Incident gehört nicht zu dieser App.", "The incident does not belong to this app.")}
  end

  defp no_active_outage(tenant_id, app_id) do
    active =
      OutageMode |> Ash.Query.filter(app_id == ^app_id and status == "active") |> Ash.read_one!(Util.system(tenant_id))

    if active,
      do:
        {:error,
         UserError.new(
           "Für diese App ist bereits ein Outage Mode aktiv.",
           "Outage mode is already active for this app."
         )},
      else: :ok
  end

  defp user_id(%Revadra.Actor{user_id: id}), do: id
  defp user_id(_), do: nil

  @doc "Ends an active outage mode."
  def end_outage(tenant_id, id, actor) do
    case get(OutageMode, tenant_id, id) do
      %OutageMode{status: "active"} = outage ->
        outage
        |> Ash.Changeset.for_update(:update, %{status: "ended", ended_at: Util.now()})
        |> Ash.update!(Util.ash_opts(tenant_id, actor))

      _ ->
        :ok
    end

    Util.audit(tenant_id, "outage_mode.ended", entity_type: "outage_mode", entity_id: id, actor: actor)
    :ok
  end

  # -- Roadmap -------------------------------------------------------------------------------------------------------

  @doc "Upserts the roadmap link of a feature request (`milestone`, `project_url`, `target_version`, `status`)."
  def save_roadmap_link(tenant_id, input, actor) do
    status = if input[:status] in @roadmap_statuses, do: input[:status], else: "unlinked"

    with {:ok, request} <- Revadra.Intelligence.FeatureRequests.get(tenant_id, input[:feature_request_id], actor) do
      attrs = %{
        milestone: Util.clean(input[:milestone]),
        project_url: Util.clean(input[:project_url]),
        target_version: Util.clean(input[:target_version]),
        roadmap_status: status
      }

      opts = Util.ash_opts(tenant_id, actor)

      result =
        case Ash.get(FeatureRoadmapLink, request.id, Util.system(tenant_id, not_found_error?: false)) do
          {:ok, %FeatureRoadmapLink{} = link} ->
            link |> Ash.Changeset.for_update(:update, attrs) |> Ash.update(opts)

          _ ->
            FeatureRoadmapLink
            |> Ash.Changeset.for_create(:create, Map.put(attrs, :feature_request_id, request.id))
            |> Ash.create(opts)
        end

      with {:ok, _} <- result do
        Util.audit(tenant_id, "feature_request.roadmap_updated",
          entity_type: "feature_request",
          entity_id: request.id,
          actor: actor,
          detail: %{status: status, targetVersion: input[:target_version]}
        )

        :ok
      end
    end
  end

  # -- Decisions -----------------------------------------------------------------------------------------------------

  @doc "Records a product decision for a review, feature request, incident, known issue or feedback item."
  def record_decision(tenant_id, input, actor) do
    if input[:entity_type] in @decision_types and input[:decision] in @decisions do
      result =
        ProductDecision
        |> Ash.Changeset.for_create(:create, %{
          entity_type: input[:entity_type],
          entity_id: input[:entity_id],
          decision: input[:decision],
          rationale: Util.clean(input[:rationale]),
          user_id: user_id(actor)
        })
        |> Ash.create(Util.ash_opts(tenant_id, actor))

      with {:ok, decision} <- result do
        Util.audit(tenant_id, "product_decision.recorded",
          entity_type: input[:entity_type],
          entity_id: input[:entity_id],
          actor: actor,
          detail: %{decision: input[:decision], decisionId: decision.id}
        )

        {:ok, decision.id}
      end
    else
      {:error, UserError.new("Ungültige Produktentscheidung.", "Invalid product decision.")}
    end
  end

  @doc "Latest decision per entity id of a type: `%{entity_id => decision}`."
  def latest_decisions(tenant_id, entity_type, ids) do
    if ids == [] do
      %{}
    else
      ProductDecision
      |> Ash.Query.filter(entity_type == ^entity_type and entity_id in ^ids)
      |> Ash.Query.sort(updated_at: :desc)
      |> Ash.read!(Util.system(tenant_id))
      |> Enum.reduce(%{}, fn d, acc -> Map.put_new(acc, d.entity_id, d) end)
    end
  end

  # -- Known issues shared across apps -------------------------------------------------------------------------------

  @doc "Links a known issue to an additional app."
  def link_known_issue(tenant_id, known_issue_id, app_id, actor) do
    with {:ok, issue} <- Revadra.Intelligence.ProductIntelligence.get_known_issue(tenant_id, known_issue_id, actor),
         {:ok, app} <- Apps.fetch(tenant_id, app_id, actor) do
      Util.insert_ignore(tenant_id, "known_issue_app_links", [
        %{id: Util.uuid(), known_issue_id: issue.id, app_id: app.id, created_at: Util.now()}
      ])

      Util.audit(tenant_id, "known_issue.app_linked",
        entity_type: "known_issue",
        entity_id: issue.id,
        actor: actor,
        detail: %{appId: app.id}
      )

      :ok
    end
  end

  @doc "Removes the link of a known issue to an app."
  def unlink_known_issue(tenant_id, known_issue_id, app_id, actor) do
    KnownIssueAppLink
    |> Ash.Query.filter(known_issue_id == ^known_issue_id and app_id == ^app_id)
    |> Ash.read!(Util.ash_opts(tenant_id, actor))
    |> Enum.each(&Ash.destroy!(&1, Util.ash_opts(tenant_id, actor)))

    Util.audit(tenant_id, "known_issue.app_unlinked",
      entity_type: "known_issue",
      entity_id: known_issue_id,
      actor: actor,
      detail: %{appId: app_id}
    )

    :ok
  end

  # -- Guardrails and metadata ---------------------------------------------------------------------------------------

  @doc "Upserts the policy guardrails of an app (medical claims default off, the others default on)."
  def save_guardrails(tenant_id, input, actor) do
    with {:ok, app} <- Apps.fetch(tenant_id, input[:app_id], actor) do
      attrs = %{
        medical_claims: input[:medical_claims] == true,
        refund_promises: input[:refund_promises] != false,
        guarantee_promises: input[:guarantee_promises] != false,
        liability_admissions: input[:liability_admissions] != false,
        pii_publication: input[:pii_publication] != false,
        custom_rules: Util.clean(input[:custom_rules])
      }

      with {:ok, _} <- upsert_by_app(PolicyGuardrail, tenant_id, app.id, attrs, actor) do
        Util.audit(tenant_id, "policy_guardrails.updated", entity_type: "app", entity_id: app.id, actor: actor)
        :ok
      end
    end
  end

  @doc "Upserts the store metadata expectations of an app."
  def save_metadata(tenant_id, input, actor) do
    with {:ok, app} <- Apps.fetch(tenant_id, input[:app_id], actor) do
      attrs = %{
        store_claims: Util.clean(input[:store_claims]),
        expected_capabilities: Util.clean(input[:expected_capabilities]),
        unsupported_capabilities: Util.clean(input[:unsupported_capabilities])
      }

      with {:ok, _} <- upsert_by_app(AppMetadataExpectation, tenant_id, app.id, attrs, actor) do
        Util.audit(tenant_id, "app.metadata_expectations_updated", entity_type: "app", entity_id: app.id, actor: actor)
        :ok
      end
    end
  end

  defp upsert_by_app(resource, tenant_id, app_id, attrs, actor) do
    opts = Util.ash_opts(tenant_id, actor)

    case Ash.get(resource, app_id, Util.system(tenant_id, not_found_error?: false)) do
      {:ok, %{} = row} -> row |> Ash.Changeset.for_update(:update, attrs) |> Ash.update(opts)
      _ -> resource |> Ash.Changeset.for_create(:create, Map.put(attrs, :app_id, app_id)) |> Ash.create(opts)
    end
  end

  # -- Evidence packs ------------------------------------------------------------------------------------------------

  @doc """
  Generates an internal evidence snapshot for a feature request, incident, known issue, release (`app|version|platform`)
  or cross-app signal. Returns `{:ok, id}`.
  """
  def generate_evidence_pack(tenant_id, entity_type, entity_id, actor) do
    with {:ok, {app_id, title, details}} <- evidence_source(tenant_id, entity_type, to_string(entity_id || ""), actor) do
      reps = representative_reviews(tenant_id, entity_type, entity_id)

      feedback =
        if entity_type in ["release", "cross_app_signal"],
          do: [],
          else: linked_feedback(tenant_id, entity_type, entity_id)

      body = %{
        generatedAt: DateTime.to_iso8601(Util.now()),
        entityType: entity_type,
        entityId: entity_id,
        details: details,
        representativeReviews: reps,
        linkedExternalFeedback: feedback,
        reviewerJourneys: reps |> Enum.take(3) |> Enum.map(&reviewer_journey(tenant_id, &1.id)),
        note:
          "Evidence pack is an internal evidence snapshot. Automated hypotheses and correlations are not established facts."
      }

      result =
        EvidencePack
        |> Ash.Changeset.for_create(:create, %{
          app_id: app_id,
          entity_type: entity_type,
          entity_id: entity_id,
          title: title,
          body_json: Jason.encode!(body)
        })
        |> Ash.create(Util.ash_opts(tenant_id, actor))

      with {:ok, pack} <- result do
        Util.audit(tenant_id, "evidence_pack.generated",
          entity_type: "evidence_pack",
          entity_id: pack.id,
          actor: actor,
          detail: %{sourceType: entity_type, sourceId: entity_id, linkedFeedback: length(feedback)}
        )

        {:ok, pack.id}
      end
    end
  end

  defp evidence_source(tenant_id, "incident", id, actor) do
    with {:ok, incident} <- Revadra.Intelligence.ProductIntelligence.get_incident(tenant_id, id, actor) do
      intel =
        Util.one(
          tenant_id,
          from(x in "incident_intelligence",
            where: x.incident_id == ^id,
            select: %{
              root_cause_hypothesis: x.root_cause_hypothesis,
              confidence_score: x.confidence_score,
              time_to_signal_minutes: x.time_to_signal_minutes,
              suggested_actions_json: x.suggested_actions_json
            }
          )
        ) || %{}

      {:ok, {incident.app_id, incident.title, Map.merge(record(incident), intel)}}
    end
  end

  defp evidence_source(tenant_id, "feature_request", id, actor) do
    with {:ok, request} <- Revadra.Intelligence.FeatureRequests.get(tenant_id, id, actor) do
      roadmap =
        case Ash.get(FeatureRoadmapLink, id, Util.system(tenant_id, not_found_error?: false)) do
          {:ok, %{} = link} ->
            Map.take(link, [:milestone, :project_url, :target_version, :roadmap_status])

          _ ->
            %{milestone: nil, project_url: nil, target_version: nil, roadmap_status: nil}
        end

      {:ok, {request.app_id, request.title, Map.merge(record(request), roadmap)}}
    end
  end

  defp evidence_source(tenant_id, "known_issue", id, actor) do
    with {:ok, issue} <- Revadra.Intelligence.ProductIntelligence.get_known_issue(tenant_id, id, actor) do
      shared =
        Util.all(
          tenant_id,
          from(x in "known_issue_app_links", where: x.known_issue_id == ^id, select: %{app_id: x.app_id})
        )

      {:ok, {issue.app_id, issue.title, Map.put(record(issue), :sharedApps, shared)}}
    end
  end

  defp evidence_source(tenant_id, "cross_app_signal", id, actor) do
    row =
      Util.one(
        tenant_id,
        from(s in "cross_app_signals",
          where: s.id == ^id,
          select: %{
            id: s.id,
            signal_key: s.signal_key,
            title: s.title,
            summary: s.summary,
            confidence_score: s.confidence_score,
            app_ids_json: s.app_ids_json,
            review_count: s.review_count,
            status: s.status
          }
        )
      )

    if row && signal_visible?(row, actor),
      do: {:ok, {nil, row.title, row}},
      else: {:error, UserError.new("Cross-App-Signal nicht gefunden.", "Cross-app signal not found.")}
  end

  defp evidence_source(tenant_id, "release", id, actor) do
    {app_id, version, platform} =
      case String.split(id, "|") do
        [app, version, platform | _] -> {app, version, platform}
        [app, version] -> {app, version, ""}
        _ -> {id, "", ""}
      end

    evidence =
      Util.one(
        tenant_id,
        from(e in "release_evidence",
          where: e.app_id == ^app_id and e.version == ^version and fragment("COALESCE(?, '')", e.platform) == ^platform,
          select: e.evidence_json
        )
      )

    if evidence && Apps.accessible?(actor, app_id),
      do: {:ok, {app_id, "Release #{version}", Util.json(evidence, %{})}},
      else:
        {:error,
         UserError.new("Release-Evidenz noch nicht berechnet.", "Release evidence has not been calculated yet.")}
  end

  defp evidence_source(_tenant_id, _type, _id, _actor),
    do: {:error, UserError.new("Ungültiger Evidenz-Typ.", "Invalid evidence type.")}

  defp signal_visible?(row, %Revadra.Actor{app_ids: ids}) when is_list(ids) do
    app_ids = Util.json(row.app_ids_json, [])
    app_ids != [] and Enum.all?(app_ids, &(&1 in ids))
  end

  defp signal_visible?(_row, _actor), do: true

  defp record(struct) do
    struct
    |> Map.from_struct()
    |> Map.drop([:__meta__, :__metadata__, :__lateral_join_source__, :__order__, :aggregates, :calculations])
    |> Enum.reject(fn {_k, v} -> match?(%Ash.NotLoaded{}, v) or match?(%Ash.ForbiddenField{}, v) end)
    |> Map.new()
  end

  defp representative_reviews(tenant_id, type, id) when type in ["incident", "feature_request", "known_issue"] do
    {table, column} =
      case type do
        "incident" -> {"incident_reviews", :incident_id}
        "feature_request" -> {"feature_request_reviews", :feature_request_id}
        "known_issue" -> {"known_issue_reviews", :known_issue_id}
      end

    Util.all(
      tenant_id,
      from(x in table,
        join: r in "reviews",
        on: r.id == x.review_id,
        where: field(x, ^column) == ^id,
        order_by: [asc: r.rating, desc: Util.effective_at(r)],
        limit: 10,
        select: %{
          id: r.id,
          rating: r.rating,
          title: r.title,
          body: r.body,
          territory: r.territory,
          app_version: r.app_version
        }
      )
    )
  end

  defp representative_reviews(_tenant_id, _type, _id), do: []

  defp linked_feedback(tenant_id, type, id) do
    Util.all(
      tenant_id,
      from(l in "feedback_links",
        join: f in "feedback_items",
        on: f.id == l.feedback_item_id,
        join: s in "feedback_sources",
        on: s.id == f.source_id,
        where: l.entity_type == ^type and l.entity_id == ^id,
        order_by: [desc: fragment("COALESCE(?, ?)", f.source_created_at, f.created_at)],
        limit: 30,
        select: %{
          id: f.id,
          title: f.title,
          body: f.body,
          rating: f.rating,
          author: f.author,
          version: f.version,
          source_created_at: f.source_created_at,
          source_name: s.name,
          source_kind: s.kind
        }
      )
    )
  end

  @doc "Reviews of the same reviewer (by `review_insights.reviewer_key`) in the same app, plus the review's revisions."
  def reviewer_journey(tenant_id, review_id) do
    row =
      Util.one(
        tenant_id,
        from(r in "reviews",
          left_join: i in "review_insights",
          on: i.review_id == r.id,
          where: r.id == ^review_id,
          select: %{id: r.id, app_id: r.app_id, reviewer_key: i.reviewer_key}
        )
      )

    if row do
      linked =
        if row.reviewer_key do
          Util.all(
            tenant_id,
            from(r in "reviews",
              join: i in "review_insights",
              on: i.review_id == r.id,
              where: i.reviewer_key == ^row.reviewer_key and r.app_id == ^row.app_id,
              order_by: [asc: Util.effective_at(r)],
              select: %{
                id: r.id,
                rating: r.rating,
                title: r.title,
                status: r.status,
                app_version: r.app_version,
                sentiment_score: i.sentiment_score,
                resolution_score: i.resolution_score
              }
            )
          )
        else
          []
        end

      revisions =
        Util.all(
          tenant_id,
          from(rv in "review_revisions",
            where: rv.review_id == ^review_id,
            order_by: [asc: rv.detected_at],
            select: %{previous_rating: rv.previous_rating, new_rating: rv.new_rating, detected_at: rv.detected_at}
          )
        )

      reviews = if Enum.any?(linked, &(&1.id == review_id)), do: linked, else: linked ++ [%{id: review_id}]
      %{reviewId: review_id, reviewerKey: row.reviewer_key, reviews: reviews, revisions: revisions}
    end
  end

  # -- Listing -------------------------------------------------------------------------------------------------------

  @doc "Configuration lists for the automation page (admins): watchlists, outages, guardrails, metadata."
  def list_configuration(tenant_id, actor) do
    opts = Util.ash_opts(tenant_id, actor)
    names = tenant_id |> Apps.list(actor) |> Map.new(&{&1.id, &1.name})
    with_name = fn rows -> Enum.map(rows, &Map.put(&1, :app_name, names[&1.app_id])) end

    %{
      watchlists:
        ReleaseWatchlist
        |> Ash.Query.sort(active: :desc, updated_at: :desc)
        |> Ash.read!(opts)
        |> with_name.(),
      outages:
        OutageMode
        |> Ash.Query.sort(status: :asc, started_at: :desc)
        |> Ash.read!(opts)
        |> with_name.(),
      guardrails: PolicyGuardrail |> Ash.read!(opts) |> with_name.() |> Enum.sort_by(&(&1.app_name || "")),
      metadata: AppMetadataExpectation |> Ash.read!(opts) |> with_name.() |> Enum.sort_by(&(&1.app_name || ""))
    }
  end
end
