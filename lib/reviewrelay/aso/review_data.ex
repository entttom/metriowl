defmodule ReviewRelay.ASO.ReviewData do
  @moduledoc """
  Read-only access of the ASO area to the facts it needs from other areas: review languages and review texts, release
  notes and the `AppMetadataExpectation` of an app. **Owner: ASO agent (4).** Every function takes the tenant id and
  assumes the caller already checked access to the app (`ASO.Access.fetch_app/2`).
  """

  import Ecto.Query

  alias ReviewRelay.ASO.Text
  alias ReviewRelay.Intelligence.AppMetadataExpectation
  alias ReviewRelay.Tenancy

  @doc """
  Number of reviews per language (base language, lower case) of an app, from the stored `detected_language`.
  Reviews without a detected language are not counted.
  """
  @spec review_languages(String.t(), String.t()) :: %{String.t() => non_neg_integer()}
  def review_languages(tenant_id, app_id) do
    from(r in "reviews",
      where: r.app_id == ^app_id and not is_nil(r.detected_language) and r.detected_language != "",
      group_by: r.detected_language,
      select: {r.detected_language, count(r.id)}
    )
    |> ReviewRelay.Repo.all(prefix: Tenancy.prefix(tenant_id))
    |> Enum.reduce(%{}, fn {language, count}, acc ->
      case Text.language_of(language) do
        nil -> acc
        code -> Map.update(acc, code, count, &(&1 + count))
      end
    end)
  end

  @doc """
  Reviews of an app for term extraction (newest first, at most `limit`, default 2000):
  `%{id, rating, language, text}` with `text` = title and body. Reviews without any text are left out.
  """
  @spec reviews(String.t(), String.t(), keyword()) :: [map()]
  def reviews(tenant_id, app_id, opts \\ []) do
    limit = Keyword.get(opts, :limit, 2000)

    from(r in "reviews",
      where: r.app_id == ^app_id,
      order_by: [desc: coalesce(r.apple_created_at, r.created_at), desc: r.id],
      limit: ^limit,
      select: %{id: r.id, rating: r.rating, language: r.detected_language, title: r.title, body: r.body}
    )
    |> ReviewRelay.Repo.all(prefix: Tenancy.prefix(tenant_id))
    |> Enum.map(fn review ->
      text = [review.title, review.body] |> Enum.reject(&(&1 in [nil, ""])) |> Enum.join(". ")
      %{id: review.id, rating: review.rating, language: Text.language_of(review.language), text: text}
    end)
    |> Enum.reject(&(&1.text == ""))
  end

  @doc "Release notes texts of an app (newest first, at most 30), as one list of strings."
  @spec release_notes(String.t(), String.t()) :: [String.t()]
  def release_notes(tenant_id, app_id) do
    from(n in "release_notes",
      where: n.app_id == ^app_id,
      order_by: [desc: n.released_at, desc: n.synced_at],
      limit: 30,
      select: n.notes
    )
    |> ReviewRelay.Repo.all(prefix: Tenancy.prefix(tenant_id))
    |> Enum.reject(&(&1 in [nil, ""]))
  end

  @doc """
  The store metadata expectations of an app as lists: `%{store_claims: [..], expected: [..], unsupported: [..]}`
  (the admin enters them as free text separated by line breaks, commas or semicolons).
  """
  @spec expectations(String.t(), String.t()) :: %{
          store_claims: [String.t()],
          expected: [String.t()],
          unsupported: [String.t()]
        }
  def expectations(tenant_id, app_id) do
    case Ash.get(AppMetadataExpectation, app_id, Tenancy.system_opts(tenant_id, not_found_error?: false)) do
      {:ok, %AppMetadataExpectation{} = row} ->
        %{
          store_claims: split(row.store_claims),
          expected: split(row.expected_capabilities),
          unsupported: split(row.unsupported_capabilities)
        }

      _ ->
        %{store_claims: [], expected: [], unsupported: []}
    end
  end

  @doc """
  Splits a free-text list (line breaks, commas, semicolons, bullet characters) into trimmed entries.

      iex> ReviewRelay.ASO.ReviewData.split("- Dark Mode, Offline-Modus;\\nWidgets")
      ["Dark Mode", "Offline-Modus", "Widgets"]
      iex> ReviewRelay.ASO.ReviewData.split(nil)
      []
  """
  @spec split(String.t() | nil) :: [String.t()]
  def split(nil), do: []

  def split(text) do
    text
    |> String.split(~r/[\n\r,;•]+/u)
    |> Enum.map(&(&1 |> String.trim() |> String.trim_leading("-") |> String.trim_leading("*") |> String.trim()))
    |> Enum.reject(&(&1 == ""))
    |> Enum.uniq()
  end
end
