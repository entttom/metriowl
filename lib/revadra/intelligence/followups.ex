defmodule Revadra.Intelligence.Followups do
  @moduledoc """
  Follow-up campaigns after a fixed known issue (port of `src/lib/feedback/followups.ts`): already answered reviews
  linked to the known issue get a new AI draft (`Revadra.AI.Drafts.generate/3`, 5 per worker run). Nothing is
  published automatically.
  """

  import Ecto.Query
  require Ash.Query

  alias Revadra.Intelligence.{FollowupCampaign, ProductIntelligence, Util}
  alias Revadra.UserError

  @doc "Links all reviews of an incident to a known issue (source `incident`). Returns the number of incident reviews."
  def link_incident_reviews(tenant_id, known_issue_id, incident_id) do
    now = Util.now()

    review_ids =
      Util.all(tenant_id, from(x in "incident_reviews", where: x.incident_id == ^incident_id, select: x.review_id))

    Util.insert_ignore(
      tenant_id,
      "known_issue_reviews",
      Enum.map(
        review_ids,
        &%{id: Util.uuid(), known_issue_id: known_issue_id, review_id: &1, source: "incident", created_at: now}
      )
    )

    length(review_ids)
  end

  @doc "Creates a follow-up campaign for a fixed known issue. Returns `{:ok, campaign_id}`."
  def create_campaign(tenant_id, known_issue_id, actor) do
    with {:ok, issue} <- ProductIntelligence.get_known_issue(tenant_id, known_issue_id, actor),
         :ok <- ensure_fixed(issue),
         :ok <- ensure_no_active(tenant_id, issue.id) do
      for incident_id <-
            Util.all(tenant_id, from(i in "incidents", where: i.known_issue_id == ^issue.id, select: i.id)) do
        link_incident_reviews(tenant_id, issue.id, incident_id)
      end

      eligible =
        Util.all(
          tenant_id,
          from(k in "known_issue_reviews",
            join: r in "reviews",
            on: r.id == k.review_id,
            where: k.known_issue_id == ^issue.id and not is_nil(r.published_response_body),
            select: k.review_id
          )
        )

      if eligible == [] do
        {:error,
         UserError.new(
           "Für dieses Known Issue wurden keine bereits beantworteten Reviews gefunden.",
           "No already answered reviews were found for this known issue."
         )}
      else
        insert_campaign(tenant_id, issue, eligible, actor)
      end
    end
  end

  defp ensure_fixed(%{status: "fixed"}), do: :ok

  defp ensure_fixed(_),
    do:
      {:error,
       UserError.new(
         "Follow-up-Kampagnen sind erst möglich, wenn das Known Issue als Fixed markiert ist.",
         "Follow-up campaigns are only possible once the known issue is marked as fixed."
       )}

  defp ensure_no_active(tenant_id, known_issue_id) do
    active =
      FollowupCampaign
      |> Ash.Query.filter(known_issue_id == ^known_issue_id and status != "complete")
      |> Ash.Query.limit(1)
      |> Ash.read_one!(Util.system(tenant_id))

    if active,
      do:
        {:error,
         UserError.new(
           "Für dieses Known Issue existiert bereits eine aktive Follow-up-Kampagne.",
           "An active follow-up campaign already exists for this known issue."
         )},
      else: :ok
  end

  defp insert_campaign(tenant_id, issue, eligible, actor) do
    user_id = user_id(actor)

    with {:ok, campaign} <-
           FollowupCampaign
           |> Ash.Changeset.for_create(:create, %{
             known_issue_id: issue.id,
             app_id: issue.app_id,
             status: "pending",
             total_count: length(eligible),
             draft_count: 0,
             failed_count: 0,
             created_by_user_id: user_id
           })
           |> Ash.create(Util.ash_opts(tenant_id, actor)) do
      now = Util.now()

      Util.insert_ignore(
        tenant_id,
        "followup_campaign_reviews",
        Enum.map(
          eligible,
          &%{
            id: Util.uuid(),
            campaign_id: campaign.id,
            review_id: &1,
            status: "pending",
            created_at: now,
            updated_at: now
          }
        )
      )

      Util.audit(tenant_id, "followup_campaign.created",
        entity_type: "followup_campaign",
        entity_id: campaign.id,
        actor: actor,
        detail: %{knownIssueId: issue.id, total: length(eligible)}
      )

      {:ok, campaign.id}
    end
  end

  defp user_id(%Revadra.Actor{user_id: id}), do: id
  defp user_id(_), do: nil

  @doc "Campaigns, newest first, filtered by the actor's app access."
  def list(tenant_id, actor \\ nil) do
    FollowupCampaign
    |> Ash.Query.sort(created_at: :desc)
    |> Ash.read!(Util.ash_opts(tenant_id, actor))
  end

  @doc "Drafts up to `limit` (1–20) pending follow-ups and recounts the campaigns. Returns `%{drafted, failed}`."
  def process(tenant_id, limit \\ 5) do
    limit = limit |> max(1) |> min(20)

    pending =
      Util.all(
        tenant_id,
        from(x in "followup_campaign_reviews",
          join: c in "followup_campaigns",
          on: c.id == x.campaign_id,
          join: k in "known_issues",
          on: k.id == c.known_issue_id,
          where: x.status == "pending",
          order_by: [asc: x.created_at],
          limit: ^limit,
          select: %{
            id: x.id,
            campaign_id: x.campaign_id,
            review_id: x.review_id,
            known_issue_id: c.known_issue_id,
            created_by_user_id: c.created_by_user_id,
            title: k.title,
            fixed_version: k.fixed_version
          }
        )
      )

    result =
      Enum.reduce(pending, %{drafted: 0, failed: 0}, fn item, acc ->
        Util.update_all(
          tenant_id,
          from(c in "followup_campaigns", where: c.id == ^item.campaign_id and c.status == "pending"),
          status: "running",
          updated_at: Util.now()
        )

        case draft(tenant_id, item) do
          :ok -> %{acc | drafted: acc.drafted + 1}
          {:error, message} -> fail(tenant_id, item, message, acc)
        end
      end)

    recount(tenant_id)
    result
  end

  defp instruction(item) do
    [
      "This is a follow-up after a previously reported issue was fixed.",
      "Known issue: #{item.title}.",
      if(item.fixed_version, do: "Confirmed fixed version: #{item.fixed_version}.", else: ""),
      "Thank the reviewer for the earlier feedback. State only the confirmed fix information. Invite them to update and try again. Do not ask them to change their rating and do not imply that they must respond."
    ]
    |> Enum.reject(&(&1 == ""))
    |> Enum.join(" ")
  end

  defp draft(tenant_id, item) do
    opts = Util.system(tenant_id)

    with {:ok, review} <- fetch_review(tenant_id, item.review_id),
         {:ok, %{body: body}} when is_binary(body) <-
           Util.contract(Revadra.AI.Drafts).generate(tenant_id, review, instruction: instruction(item)),
         {:ok, draft} <-
           Revadra.Reviews.ReviewDraft
           |> Ash.Changeset.for_create(:create, %{
             review_id: item.review_id,
             body: body,
             human_instruction: "followup:#{item.known_issue_id}",
             status: "draft",
             version_number: 1,
             source: "ai_followup",
             created_by_user_id: item.created_by_user_id
           })
           |> Ash.create(opts) do
      now = Util.now()

      Util.update_all(tenant_id, from(x in "followup_campaign_reviews", where: x.id == ^item.id),
        draft_id: draft.id,
        status: "draft_ready",
        error: nil,
        updated_at: now
      )

      Util.update_all(tenant_id, from(r in "reviews", where: r.id == ^item.review_id),
        status: "draft_ready",
        snoozed_until: nil,
        error: nil,
        updated_at: now
      )

      :ok
    else
      {:error, reason} -> {:error, error_text(reason)}
      other -> {:error, error_text(other)}
    end
  end

  defp fetch_review(tenant_id, review_id) do
    case Ash.get(Revadra.Reviews.Review, review_id, Util.system(tenant_id, not_found_error?: false)) do
      {:ok, %{} = review} -> {:ok, review}
      _ -> {:error, UserError.new("Review nicht gefunden.", "Review not found.")}
    end
  end

  defp error_text(%UserError{de: de}), do: de
  defp error_text(:not_implemented), do: "KI-Entwürfe sind nicht verfügbar."
  defp error_text(%{__exception__: true} = error), do: Exception.message(error)
  defp error_text(other), do: inspect(other)

  defp fail(tenant_id, item, message, acc) do
    Util.update_all(tenant_id, from(x in "followup_campaign_reviews", where: x.id == ^item.id),
      status: "failed",
      error: String.slice(message, 0, 1200),
      updated_at: Util.now()
    )

    %{acc | failed: acc.failed + 1}
  end

  defp recount(tenant_id) do
    campaigns =
      Util.all(
        tenant_id,
        from(c in "followup_campaigns", where: c.status in ["pending", "running", "partial", "ready"], select: c.id)
      )

    for id <- campaigns do
      counts =
        Util.one(
          tenant_id,
          from(x in "followup_campaign_reviews",
            where: x.campaign_id == ^id,
            select: %{
              total: count(),
              drafts: sum(fragment("CASE WHEN ? = 'draft_ready' THEN 1 ELSE 0 END", x.status)),
              failed: sum(fragment("CASE WHEN ? = 'failed' THEN 1 ELSE 0 END", x.status)),
              pending: sum(fragment("CASE WHEN ? = 'pending' THEN 1 ELSE 0 END", x.status))
            }
          )
        )

      total = num(counts.total)
      pending = num(counts.pending)
      failed = num(counts.failed)

      status =
        cond do
          pending > 0 -> "running"
          submitted_count(tenant_id, id) == total and total > 0 -> "complete"
          failed > 0 -> "partial"
          true -> "ready"
        end

      Util.update_all(tenant_id, from(c in "followup_campaigns", where: c.id == ^id),
        status: status,
        total_count: total,
        draft_count: num(counts.drafts),
        failed_count: failed,
        updated_at: Util.now()
      )
    end
  end

  defp submitted_count(tenant_id, campaign_id) do
    Util.one(
      tenant_id,
      from(x in "followup_campaign_reviews",
        join: d in "review_drafts",
        on: d.id == x.draft_id,
        where: x.campaign_id == ^campaign_id and d.status == "submitted",
        select: count()
      )
    )
  end

  defp num(nil), do: 0
  defp num(%Decimal{} = d), do: Decimal.to_integer(d)
  defp num(n), do: n
end
