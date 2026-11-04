defmodule ReviewRelay.ASO.SuggestionEngine do
  @moduledoc """
  The shared pipeline of AI proposals (`ASO.Suggestions` and `ASO.Localization.suggest/5`): verified facts for the
  prompt, the AI call, lenient parsing, **re-validation of every suggestion with `ASO.Rules`**, storage. **Owner: ASO
  agent (4).**

  ## Trust model

  The model's answer is untrusted text. Each proposed text is
  * cut to a plain string (no markup is interpreted), checked against the store limit in characters or bytes and the
    content rules of `ASO.Rules.validate_field/4` (prohibited claims, price terms, competitor and store names, ALL
    CAPS, emoji, keyword waste, language),
  * checked against the app's **unsupported capabilities** and the **requested features** found in reviews
    (`unsupported_feature_claim`), against the brand name (`brand_missing`, name field) and against the current text
    (`identical_to_current`),
  * stored together with its `checks` (`valid?` is false as soon as there is an error or a warning). Invalid proposals
    stay visible with their violations; they are never hidden and never written to a store.
  """

  require Ash.Query

  alias ReviewRelay.{Actor, Tenancy, UserError}
  alias ReviewRelay.AI.Privacy
  alias ReviewRelay.ASO.{Access, AIClient, AsoSuggestion, KeywordIdeas, Listings, ReviewData, Rules, Text}
  alias ReviewRelay.ASO.Rules.Finding

  @max_text 4500
  @max_rationale 300

  @language_names %{
    "de" => "German",
    "en" => "English",
    "fr" => "French",
    "es" => "Spanish",
    "it" => "Italian",
    "pt" => "Portuguese",
    "nl" => "Dutch"
  }

  @typedoc "Everything the prompt and the validation need about one app, store and locale."
  @type context :: %{
          actor: Actor.t(),
          tenant_id: String.t(),
          app: map(),
          store: String.t(),
          locale: String.t(),
          current: map() | nil,
          expectations: map(),
          ideas: [map()],
          forbidden_terms: [String.t()]
        }

  # ------------------------------------------------------------------------------------------------ context

  @doc "Collects the facts (current listing, capabilities, review vocabulary) for a proposal."
  @spec context(Actor.t(), String.t(), map(), String.t(), String.t(), keyword()) :: context()
  def context(actor, tenant_id, app, store, locale, opts \\ []) do
    %{
      actor: actor,
      tenant_id: tenant_id,
      app: app,
      store: store,
      locale: locale,
      current: Listings.get(actor, app.id, store, locale),
      expectations: ReviewData.expectations(tenant_id, app.id),
      ideas: KeywordIdeas.list(actor, app.id, locale: locale, limit: 60),
      forbidden_terms: Keyword.get(opts, :forbidden_terms, [])
    }
  end

  @doc "Display name of the language of a locale tag for prompts."
  @spec language_name(String.t()) :: String.t()
  def language_name(locale) do
    case Map.get(@language_names, Text.language_of(locale)) do
      nil -> "the language of the locale tag #{locale}"
      name -> name
    end
  end

  # ------------------------------------------------------------------------------------------------ prompt facts

  @doc """
  The fact block of a prompt (plain text, English): app, platform, locale, limits, current listing, capabilities, the
  review vocabulary and the rule findings of the current text. All user-provided text passes `AI.Privacy`.
  """
  @spec facts(context(), [String.t()]) :: String.t()
  def facts(ctx, fields) do
    settings = Privacy.settings(ctx.tenant_id)
    redact = fn text -> if text in [nil, ""], do: text, else: Privacy.redact_with(settings, text).text end

    findings =
      case ctx.current do
        nil ->
          []

        listing ->
          listing
          |> Listings.rules_map()
          |> Rules.analyze(store: ctx.store, locale: ctx.locale)
          |> Map.fetch!(:findings)
      end

    [
      "App: #{redact.(ctx.app.name)}",
      "Platform: #{platform(ctx.store)}",
      "Store: #{ctx.store}",
      "Locale: #{ctx.locale} (#{language_name(ctx.locale)})",
      "Limits: " <> limits_text(ctx.store, fields),
      "Current listing in this locale:\n" <> listing_text(ctx.current, fields, redact),
      capability_block("Capabilities the app really has (verified by the team)", ctx.expectations.expected, redact),
      capability_block("Claims the team states about the store page", ctx.expectations.store_claims, redact),
      capability_block(
        "NOT supported by the app (never mention, imply or promise these)",
        ctx.expectations.unsupported ++ requested_terms(ctx),
        redact
      ),
      vocabulary_block(ctx, redact),
      findings_block(findings, fields)
    ]
    |> Enum.reject(&(&1 in [nil, ""]))
    |> Enum.join("\n\n")
  end

  defp platform("apple"), do: "iOS (App Store)"
  defp platform("google_play"), do: "Android (Google Play)"
  defp platform(other), do: other

  defp limits_text(store, fields) do
    limits = Rules.limits(store)

    Enum.map_join(fields, "; ", fn field ->
      case Map.get(limits, field) do
        %{max: max, unit: unit} -> "#{field} max #{max} #{unit}"
        nil -> "#{field} no limit"
      end
    end)
  end

  defp listing_text(nil, _fields, _redact), do: "(no listing stored for this locale)"

  defp listing_text(listing, fields, redact) do
    Enum.map_join(Rules.fields(listing.store), "\n", fn field ->
      text = Map.get(listing, String.to_existing_atom(field))
      shown = if field in fields, do: text, else: text && String.slice(text, 0, 200)
      "#{field}: #{(shown && redact.(shown)) || "(empty)"}"
    end)
  end

  defp capability_block(_title, [], _redact), do: nil

  defp capability_block(title, items, redact) do
    title <> ":\n" <> Enum.map_join(Enum.take(items, 30), "\n", &("- " <> redact.(&1)))
  end

  defp requested_terms(ctx) do
    for %{category: "requested_feature", status: status, term: term} <- ctx.ideas, status != "dismissed", do: term
  end

  defp vocabulary_block(ctx, redact) do
    terms =
      for %{category: category, status: status, term: term} <- ctx.ideas,
          category != "requested_feature",
          status != "dismissed",
          do: redact.(term)

    if terms == [],
      do: nil,
      else: "Words customers use in reviews (vocabulary only, not claims):\n" <> Enum.join(Enum.take(terms, 20), ", ")
  end

  defp findings_block(findings, fields) do
    lines =
      for %{field: field, severity: severity, message_en: message} <- findings,
          field in fields,
          severity in ["error", "warning"],
          do: "- #{field}: #{message}"

    if lines == [],
      do: nil,
      else: "Problems found in the current text (fix them):\n" <> Enum.join(Enum.take(lines, 10), "\n")
  end

  # ------------------------------------------------------------------------------------------------ run

  @doc """
  Calls the AI (`operation`), parses and validates the answer and stores the proposals. `prompt` is `%{instructions,
  input, max_output_tokens}`. Options: `variants` (per field, default 2, max 3), `kind` (default `"ai"`),
  `audit_event`, `audit_detail`.
  """
  @spec run(context(), [String.t()], String.t(), map(), keyword()) :: {:ok, [map()]} | {:error, UserError.t()}
  def run(ctx, fields, operation, prompt, opts \\ []) do
    variants = opts |> Keyword.get(:variants, 2) |> min(3) |> max(1)

    with true <- AIClient.configured?(ctx.tenant_id) or {:error, not_configured()},
         {:ok, %{text: text} = answer} <- ai_call(ctx, operation, prompt),
         items when items != [] <- parse(text, fields, variants) || {:error, unusable()} do
      suggestions = Enum.map(items, &store(ctx, &1, answer[:model], opts))

      Access.audit(ctx.tenant_id, Keyword.get(opts, :audit_event, "aso.suggestions_generated"),
        entity_type: "app",
        entity_id: ctx.app.id,
        detail:
          Map.merge(
            %{
              store: ctx.store,
              locale: ctx.locale,
              fields: fields,
              count: length(suggestions),
              invalid: Enum.count(suggestions, &(not &1.checks.valid?))
            },
            Keyword.get(opts, :audit_detail, %{})
          ),
        actor: ctx.actor
      )

      {:ok, suggestions}
    else
      [] -> {:error, unusable()}
      {:error, %UserError{} = error} -> {:error, error}
      {:error, _other} -> {:error, unavailable()}
      other -> other
    end
  end

  defp ai_call(ctx, operation, prompt) do
    case AIClient.respond(ctx.tenant_id, operation, prompt, user_id: ctx.actor.user_id, app_id: ctx.app.id) do
      {:ok, %{text: text} = answer} when is_binary(text) -> {:ok, answer}
      {:ok, _} -> {:error, unusable()}
      {:error, %UserError{} = error} -> {:error, error}
      {:error, _} -> {:error, unavailable()}
    end
  end

  defp not_configured do
    UserError.new(
      "Für KI-Vorschläge ist kein KI-Zugang eingerichtet. Bitte unter „KI“ einen Zugang hinterlegen.",
      "No AI access is set up for AI suggestions. Please add one under “AI”."
    )
  end

  defp unusable do
    UserError.new(
      "Die KI-Antwort konnte nicht ausgewertet werden. Bitte erneut versuchen.",
      "The AI answer could not be evaluated. Please try again."
    )
  end

  defp unavailable do
    UserError.new(
      "Die KI ist gerade nicht erreichbar. Bitte später erneut versuchen.",
      "The AI is currently unavailable. Please try again later."
    )
  end

  # ------------------------------------------------------------------------------------------------ parsing

  @doc """
  Items `%{field, text, rationale}` of a model answer: only requested fields, non-empty strings, control characters
  removed, at most `variants` per field, duplicates dropped.
  """
  @spec parse(String.t(), [String.t()], pos_integer()) :: [map()] | nil
  def parse(text, fields, variants) do
    list =
      case AIClient.parse_json(text) do
        {:ok, %{"suggestions" => list}} when is_list(list) -> list
        {:ok, list} when is_list(list) -> list
        _ -> []
      end

    list
    |> Enum.flat_map(&item(&1, fields))
    |> Enum.uniq_by(&{&1.field, Text.fold(&1.text)})
    |> Enum.group_by(& &1.field)
    |> Enum.flat_map(fn {_field, items} -> Enum.take(items, variants) end)
    |> Enum.sort_by(&Enum.find_index(fields, fn field -> field == &1.field end))
  end

  defp item(%{"field" => field, "text" => text} = raw, fields) when is_binary(field) and is_binary(text) do
    text = clean(text)

    if field in fields and text != "" and String.length(text) <= @max_text do
      rationale = raw["rationale"] |> clean_rationale()
      [%{field: field, text: text, rationale: rationale}]
    else
      []
    end
  end

  defp item(_raw, _fields), do: []

  defp clean(text),
    do: text |> String.replace(~r/[\x{0000}-\x{0008}\x{000B}\x{000C}\x{000E}-\x{001F}\x{007F}]/u, "") |> String.trim()

  defp clean_rationale(value) when is_binary(value), do: value |> clean() |> String.slice(0, @max_rationale)
  defp clean_rationale(_), do: nil

  # ------------------------------------------------------------------------------------------------ validation

  @doc """
  The checks of a proposed text (see the moduledoc): `%{valid?, length, bytes, limit, unit, violations}`.
  """
  @spec validate(context(), String.t(), String.t()) :: map()
  def validate(ctx, field, text) do
    limit = ctx.store |> Rules.limits() |> Map.get(field)
    current = current_text(ctx, field)
    context_listing = ctx.current && Listings.rules_map(ctx.current)

    violations =
      Rules.validate_field(ctx.store, field, text,
        locale: ctx.locale,
        context: context_listing || %{},
        forbidden_terms: ctx.forbidden_terms
      ) ++ extra_violations(ctx, field, text, current)

    %{
      valid?: not Enum.any?(violations, &(&1.severity in ["error", "warning"])),
      length: String.length(text),
      bytes: byte_size(text),
      limit: limit && limit.max,
      unit: limit && Atom.to_string(limit.unit),
      violations: violations
    }
  end

  defp current_text(%{current: nil}, _field), do: nil
  defp current_text(%{current: current}, field), do: Map.get(current, String.to_existing_atom(field))

  defp extra_violations(ctx, field, text, current) do
    unsupported_claim(ctx, field, text) ++ brand_missing(ctx, field, text) ++ identical(ctx, field, text, current)
  end

  defp unsupported_claim(ctx, field, text) do
    words = text |> Text.compound_words() |> MapSet.new()

    unsupported =
      Enum.map(ctx.expectations.unsupported, &{&1, "unsupported"}) ++ Enum.map(requested_terms(ctx), &{&1, "requested"})

    hits =
      for {phrase, source} <- unsupported,
          phrase_words = Text.compound_words(phrase),
          phrase_words != [],
          Enum.all?(phrase_words, &word_in?(&1, words)),
          do: {phrase, source}

    if hits == [] do
      []
    else
      terms = Enum.map(hits, &elem(&1, 0))

      [
        Finding.new(
          %{locale: ctx.locale},
          "unsupported_feature_claim",
          "error",
          field,
          {"Der Vorschlag bewirbt eine Funktion, die die App nicht bietet: #{Finding.list(terms)}.",
           "The suggestion promotes a capability the app does not offer: #{Finding.list(terms)}."},
          data: %{"terms" => terms, "sources" => hits |> Enum.map(&elem(&1, 1)) |> Enum.uniq()},
          hint:
            {"Nur belegte Funktionen dürfen im Store-Text stehen.",
             "Only verified capabilities may appear in the store text."}
        )
      ]
    end
  end

  defp word_in?(word, words) do
    stem = String.replace(word, ~r/(?:en|es|e|n|s)\z/u, "")
    MapSet.member?(words, word) or (String.length(stem) >= 4 and Enum.any?(words, &String.starts_with?(&1, stem)))
  end

  defp brand_missing(ctx, "name", text) do
    brand =
      ctx.app.name |> String.split(~r/\s+[-–—:|]\s+|:\s+/u, parts: 2) |> List.first() |> Text.fold() |> String.trim()

    if brand != "" and not String.contains?(Text.fold(text), brand) do
      [
        Finding.new(
          %{locale: ctx.locale},
          "brand_missing",
          "error",
          "name",
          {"Der Markenname „#{brand}“ fehlt im Vorschlag.",
           "The brand name “#{brand}” is missing from the suggestion."},
          data: %{"brand" => brand}
        )
      ]
    else
      []
    end
  end

  defp brand_missing(_ctx, _field, _text), do: []

  defp identical(ctx, field, text, current) do
    if current && Text.fold(current) == Text.fold(text) do
      [
        Finding.new(
          %{locale: ctx.locale},
          "identical_to_current",
          "warning",
          field,
          {"Der Vorschlag ist identisch mit dem aktuellen Text.", "The suggestion is identical to the current text."},
          data: %{}
        )
      ]
    else
      []
    end
  end

  # ------------------------------------------------------------------------------------------------ storage

  defp store(ctx, item, model, opts) do
    ash = Tenancy.system_opts(ctx.tenant_id)
    checks = validate(ctx, item.field, item.text)
    current = current_text(ctx, item.field)
    listing_hash = ctx.current && ctx.current.content_hash

    existing =
      AsoSuggestion
      |> Ash.Query.filter(
        app_id == ^ctx.app.id and store == ^ctx.store and locale == ^ctx.locale and field == ^item.field and
          suggested_text == ^item.text and status == "proposed"
      )
      |> Ash.Query.limit(1)
      |> Ash.read_one!(ash)

    row =
      existing ||
        AsoSuggestion
        |> Ash.Changeset.for_create(:create, %{
          app_id: ctx.app.id,
          store: ctx.store,
          locale: ctx.locale,
          field: item.field,
          kind: Keyword.get(opts, :kind, "ai"),
          current_text: current,
          suggested_text: item.text,
          rationale: item.rationale,
          checks_json: Jason.encode!(checks),
          status: "proposed",
          model: model && String.slice(to_string(model), 0, 80),
          listing_hash: listing_hash,
          requested_by: ctx.actor.user_id
        })
        |> Ash.create!(ash)

    to_map(row)
  end

  @doc false
  def to_map(%AsoSuggestion{} = row) do
    %{
      id: row.id,
      app_id: row.app_id,
      store: row.store,
      locale: row.locale,
      field: row.field,
      kind: row.kind,
      current_text: row.current_text,
      suggested_text: row.suggested_text,
      rationale: row.rationale,
      checks: decode_checks(row.checks_json, row),
      status: row.status,
      model: row.model,
      listing_hash: row.listing_hash,
      requested_by: row.requested_by,
      decided_by: row.decided_by,
      decided_at: row.decided_at,
      created_at: row.created_at
    }
  end

  defp decode_checks(json, row) do
    decoded =
      case Jason.decode(json || "{}") do
        {:ok, %{} = map} -> map
        _ -> %{}
      end

    limit = row.store |> Rules.limits() |> Map.get(row.field)

    %{
      valid?: Map.get(decoded, "valid?", false),
      length: decoded["length"] || String.length(row.suggested_text),
      bytes: decoded["bytes"] || byte_size(row.suggested_text),
      limit: decoded["limit"] || (limit && limit.max),
      unit: decoded["unit"] || (limit && Atom.to_string(limit.unit)),
      violations: decoded |> Map.get("violations", []) |> Enum.map(&Finding.from_json/1)
    }
  end
end
