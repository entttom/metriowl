defmodule ReviewRelay.Intelligence.RatingUplift do
  @moduledoc """
  Rating changes after a published response (port of `src/lib/feedback/rating-uplift.ts`). Only answered reviews with
  rating revisions yield observations; unrevised answered negatives are counted in SQL. Observational, not causal.
  """

  import Ecto.Query

  alias ReviewRelay.Intelligence.Util

  @publish_events ~w(review.web_published review.submitted review.api_published)

  @doc "Uplift summary for the given apps (`nil` = all): totals, by app and by response source (ai/manual/unknown)."
  def compute(tenant_id, app_ids \\ nil) do
    revised = from(rv in "review_revisions", select: rv.review_id)

    reviews_query =
      from r in "reviews",
        where: not is_nil(r.published_response_body) and r.id in subquery(revised),
        select: %{id: r.id, app_id: r.app_id, rating: r.rating}

    reviews = Util.all(tenant_id, scope(reviews_query, app_ids))

    unrevised_query =
      from r in "reviews",
        where:
          not is_nil(r.published_response_body) and r.rating <= 2 and r.id not in subquery(revised) and
            r.app_id in subquery(from(a in "apps", select: a.id)),
        select: count()

    unrevised_negative = Util.one(tenant_id, scope(unrevised_query, app_ids)) || 0
    ids = Enum.map(reviews, & &1.id)

    revisions =
      if ids == [] do
        %{}
      else
        tenant_id
        |> Util.all(
          from(rv in "review_revisions",
            where: rv.review_id in ^ids,
            order_by: [asc: rv.detected_at],
            select: %{
              review_id: rv.review_id,
              previous_rating: rv.previous_rating,
              new_rating: rv.new_rating,
              detected_at: rv.detected_at
            }
          )
        )
        |> Enum.group_by(& &1.review_id)
      end

    published = first_publish(tenant_id, ids)
    sources = draft_sources(tenant_id, ids)

    {answered_negative, observations} =
      Enum.reduce(reviews, {unrevised_negative, []}, fn review, {negatives, obs} ->
        review_revisions = Map.get(revisions, review.id, [])

        original =
          case review_revisions do
            [first | _] -> first.previous_rating
            [] -> review.rating
          end

        negatives = if original <= 2, do: negatives + 1, else: negatives
        {negatives, observation(review, review_revisions, published[review.id], sources[review.id]) ++ obs}
      end)

    observations = Enum.reverse(observations)

    Map.merge(summarize(observations), %{
      answered_negative: answered_negative,
      by_app:
        observations
        |> Enum.group_by(& &1.app_id)
        |> Enum.map(fn {app_id, rows} -> Map.put(summarize(rows), :app_id, app_id) end),
      by_source:
        Enum.map(["ai", "manual", "unknown"], fn source ->
          observations |> Enum.filter(&(&1.source == source)) |> summarize() |> Map.put(:source, source)
        end)
    })
  end

  defp scope(query, nil), do: query
  defp scope(query, app_ids), do: where(query, [r], r.app_id in ^app_ids)

  defp observation(_review, _revisions, nil, _source), do: []

  defp observation(review, revisions, published_at, source) do
    case Enum.filter(revisions, &(NaiveDateTime.compare(&1.detected_at, published_at) == :gt)) do
      [] ->
        []

      after_publication ->
        before = hd(after_publication).previous_rating
        last = List.last(after_publication).new_rating
        raw = source || ""

        kind =
          cond do
            String.contains?(raw, "ai") -> "ai"
            String.contains?(raw, "manual") -> "manual"
            true -> "unknown"
          end

        [
          %{
            review_id: review.id,
            app_id: review.app_id,
            before: before,
            after: last,
            delta: last - before,
            source: kind
          }
        ]
    end
  end

  defp first_publish(_tenant_id, []), do: %{}

  defp first_publish(tenant_id, ids) do
    tenant_id
    |> Util.all(
      from(l in "audit_logs",
        where: l.entity_type == "review" and l.entity_id in ^ids and l.event in ^@publish_events,
        group_by: l.entity_id,
        select: {l.entity_id, min(l.created_at)}
      )
    )
    |> Map.new()
  end

  defp draft_sources(_tenant_id, []), do: %{}

  defp draft_sources(tenant_id, ids) do
    tenant_id
    |> Util.all(
      from(d in "review_drafts",
        where: d.review_id in ^ids and d.status == "submitted",
        distinct: d.review_id,
        order_by: [asc: d.review_id, desc: d.updated_at, desc: d.created_at],
        select: {d.review_id, d.source}
      )
    )
    |> Map.new()
  end

  defp summarize(rows) do
    count = length(rows)

    %{
      changed_after_response: count,
      improved: Enum.count(rows, &(&1.delta > 0)),
      worsened: Enum.count(rows, &(&1.delta < 0)),
      unchanged: Enum.count(rows, &(&1.delta == 0)),
      average_delta: if(count > 0, do: Enum.sum(Enum.map(rows, & &1.delta)) / count, else: 0.0)
    }
  end
end
