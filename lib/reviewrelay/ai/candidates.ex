defmodule ReviewRelay.AI.Candidates do
  @moduledoc """
  Candidate selection of the AI background steps. These are anti-joins across resources of several areas
  (reviews, drafts, audit log, explanations, translations) that the Node.js version ran as one SQL statement; they
  are read-only Ecto queries in the tenant schema (system work, no user input) and return ids only. All writes go
  through Ash.
  """

  import Ecto.Query

  alias ReviewRelay.{Repo, Tenancy}

  @max_enrichment_failures 3
  @enrichment_failure_window_days 7

  @doc "Unusable AI answers (`review.ai_enrichment_failed`) after which the enrichment queue skips a review."
  def max_enrichment_failures, do: @max_enrichment_failures

  @doc "Days a failed enrichment counts; afterwards (e.g. after a model change) the review is tried again."
  def enrichment_failure_window_days, do: @enrichment_failure_window_days

  @doc """
  Reviews with `spam_state = 'unchecked'` (imported ones only with `include_imported`), newest first. Reviews whose
  enrichment returned an unusable AI answer `max_enrichment_failures/0` times within the last
  `enrichment_failure_window_days/0` days are skipped.
  """
  def unchecked_reviews(tenant_id, limit, include_imported \\ false) do
    cutoff = DateTime.add(DateTime.utc_now(), -@enrichment_failure_window_days, :day)

    failures =
      from(a in "audit_logs",
        where:
          a.entity_type == "review" and a.entity_id == parent_as(:review).id and
            a.event == "review.ai_enrichment_failed" and a.created_at > type(^cutoff, :utc_datetime_usec),
        select: count()
      )

    query =
      from(r in "reviews",
        as: :review,
        where: r.spam_state == "unchecked" and subquery(failures) < ^@max_enrichment_failures,
        order_by: [desc: r.created_at],
        limit: ^limit,
        select: r.id
      )

    query = if include_imported, do: query, else: where(query, [r], r.status != "imported")
    Repo.all(query, prefix: Tenancy.prefix(tenant_id))
  end

  @doc "Reviews of auto-classify apps that were never attempted (no `review_classification_state` row)."
  def unclassified_reviews(tenant_id, limit) do
    from(r in "reviews",
      join: a in "apps",
      on: a.id == r.app_id and a.auto_classify_reviews == true,
      left_join: s in "review_classification_state",
      on: s.review_id == r.id,
      where: r.status != "imported" and is_nil(s.review_id),
      order_by: [asc: r.created_at, asc: r.id],
      limit: ^limit,
      select: r.id
    )
    |> Repo.all(prefix: Tenancy.prefix(tenant_id))
  end

  @doc """
  Open drafts (`draft`, `awaiting_approval`) of reviews in a language other than German/English without a German
  backtranslation, oldest first (`processDraftBacktranslations`). Returns `[{draft_id, detected_language}]`.
  """
  def drafts_needing_backtranslation(tenant_id, limit) do
    from(d in "review_drafts",
      as: :draft,
      join: r in "reviews",
      on: r.id == d.review_id,
      where:
        d.status in ["draft", "awaiting_approval"] and not is_nil(r.detected_language) and
          not like(fragment("LOWER(?)", r.detected_language), "de%") and
          not like(fragment("LOWER(?)", r.detected_language), "en%") and
          not exists(
            from(t in "review_translations",
              where:
                t.draft_id == parent_as(:draft).id and t.kind == "draft_backtranslation" and
                  t.target_language == "German",
              select: 1
            )
          ),
      order_by: [asc: d.created_at],
      limit: ^limit,
      select: {d.id, r.detected_language}
    )
    |> Repo.all(prefix: Tenancy.prefix(tenant_id))
  end

  @doc """
  AI drafts without a stored explanation, oldest first (`backfillDraftExplanations`): source `ai_*`,
  `telegram_ai`, or sent via Telegram and not manual. Returns `[{draft_id, review_id}]`.
  """
  def drafts_without_explanation(tenant_id, limit) do
    from(d in "review_drafts",
      as: :draft,
      left_join: e in "ai_draft_explanations",
      on: e.draft_id == d.id,
      where:
        is_nil(e.draft_id) and
          (like(d.source, "ai_%") or d.source == "telegram_ai" or
             (not is_nil(d.telegram_message_id) and not like(coalesce(d.source, ""), "manual%"))),
      order_by: [asc: d.created_at],
      limit: ^limit,
      select: {d.id, d.review_id}
    )
    |> Repo.all(prefix: Tenancy.prefix(tenant_id))
  end

  @doc """
  Published reviews with an AI draft that style learning has not processed yet (no audit event
  `review.style_learning_processed`), most recently updated first. Returns `[{review_id, app_id, final_body}]`.
  """
  def style_learning_rows(tenant_id, limit) do
    from(r in "reviews",
      as: :review,
      where:
        not is_nil(r.published_response_body) and
          exists(
            from(d in "review_drafts", where: d.review_id == parent_as(:review).id and like(d.source, "ai%"), select: 1)
          ) and
          not exists(
            from(a in "audit_logs",
              where:
                a.entity_type == "review" and a.entity_id == parent_as(:review).id and
                  a.event == "review.style_learning_processed",
              select: 1
            )
          ),
      order_by: [desc: r.updated_at],
      limit: ^limit,
      select: {r.id, r.app_id, r.published_response_body}
    )
    |> Repo.all(prefix: Tenancy.prefix(tenant_id))
  end
end
