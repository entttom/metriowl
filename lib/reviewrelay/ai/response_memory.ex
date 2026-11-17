defmodule ReviewRelay.AI.ResponseMemory do
  @moduledoc """
  Approved response memory (port of `src/lib/response-memory.ts`): previously published responses to similar
  reviews of the same app (token cosine similarity ≥ 0.12 over the 500 most recently updated published reviews).
  """

  require Ash.Query

  alias ReviewRelay.AI.{Privacy, Text}
  alias ReviewRelay.Reviews.Review
  alias ReviewRelay.Tenancy

  @min_similarity 0.12

  @doc """
  Similar published responses for a review (`limit` 1–10, default 5), most similar first. Each entry is a map with
  `id, title, body, rating, published_response_body, app_version, territory, similarity`.
  `opts` are Ash options (default: system).
  """
  def similar_published_responses(tenant_id, review_id, limit \\ 5, opts \\ nil) do
    opts = opts || Tenancy.system_opts(tenant_id)

    case Ash.get(Review, review_id, Keyword.put(opts, :not_found_error?, false)) do
      {:ok, %Review{} = current} ->
        needle = Text.memory_tokens("#{current.title || ""} #{current.body || ""}")

        Review
        |> Ash.Query.filter(app_id == ^current.app_id and id != ^current.id and not is_nil(published_response_body))
        |> Ash.Query.sort(updated_at: :desc)
        |> Ash.Query.limit(500)
        |> Ash.Query.select([:id, :title, :body, :rating, :published_response_body, :app_version, :territory])
        |> Ash.read!(opts)
        |> Enum.map(fn row ->
          %{
            id: row.id,
            title: row.title,
            body: row.body,
            rating: row.rating,
            published_response_body: row.published_response_body,
            app_version: row.app_version,
            territory: row.territory,
            similarity: Text.cosine(needle, Text.memory_tokens("#{row.title || ""} #{row.body || ""}"))
          }
        end)
        |> Enum.filter(&(&1.similarity >= @min_similarity))
        |> Enum.sort_by(& &1.similarity, :desc)
        |> Enum.take(limit |> max(1) |> min(10))

      _ ->
        []
    end
  end

  @doc """
  Prompt block with the top 4 similar published responses (empty string when there are none). The texts of the other
  reviews and their responses go through the tenant's AI privacy filter like the review being answered.
  """
  def context(tenant_id, review_id) do
    case similar_published_responses(tenant_id, review_id, 4) do
      [] ->
        ""

      rows ->
        privacy = Privacy.settings(tenant_id)
        redact = &Privacy.redact_with(privacy, &1).text

        examples =
          rows
          |> Enum.with_index(1)
          |> Enum.map_join("\n\n", fn {row, index} ->
            review_text = redact.(Text.clip(present(row.title) || row.body || "", 500))
            response = redact.(Text.clip(row.published_response_body, 800))

            "Example #{index} (#{round(row.similarity * 100)}% text similarity, #{row.rating}★):\n" <>
              "Review: #{review_text}\nPublished response: #{response}"
          end)

        "Approved response memory. These are previously published responses to similar reviews. Use them only as tone/style references; never copy facts that are not independently supported for the current review:\n" <>
          examples
    end
  end

  defp present(value) when value in [nil, ""], do: nil
  defp present(value), do: value
end
