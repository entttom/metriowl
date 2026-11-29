defmodule MetriOwl.ASO.Analyses do
  @moduledoc """
  Runs `ASO.Rules.analyze/2` over the stored listings and keeps the results (`AsoAnalysis`). **Owner: ASO agent (4).
  Consumers: UI agent (tab "Analyse"), `ASO.Localization`.**

  * `run/3` analyses every listing of the app (one analysis per store and locale) plus an overall one
    (`locale: nil`, per store: completeness across locales, see `ASO.Rules.analyze_set/2`). Results are stored per
    `listing_hash` (the listing's content hash) and a context hash (the other locales, forbidden terms, primary locale,
    review languages), so an unchanged listing is not analysed twice (`force: true` re-runs). Needs app access and
    editor rights (as every ASO write; viewers only read `latest/2`); audited as `aso.analysis_run`. Returns `{:ok, analyses}` (possibly `[]` when the app has no listing yet – the UI
    then offers sync/manual entry).
  * The cross-locale checks: identical texts in locales of another language, texts that do not look like the
    language of their locale, and missing localisations for the app's primary locale and for the languages in which
    customers write reviews.
  * `latest/2` – the newest analysis per `(store, locale)`, no recomputation.
  * Only the newest 10 analyses per app, store and locale are kept.
  * An analysis is **advice**: findings are rule hits (see `ASO.Rules`), the score is the sum of rule penalties.
    No search volumes, no rankings.
  """

  require Ash.Query

  alias MetriOwl.{Actor, UserError}
  alias MetriOwl.ASO.{Access, AsoAnalysis, Listings, ReviewData, Rules}
  alias MetriOwl.ASO.Rules.Finding

  @keep 10

  @type analysis :: %{
          id: String.t(),
          app_id: String.t(),
          store: String.t(),
          locale: String.t() | nil,
          listing_hash: String.t() | nil,
          score: 0..100 | nil,
          findings: [Rules.finding()],
          stats: map(),
          created_at: DateTime.t()
        }

  @type opts :: [store: String.t(), locale: String.t(), force: boolean(), forbidden_terms: [String.t()]]

  @doc "Runs and stores the analyses (see the moduledoc)."
  @spec run(Actor.t(), String.t(), opts()) :: {:ok, [analysis()]} | {:error, UserError.t()}
  def run(actor, app_id, opts \\ []) do
    with {:ok, app} <- Access.fetch_app_for_edit(actor, app_id),
         {:ok, tenant_id} <- Access.tenant_id(actor) |> tenant_result() do
      listings = Listings.list(actor, app.id)

      ctx = %{
        tenant_id: tenant_id,
        app: app,
        listings: listings,
        review_languages: ReviewData.review_languages(tenant_id, app.id),
        forbidden_terms: Keyword.get(opts, :forbidden_terms, []),
        force: Keyword.get(opts, :force, false)
      }

      analyses =
        listings
        |> Enum.map(& &1.store)
        |> Enum.uniq()
        |> Enum.filter(&(is_nil(opts[:store]) or &1 == opts[:store]))
        |> Enum.flat_map(&analyse_store(ctx, &1, opts[:locale]))

      Access.audit(tenant_id, "aso.analysis_run",
        entity_type: "app",
        entity_id: app.id,
        detail: %{listings: length(listings), analyses: length(analyses)},
        actor: actor
      )

      {:ok, analyses}
    end
  end

  defp tenant_result({:ok, id}), do: {:ok, id}
  defp tenant_result(:error), do: Access.forbidden()

  defp analyse_store(ctx, store, only_locale) do
    store_listings = Enum.filter(ctx.listings, &(&1.store == store))

    per_locale =
      for listing <- store_listings, is_nil(only_locale) or listing.locale == only_locale do
        siblings = for other <- store_listings, other.locale != listing.locale, do: Listings.rules_map(other)
        analyse_listing(ctx, listing, siblings)
      end

    overall = if is_nil(only_locale), do: [analyse_set(ctx, store, store_listings)], else: []
    per_locale ++ overall
  end

  defp analyse_listing(ctx, listing, siblings) do
    context =
      context_hash([
        siblings |> Enum.map(&Listings.content_hash/1) |> Enum.sort(),
        ctx.forbidden_terms,
        ctx.app.primary_locale
      ])

    compute(ctx, listing.store, listing.locale, listing.content_hash, context, fn ->
      Rules.analyze(Listings.rules_map(listing),
        store: listing.store,
        locale: listing.locale,
        siblings: siblings,
        forbidden_terms: ctx.forbidden_terms,
        primary_locale: ctx.app.primary_locale
      )
    end)
  end

  defp analyse_set(ctx, store, store_listings) do
    hash =
      store_listings
      |> Enum.map(&"#{&1.locale}=#{&1.content_hash}")
      |> Enum.sort()
      |> Enum.join(",")
      |> sha()

    context = context_hash([ctx.app.primary_locale, Enum.sort(ctx.review_languages)])

    compute(ctx, store, nil, hash, context, fn ->
      Rules.analyze_set(Enum.map(store_listings, &Listings.rules_map/1),
        store: store,
        primary_locale: ctx.app.primary_locale,
        review_languages: ctx.review_languages
      )
    end)
  end

  # Re-uses the newest stored analysis when listing hash and context are unchanged.
  defp compute(ctx, store, locale, listing_hash, context, analyse_fun) do
    ash = MetriOwl.Tenancy.system_opts(ctx.tenant_id)

    stored = stored_analyses(ash, ctx.app.id, store, locale)
    newest = List.first(stored)

    if newest && not ctx.force && newest.listing_hash == listing_hash && decode(newest.stats_json)["context"] == context do
      to_map(newest)
    else
      result = analyse_fun.()
      stats = Map.put(result.stats, "context", context)

      row =
        AsoAnalysis
        |> Ash.Changeset.for_create(:create, %{
          app_id: ctx.app.id,
          store: store,
          locale: locale,
          listing_hash: listing_hash,
          score: result.score || 0,
          findings_json: Jason.encode!(result.findings),
          stats_json: Jason.encode!(stats)
        })
        |> Ash.create!(ash)

      prune(ash, [row | stored])
      to_map(row)
    end
  end

  defp stored_analyses(ash, app_id, store, nil) do
    AsoAnalysis
    |> Ash.Query.filter(app_id == ^app_id and store == ^store and is_nil(locale))
    |> Ash.Query.sort(created_at: :desc, id: :desc)
    |> Ash.read!(ash)
  end

  defp stored_analyses(ash, app_id, store, locale) do
    AsoAnalysis
    |> Ash.Query.filter(app_id == ^app_id and store == ^store and locale == ^locale)
    |> Ash.Query.sort(created_at: :desc, id: :desc)
    |> Ash.read!(ash)
  end

  # `rows` newest first; everything beyond the newest @keep is deleted
  defp prune(ash, rows) do
    rows
    |> Enum.drop(@keep)
    |> Enum.each(&Ash.destroy!(&1, ash))
  end

  @doc "Newest stored analysis per store and locale (no recomputation); locales without a listing any more are left out."
  @spec latest(Actor.t(), String.t()) :: [analysis()]
  def latest(actor, app_id) do
    case Access.read_opts(actor) do
      nil ->
        []

      opts ->
        present = actor |> Listings.list(app_id) |> MapSet.new(&{&1.store, &1.locale})

        AsoAnalysis
        |> Ash.Query.filter(app_id == ^app_id)
        |> Ash.Query.sort(created_at: :desc, id: :desc)
        |> Ash.read!(opts)
        |> Enum.uniq_by(&{&1.store, &1.locale})
        |> Enum.filter(&(is_nil(&1.locale) or MapSet.member?(present, {&1.store, &1.locale})))
        |> Enum.sort_by(&{&1.store, &1.locale || ""})
        |> Enum.map(&to_map/1)
    end
  rescue
    Ash.Error.Forbidden -> []
  end

  @doc "The analysis of one listing out of `latest/2`, or `nil`."
  @spec latest(Actor.t(), String.t(), String.t(), String.t() | nil) :: analysis() | nil
  def latest(actor, app_id, store, locale) do
    actor |> latest(app_id) |> Enum.find(&(&1.store == store and &1.locale == locale))
  end

  @doc false
  def to_map(%AsoAnalysis{} = row) do
    %{
      id: row.id,
      app_id: row.app_id,
      store: row.store,
      locale: row.locale,
      listing_hash: row.listing_hash,
      score: row.score,
      findings: row.findings_json |> decode_list() |> Enum.map(&Finding.from_json/1),
      stats: row.stats_json |> decode() |> Map.delete("context"),
      created_at: row.created_at
    }
  end

  defp decode(json) do
    case Jason.decode(json || "{}") do
      {:ok, %{} = map} -> map
      _ -> %{}
    end
  end

  defp decode_list(json) do
    case Jason.decode(json || "[]") do
      {:ok, list} when is_list(list) -> list
      _ -> []
    end
  end

  defp context_hash(parts), do: parts |> :erlang.term_to_binary() |> sha()
  defp sha(data), do: :sha256 |> :crypto.hash(data) |> Base.encode16(case: :lower) |> binary_part(0, 32)
end
