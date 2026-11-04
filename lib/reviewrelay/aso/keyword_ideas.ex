defmodule ReviewRelay.ASO.KeywordIdeas do
  @moduledoc """
  Keyword *ideas* mined from the app's own reviews (`AsoKeywordIdea`). **Owner: ASO agent (4). Consumer: UI agent
  (tab "Keywords").**

  ## Honesty rules

  * An idea is a term customers use in reviews, with `mentions` (distinct reviews) and `rating_avg`. There are **no
    search volumes, no rankings, no difficulty scores** – nothing the data does not contain. The UI labels every idea
    *Vorschlag* (suggestion).
  * Rule-based extraction per review language (`ASO.KeywordExtractor`: n-grams, stop words for de/en/fr/es/it/pt/nl,
    minimum mentions, rating-aware); `category`: `"existing_feature"` (the capability is **evidenced** in the listing
    text, the release notes or the app's expected capabilities), `"use_case"`, `"strength"`, `"descriptive"`,
    `"requested_feature"` (wish patterns such as "wish", "missing", "please add", "wünsche", "fehlt", or listed as
    unsupported capability). Requested features must not be promoted in a listing (they are not offered): the UI says so.
  * `evidence` holds up to 5 review ids; no review text is stored. Review text passes the existing privacy redaction
    (`AI.Privacy`) before extraction, so e-mail addresses, phone numbers and ids never become terms.
  * `locale` of an idea is the review **language** (`"de"`), because ideas come from reviews, not from store locales.

  ## Functions

  * `generate/3` (`opts`: `locale` (language or locale tag), `min_mentions` (default 3), `limit` per language (default
    50)) – recomputes ideas, keeps the status of ideas already decided (unique `[app_id, locale, term]`), removes
    stale undecided ideas. Needs editor rights, audited (`aso.keywords_generated`, counts only).
  * `list/3` (`opts`: `locale`, `category`, `status`, `limit`) – stored ideas, most mentions first.
  * `set_status/3` – `"suggested" | "accepted" | "dismissed"`; "accepted" means "I will use it manually".
  * `group_terms/3` – optional AI grouping of the *stored* terms (operation `aso_keywords`), bounded by those terms.
  """

  require Ash.Query

  alias ReviewRelay.{Actor, Tenancy, UserError}
  alias ReviewRelay.AI.Privacy
  alias ReviewRelay.ASO.{Access, AIClient, AsoKeywordIdea, KeywordExtractor, Listings, ReviewData, Text}

  @type idea :: %{
          id: String.t(),
          app_id: String.t(),
          locale: String.t(),
          term: String.t(),
          category: String.t(),
          mentions: pos_integer(),
          rating_avg: float() | nil,
          evidence: [String.t()],
          status: String.t(),
          generated_at: DateTime.t()
        }

  @type opts :: [
          locale: String.t(),
          category: String.t(),
          status: String.t(),
          min_mentions: pos_integer(),
          limit: pos_integer()
        ]

  @statuses ["suggested", "accepted", "dismissed"]

  @doc "Generates and stores ideas (see the moduledoc)."
  @spec generate(Actor.t(), String.t(), opts()) :: {:ok, [idea()]} | {:error, UserError.t()}
  def generate(actor, app_id, opts \\ []) do
    with {:ok, app} <- Access.fetch_app_for_edit(actor, app_id),
         {:ok, tenant_id} <- tenant(actor) do
      ideas = extract(actor, tenant_id, app, opts)
      languages = ideas |> Enum.map(& &1.language) |> Enum.uniq()
      store(tenant_id, app.id, ideas, opts)

      Access.audit(tenant_id, "aso.keywords_generated",
        entity_type: "app",
        entity_id: app.id,
        detail: %{ideas: length(ideas), languages: languages},
        actor: actor
      )

      {:ok, list(actor, app.id, Keyword.take(opts, [:locale, :limit]))}
    end
  end

  defp tenant(actor) do
    case Access.tenant_id(actor) do
      {:ok, id} -> {:ok, id}
      :error -> Access.forbidden()
    end
  end

  defp extract(actor, tenant_id, app, opts) do
    settings = Privacy.settings(tenant_id)

    reviews =
      tenant_id
      |> ReviewData.reviews(app.id)
      |> Enum.map(&%{&1 | text: Privacy.redact_with(settings, &1.text).text})

    listing_texts =
      actor
      |> Listings.list(app.id)
      |> Enum.flat_map(fn listing ->
        Enum.map(
          Listings.content_fields() -- ["marketing_url", "support_url"],
          &Map.get(listing, String.to_existing_atom(&1))
        )
      end)
      |> Enum.reject(&is_nil/1)

    expectations = ReviewData.expectations(tenant_id, app.id)

    ideas =
      KeywordExtractor.extract(reviews,
        min_mentions: Keyword.get(opts, :min_mentions, 3),
        limit: Keyword.get(opts, :limit, 50),
        listing_texts: listing_texts,
        release_notes: ReviewData.release_notes(tenant_id, app.id),
        expected: expectations.expected,
        unsupported: expectations.unsupported,
        default_language: Text.language_of(app.primary_locale) || "en"
      )

    case Keyword.get(opts, :locale) do
      nil -> ideas
      locale -> Enum.filter(ideas, &(&1.language == Text.language_of(locale)))
    end
  end

  defp store(tenant_id, app_id, ideas, opts) do
    ash = Tenancy.system_opts(tenant_id)
    now = DateTime.utc_now()
    scope = Keyword.get(opts, :locale) && Text.language_of(Keyword.get(opts, :locale))

    inputs =
      Enum.map(ideas, fn idea ->
        %{
          app_id: app_id,
          locale: idea.language,
          term: idea.term,
          category: idea.category,
          mentions: idea.mentions,
          rating_avg: idea.rating_avg,
          evidence_json: Jason.encode!(idea.evidence),
          generated_at: now
        }
      end)

    if inputs != [] do
      %Ash.BulkResult{status: :success} =
        Ash.bulk_create(inputs, AsoKeywordIdea, :upsert, Keyword.merge(ash, return_errors?: true, stop_on_error?: true))
    end

    # undecided ideas that the new run did not produce any more are removed
    keep = MapSet.new(ideas, &{&1.language, &1.term})

    AsoKeywordIdea
    |> Ash.Query.filter(app_id == ^app_id and status == "suggested")
    |> Ash.read!(ash)
    |> Enum.filter(&(is_nil(scope) or &1.locale == scope))
    |> Enum.reject(&MapSet.member?(keep, {&1.locale, &1.term}))
    |> Enum.each(&Ash.destroy!(&1, ash))
  end

  @doc "Stored ideas (see the moduledoc). Empty for inaccessible apps."
  @spec list(Actor.t(), String.t(), opts()) :: [idea()]
  def list(actor, app_id, opts \\ []) do
    case Access.read_opts(actor) do
      nil ->
        []

      ash ->
        AsoKeywordIdea
        |> Ash.Query.filter(app_id == ^app_id)
        |> Ash.read!(ash)
        |> Enum.map(&to_map/1)
        |> filter(opts)
        |> Enum.sort_by(&{-&1.mentions, &1.term})
        |> Enum.take(Keyword.get(opts, :limit, 200))
    end
  rescue
    Ash.Error.Forbidden -> []
  end

  defp filter(ideas, opts) do
    ideas
    |> filter_by(opts[:locale], fn idea, locale -> Text.language_of(idea.locale) == Text.language_of(locale) end)
    |> filter_by(opts[:category], &(&1.category == &2))
    |> filter_by(opts[:status], &(&1.status == &2))
  end

  defp filter_by(ideas, nil, _fun), do: ideas
  defp filter_by(ideas, value, fun), do: Enum.filter(ideas, &fun.(&1, value))

  @doc ~S|Sets the status of an idea (`"suggested"`, `"accepted"`, `"dismissed"`); editors and admins with access to the app.|
  @spec set_status(Actor.t(), String.t(), String.t()) :: {:ok, idea()} | {:error, UserError.t()}
  def set_status(actor, id, status) when status in @statuses do
    with {:ok, ash} <- ash_opts(actor),
         {:ok, %AsoKeywordIdea{} = idea} <- fetch(id, ash),
         {:ok, tenant_id} <- tenant(actor),
         :ok <- Access.require_editor(actor) do
      case idea |> Ash.Changeset.for_update(:set_status, %{status: status}) |> Ash.update(ash) do
        {:ok, updated} ->
          Access.audit(tenant_id, "aso.keyword_status_set",
            entity_type: "aso_keyword_idea",
            entity_id: updated.id,
            detail: %{status: status},
            actor: actor
          )

          {:ok, to_map(updated)}

        {:error, _} ->
          Access.forbidden()
      end
    end
  end

  def set_status(_actor, _id, _status),
    do: {:error, UserError.new("Ungültiger Status.", "Invalid status.")}

  defp ash_opts(actor) do
    case Access.read_opts(actor) do
      nil -> Access.forbidden()
      ash -> {:ok, ash}
    end
  end

  defp fetch(id, ash) when is_binary(id) do
    case Ash.get(AsoKeywordIdea, id, Keyword.put(ash, :not_found_error?, false)) do
      {:ok, %AsoKeywordIdea{} = idea} -> {:ok, idea}
      _ -> {:error, UserError.new("Eintrag nicht gefunden", "Record not found")}
    end
  end

  defp fetch(_id, _ash), do: {:error, UserError.new("Eintrag nicht gefunden", "Record not found")}

  @doc false
  def to_map(%AsoKeywordIdea{} = row) do
    %{
      id: row.id,
      app_id: row.app_id,
      locale: row.locale,
      term: row.term,
      category: row.category,
      mentions: row.mentions,
      rating_avg: row.rating_avg && Decimal.to_float(row.rating_avg),
      evidence: decode_list(row.evidence_json),
      status: row.status,
      generated_at: row.generated_at
    }
  end

  defp decode_list(json) do
    case Jason.decode(json || "[]") do
      {:ok, list} when is_list(list) -> Enum.filter(list, &is_binary/1)
      _ -> []
    end
  end

  # ------------------------------------------------------------------------------------------------ optional AI grouping

  @doc """
  Groups the stored terms of one language into labelled themes with AI (operation `aso_keywords`). The model sees only
  the terms and their categories – no review text – and every returned term is checked against the stored ones;
  invented terms are dropped. Nothing is stored. Returns `{:ok, [%{label, terms}]}`.
  """
  @spec group_terms(Actor.t(), String.t(), keyword()) ::
          {:ok, [%{label: String.t(), terms: [String.t()]}]} | {:error, UserError.t()}
  def group_terms(actor, app_id, opts \\ []) do
    with {:ok, app} <- Access.fetch_app_for_edit(actor, app_id),
         {:ok, tenant_id} <- tenant(actor),
         ideas = list(actor, app.id, Keyword.take(opts, [:locale])),
         true <-
           ideas != [] or
             {:error, UserError.new("Es gibt noch keine Keyword-Ideen.", "There are no keyword ideas yet.")},
         true <- AIClient.configured?(tenant_id) or {:error, not_configured()},
         {:ok, %{text: text}} <-
           AIClient.respond(tenant_id, "aso_keywords", prompt(ideas), user_id: actor.user_id, app_id: app.id) do
      allowed = MapSet.new(ideas, & &1.term)

      groups =
        case AIClient.parse_json(text) do
          {:ok, %{"groups" => groups}} when is_list(groups) -> groups
          _ -> []
        end

      {:ok, sanitize_groups(groups, allowed)}
    end
  end

  defp prompt(ideas) do
    list = Enum.map_join(ideas, "\n", &"#{&1.term} (#{&1.category}, #{&1.mentions} mentions)")

    %{
      instructions:
        "You group keyword ideas taken from app reviews into at most 6 short themes. Use ONLY the terms given; never add terms, " <>
          "volumes, rankings or claims. Answer with JSON only: {\"groups\":[{\"label\":\"...\",\"terms\":[\"...\"]}]}.",
      input: "Terms:\n" <> list,
      max_output_tokens: 600
    }
  end

  defp sanitize_groups(groups, allowed) do
    groups
    |> Enum.flat_map(fn
      %{"label" => label, "terms" => terms} when is_binary(label) and is_list(terms) ->
        terms = terms |> Enum.filter(&(is_binary(&1) and MapSet.member?(allowed, &1))) |> Enum.uniq()
        if terms == [], do: [], else: [%{label: String.slice(String.trim(label), 0, 60), terms: terms}]

      _ ->
        []
    end)
    |> Enum.take(6)
  end

  defp not_configured do
    UserError.new(
      "Für die KI-Gruppierung ist kein KI-Zugang eingerichtet.",
      "No AI access is set up for the AI grouping."
    )
  end
end
