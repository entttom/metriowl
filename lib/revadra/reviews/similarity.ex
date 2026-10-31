defmodule Revadra.Reviews.Similarity do
  @moduledoc """
  Context data of the review workspace: similar reviews (`similarReviews` of `src/lib/analytics.ts`, access filtered
  before ranking/LIMIT), published response examples (`similarPublishedResponses` of `src/lib/response-memory.ts`)
  and the reviewer journey (`reviewerJourney` of `src/lib/advanced-intelligence.ts`).
  """

  require Ash.Query

  alias Revadra.Actor
  alias Revadra.Reviews.{Review, ReviewLabelAssignment, ReviewRevision}
  alias Revadra.Tenancy

  @stopwords ~w(der die das und oder ein eine ist sind war mit für von auf zu ich wir sie es nicht the a an and or is are was with for from to i we you it not)

  def tokens(text, limit \\ nil) do
    text
    |> to_string()
    |> String.downcase()
    |> :unicode.characters_to_nfc_binary()
    |> String.replace(~r/[^a-z0-9äöüß]+/u, " ")
    |> String.split(~r/\s+/, trim: true)
    |> Enum.filter(&(String.length(&1) >= 3 and &1 not in @stopwords))
    |> Enum.uniq()
    |> then(&if(limit, do: Enum.take(&1, limit), else: &1))
    |> MapSet.new()
  end

  defp jaccard(a, b) do
    if MapSet.size(a) == 0 or MapSet.size(b) == 0 do
      0.0
    else
      inter = a |> MapSet.intersection(b) |> MapSet.size()
      inter / (MapSet.size(a) + MapSet.size(b) - inter)
    end
  end

  defp cosine(a, b) do
    if MapSet.size(a) == 0 or MapSet.size(b) == 0,
      do: 0.0,
      else: MapSet.size(MapSet.intersection(a, b)) / :math.sqrt(MapSet.size(a) * MapSet.size(b))
  end

  @doc "Up to `limit` similar reviews of apps the actor can access: `[%{review, score}]` (score ≥ 0.16)."
  def similar_reviews(%Actor{} = actor, target, limit \\ 15) do
    target_tokens = tokens("#{target.title} #{target.body}")
    labels = labels_by_review(actor.tenant_id)
    target_labels = Map.get(labels, target.id, MapSet.new())
    target_id = target.id

    Review
    |> Ash.Query.filter(id != ^target_id)
    |> Ash.read!(Tenancy.opts(actor))
    |> Enum.map(fn review ->
      text = jaccard(target_tokens, tokens("#{review.title} #{review.body}"))
      label = jaccard(target_labels, Map.get(labels, review.id, MapSet.new()))
      same_app = if review.app_id == target.app_id, do: 0.08, else: 0
      version = if target.app_version && review.app_version == target.app_version, do: 0.05, else: 0
      rating = if review.rating == target.rating, do: 0.03, else: 0
      %{review: review, score: min(1.0, text * 0.68 + label * 0.16 + same_app + version + rating)}
    end)
    |> Enum.filter(&(&1.score >= 0.16))
    |> Enum.sort_by(& &1.score, :desc)
    |> Enum.take(limit)
  end

  defp labels_by_review(tenant_id) do
    ReviewLabelAssignment
    |> Ash.read!(Tenancy.system_opts(tenant_id))
    |> Enum.group_by(& &1.review_id, & &1.label_id)
    |> Map.new(fn {id, labels} -> {id, MapSet.new(labels)} end)
  end

  @doc "Published responses to similar reviews of the same app: `[%{review, similarity}]` (≥ 0.12, at most 10)."
  def similar_published_responses(tenant_id, target, limit \\ 8) do
    needle = tokens("#{target.title} #{target.body}", 80)
    app_id = target.app_id
    target_id = target.id

    Review
    |> Ash.Query.filter(app_id == ^app_id and id != ^target_id and not is_nil(published_response_body))
    |> Ash.Query.sort(updated_at: :desc)
    |> Ash.Query.limit(500)
    |> Ash.read!(Tenancy.system_opts(tenant_id))
    |> Enum.map(&%{review: &1, similarity: cosine(needle, tokens("#{&1.title} #{&1.body}", 80))})
    |> Enum.filter(&(&1.similarity >= 0.12))
    |> Enum.sort_by(& &1.similarity, :desc)
    |> Enum.take(limit |> max(1) |> min(10))
  end

  @doc "Pseudonymous reviewer key: hash of app, source and normalized nickname (nil without a nickname)."
  def reviewer_key(review) do
    nick =
      review.reviewer_nickname |> to_string() |> String.downcase() |> String.trim() |> String.replace(~r/\s+/u, " ")

    if nick == "",
      do: nil,
      else:
        :crypto.hash(:sha256, "#{review.app_id}|#{review.source || "app_store"}|#{nick}") |> Base.encode16(case: :lower)
  end

  @doc "`%{reviewer_key, reviews, revisions}` for the review's reviewer within the same app."
  def journey(tenant_id, review) do
    sys = Tenancy.system_opts(tenant_id)
    key = reviewer_key(review)
    app_id = review.app_id
    source = review.source
    nickname = review.reviewer_nickname

    reviews =
      if key do
        Review
        |> Ash.Query.filter(app_id == ^app_id and source == ^source and reviewer_nickname == ^nickname)
        |> Ash.Query.sort(created_at: :asc)
        |> Ash.read!(sys)
        |> Enum.filter(&(reviewer_key(&1) == key))
        |> Enum.sort_by(&DateTime.to_unix(&1.apple_created_at || &1.created_at, :microsecond))
      else
        [review]
      end

    reviews = if Enum.any?(reviews, &(&1.id == review.id)), do: reviews, else: reviews ++ [review]
    review_id = review.id

    revisions =
      ReviewRevision
      |> Ash.Query.filter(review_id == ^review_id)
      |> Ash.Query.sort(detected_at: :asc)
      |> Ash.read!(sys)

    %{
      reviewer_key: key,
      reviews: Enum.map(reviews, &Map.put(&1, :resolution_score, resolution_score(&1, revisions))),
      revisions: revisions
    }
  end

  defp resolution_score(review, revisions) do
    own = Enum.filter(revisions, &(&1.review_id == review.id))

    score =
      if(review.published_response_body, do: 15, else: 0) +
        if(Enum.any?(own, &(&1.new_rating > &1.previous_rating)), do: 35, else: 0) -
        if(Enum.any?(own, &(&1.new_rating < &1.previous_rating)), do: 15, else: 0)

    score |> max(0) |> min(100)
  end
end
