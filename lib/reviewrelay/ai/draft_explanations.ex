defmodule ReviewRelay.AI.DraftExplanations do
  @moduledoc """
  Deterministic draft explanations (port of `src/lib/draft-explanations.ts`): which facts were available when an AI
  draft was generated (review language/rating/version, app settings, linked known issues, release notes, brand
  rules, telemetry matches, open service-status events). At most 40 facts, stored per draft as JSON.
  """

  require Ash.Query

  alias ReviewRelay.AI.{AIDraftExplanation, BrandRule, Candidates}
  alias ReviewRelay.Tenancy

  @doc "Facts for a review: `[%{kind, label, value, source}]` (empty when the review does not exist)."
  def facts_for_review(tenant_id, review_id) do
    opts = Tenancy.system_opts(tenant_id)

    with {:ok, %{} = review} <-
           Ash.get(ReviewRelay.Reviews.Review, review_id, Keyword.put(opts, :not_found_error?, false)),
         {:ok, %{} = app} <-
           Ash.get(ReviewRelay.Reviews.App, review.app_id, Keyword.put(opts, :not_found_error?, false)) do
      [
        fact(
          "review",
          "Review language",
          review.detected_language || review.source_locale || review.territory || "unknown",
          "review"
        ),
        fact("review", "Rating", "#{review.rating}/5", "review"),
        review.app_version && fact("review", "App version", review.app_version, "review"),
        present(app.tone) && fact("brand", "Configured tone", app.tone, "app settings"),
        present(app.addressing) && fact("brand", "Form of address", app.addressing, "app settings"),
        present(app.support_email) && fact("app_fact", "Support email", app.support_email, "app settings"),
        present(app.support_url) && fact("app_fact", "Support URL", app.support_url, "app settings")
      ]
      |> Enum.filter(& &1)
      |> Kernel.++(known_issue_facts(review.id, opts))
      |> Kernel.++(release_note_facts(app.id, review.app_version, opts))
      |> Kernel.++(brand_facts(app.id, opts))
      |> Kernel.++(telemetry_facts(review.id, opts))
      |> Kernel.++(status_facts(app.id, opts))
      |> Enum.take(40)
    else
      _ -> []
    end
  end

  defp fact(kind, label, value, source), do: %{kind: kind, label: label, value: to_string(value), source: source}

  defp present(value) when value in [nil, ""], do: nil
  defp present(value), do: value

  defp known_issue_facts(review_id, opts) do
    issue_ids =
      ReviewRelay.Intelligence.KnownIssueReview
      |> Ash.Query.filter(review_id == ^review_id)
      |> Ash.Query.select([:known_issue_id])
      |> Ash.read!(opts)
      |> Enum.map(& &1.known_issue_id)

    if issue_ids == [] do
      []
    else
      ReviewRelay.Intelligence.KnownIssue
      |> Ash.Query.filter(id in ^issue_ids)
      |> Ash.Query.sort(updated_at: :desc)
      |> Ash.Query.limit(5)
      |> Ash.read!(opts)
      |> Enum.map(&fact("known_issue", "Known issue (#{&1.status})", &1.title, "Known Issues"))
    end
  end

  defp release_note_facts(_app_id, version, _opts) when version in [nil, ""], do: []

  defp release_note_facts(app_id, version, opts) do
    ReviewRelay.Reviews.ReleaseNote
    |> Ash.Query.filter(app_id == ^app_id and version == ^version)
    |> Ash.read!(opts)
    |> Enum.sort_by(&sort_key(&1.released_at || &1.synced_at), :desc)
    |> Enum.take(4)
    |> Enum.map(
      &fact(
        "release_note",
        "Release note #{&1.source}/#{&1.locale}",
        String.slice(&1.notes || "", 0, 500),
        "release notes"
      )
    )
  end

  defp sort_key(nil), do: 0
  defp sort_key(%DateTime{} = value), do: DateTime.to_unix(value, :microsecond)

  defp brand_facts(app_id, opts) do
    BrandRule
    |> Ash.Query.filter(app_id == ^app_id and enabled == true)
    |> Ash.Query.sort(created_at: :asc)
    |> Ash.Query.limit(20)
    |> Ash.read!(opts)
    |> Enum.map(fn rule ->
      value =
        rule.instruction || [rule.source_text, rule.replacement_text] |> Enum.reject(&is_nil/1) |> Enum.join(" → ")

      fact("brand", rule.kind, value, "brand rules")
    end)
  end

  defp telemetry_facts(review_id, opts) do
    correlations =
      ReviewRelay.Public.ReviewTelemetryCorrelation
      |> Ash.Query.filter(review_id == ^review_id)
      |> Ash.Query.sort(score: :desc)
      |> Ash.Query.limit(5)
      |> Ash.read!(opts)

    signals =
      case Enum.map(correlations, & &1.telemetry_signal_id) do
        [] ->
          %{}

        ids ->
          ReviewRelay.Public.TelemetrySignal |> Ash.Query.filter(id in ^ids) |> Ash.read!(opts) |> Map.new(&{&1.id, &1})
      end

    Enum.flat_map(correlations, fn c ->
      case signals[c.telemetry_signal_id] do
        nil ->
          []

        signal ->
          [
            fact(
              "telemetry",
              "Telemetry match #{round(c.score * 100)}%",
              signal.title,
              c.reason || "telemetry correlation"
            )
          ]
      end
    end)
  end

  defp status_facts(app_id, opts) do
    integrations =
      ReviewRelay.Settings.ServiceStatusIntegration
      |> Ash.Query.filter(is_nil(app_id) or app_id == ^app_id)
      |> Ash.read!(opts)
      |> Map.new(&{&1.id, &1})

    if integrations == %{} do
      []
    else
      ids = Map.keys(integrations)

      ReviewRelay.Settings.ServiceStatusEvent
      |> Ash.Query.filter(integration_id in ^ids and is_nil(resolved_at))
      |> Ash.Query.sort(updated_at: :desc)
      |> Ash.Query.limit(5)
      |> Ash.read!(opts)
      |> Enum.map(fn event ->
        fact(
          "service_status",
          "Service status: #{integrations[event.integration_id].name}",
          "#{event.title} (#{event.state})",
          "service status integration"
        )
      end)
    end
  end

  @doc "Stores (or replaces) the explanation of a draft and returns the facts."
  def store(tenant_id, draft_id, review_id) do
    facts = facts_for_review(tenant_id, review_id)

    AIDraftExplanation
    |> Ash.Changeset.for_create(:store, %{draft_id: draft_id, review_id: review_id, facts_json: Jason.encode!(facts)})
    |> Ash.create!(Tenancy.system_opts(tenant_id))

    facts
  end

  @doc "Creates missing explanations for AI drafts (oldest first, `limit` 1–500). Returns `%{created, checked}`."
  def backfill(tenant_id, limit \\ 50) do
    rows = Candidates.drafts_without_explanation(tenant_id, limit |> max(1) |> min(500))
    Enum.each(rows, fn {draft_id, review_id} -> store(tenant_id, draft_id, review_id) end)
    %{created: length(rows), checked: length(rows)}
  end

  @doc """
  Explanation of a draft: `%{facts, created_at}` or `nil`. `opts` are the Ash options of the viewer (the review's
  app must be accessible) or system options.
  """
  def for_draft(opts, draft_id) do
    AIDraftExplanation
    |> Ash.Query.filter(draft_id == ^draft_id)
    |> Ash.read_one(opts)
    |> case do
      {:ok, %AIDraftExplanation{facts_json: json, created_at: created_at}} ->
        facts =
          case Jason.decode(json) do
            {:ok, list} when is_list(list) -> list
            _ -> []
          end

        %{facts: facts, created_at: created_at}

      _ ->
        nil
    end
  end
end
