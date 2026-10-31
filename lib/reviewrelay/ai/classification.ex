defmodule ReviewRelay.AI.Classification do
  @moduledoc """
  AI label classification (port of `src/lib/review-labels.ts`): classify a review and store missing label
  assignments; the auto-classify queue processes reviews of apps with `auto_classify_reviews` that were never
  attempted (`review_classification_state`: processing → done | error, one attempt per review).
  """

  require Ash.Query
  require Logger

  alias ReviewRelay.AI.{Candidates, Drafts, Labels, ReviewClassificationState}
  alias ReviewRelay.Reviews.ReviewLabelAssignment
  alias ReviewRelay.{Tenancy, UserError}

  @doc """
  Classifies a review and adds the missing assignments (`source` "ai" by default; `created_by_user_id` optional).
  Returns `{:ok, [label]}` (the matched enabled labels) or `{:error, %UserError{}}`.
  """
  def classify_and_store(tenant_id, review_id, source \\ "ai", created_by_user_id \\ nil) do
    opts = Tenancy.system_opts(tenant_id)

    with {:ok, slugs} <- Drafts.classify(tenant_id, review_id) do
      labels = tenant_id |> Labels.enabled() |> Enum.filter(&(&1.slug in slugs))

      existing =
        ReviewLabelAssignment
        |> Ash.Query.filter(review_id == ^review_id)
        |> Ash.Query.select([:label_id])
        |> Ash.read!(opts)
        |> MapSet.new(& &1.label_id)

      labels
      |> Enum.reject(&MapSet.member?(existing, &1.id))
      |> Enum.each(fn label ->
        ReviewLabelAssignment
        |> Ash.Changeset.for_create(:create, %{
          review_id: review_id,
          label_id: label.id,
          source: source,
          created_by_user_id: created_by_user_id
        })
        |> Ash.create!(opts)
      end)

      {:ok, labels}
    end
  end

  @doc "Processes up to `limit` (default 10) never-attempted reviews of auto-classify apps. Returns `%{completed, failed}`."
  def process_automatic(tenant_id, limit \\ 10) do
    opts = Tenancy.system_opts(tenant_id)

    tenant_id
    |> Candidates.unclassified_reviews(max(1, limit))
    |> Enum.reduce(%{completed: 0, failed: 0}, fn review_id, acc ->
      set_state(opts, review_id, "processing", nil)

      case safe_classify(tenant_id, review_id) do
        {:ok, labels} ->
          set_state(opts, review_id, "done", nil)

          ReviewRelay.Audit.log(tenant_id, "review.labels_auto_classified",
            entity_type: "review",
            entity_id: review_id,
            actor: "worker",
            detail: Jason.encode!(%{labels: Enum.map(labels, & &1.slug)})
          )

          %{acc | completed: acc.completed + 1}

        {:error, error} ->
          message = error |> error_text() |> String.slice(0, 1000)
          set_state(opts, review_id, "error", message)

          ReviewRelay.Audit.log(tenant_id, "review.labels_auto_classification_failed",
            entity_type: "review",
            entity_id: review_id,
            actor: "worker",
            detail: Jason.encode!(%{error: message})
          )

          %{acc | failed: acc.failed + 1}
      end
    end)
  end

  defp safe_classify(tenant_id, review_id) do
    classify_and_store(tenant_id, review_id, "ai_auto", nil)
  rescue
    error ->
      Logger.warning("[worker] auto classification crashed for #{review_id}: #{Exception.message(error)}")
      {:error, UserError.new("Die Klassifizierung ist fehlgeschlagen.", "Classification failed.")}
  end

  defp error_text(%UserError{en: en}), do: en
  defp error_text(other), do: inspect(other)

  defp set_state(opts, review_id, status, error) do
    ReviewClassificationState
    |> Ash.Changeset.for_create(:set, %{review_id: review_id, status: status, error: error})
    |> Ash.create!(opts)
  end

  @doc "Allows the auto classifier to try a review again."
  def reset(tenant_id, review_id) do
    ReviewClassificationState
    |> Ash.Query.filter(review_id == ^review_id)
    |> Ash.bulk_destroy!(:destroy, %{}, Tenancy.system_opts(tenant_id, strategy: [:atomic, :stream]))

    :ok
  end
end
