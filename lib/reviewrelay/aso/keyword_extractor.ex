defmodule ReviewRelay.ASO.KeywordExtractor do
  @moduledoc """
  Rule-based term extraction from review texts (pure, no database, no AI). **Owner: ASO agent (4).** Used by
  `ASO.KeywordIdeas`.

  ## Method (documented so the result can be checked by hand)

  1. Reviews are grouped by language (`review.language`). Per language, each review text is split into sentences and
     words (`ASO.Text`); stop words (`ASO.Language`), generic review words (`@noise`), numbers and words shorter than
     4 characters (bigram parts: 3) are dropped.
  2. Candidates are **unigrams** and **bigrams** (two adjacent content words in one sentence). `mentions` is the
     number of *distinct reviews* that contain the term, so one long review cannot inflate a term. A unigram that is
     almost always part of a bigram (at least 80 % of its mentions) is replaced by the more specific bigram.
     Singular/plural forms of a unigram are merged.
  3. Terms below `min_mentions` (default 3) are dropped. `rating_avg` is the mean star rating of the reviews that
     contain the term. **Rating awareness:** terms from mostly negative reviews (average below 2.5) describe
     problems, not selling points; they are dropped unless they are requested features or existing features.
  4. **Classification** (first match wins):
     * `requested_feature` – the term is in the app's *unsupported capabilities*, or at least half of its mentions
       stand in a sentence with a wish pattern (de: "wünsche", "wäre schön", "fehlt", "vermisse", "bitte hinzufügen",
       "hätte gern" ...; en: "wish", "would love", "would be nice", "missing", "please add", "should have" ...; plus
       fr/es/it/pt/nl equivalents) and the capability is not evidenced as existing;
     * `existing_feature` – the capability is **evidenced**: the term occurs in the store listing text, the release
       notes, or the app's *expected capabilities*. Praise in reviews alone is not evidence;
     * `strength` – at least half of the mentions are praise (rating 4-5 plus a praise word in the sentence) and the
       average rating is at least 4.0, without listing evidence;
     * `use_case` – at least 30 % of the mentions stand in a use-case phrase ("for tracking", "beim Kochen", "to plan",
       "unterwegs" ...);
     * `descriptive` – everything else.
     The unsupported list wins over everything, evidence over wishes: a wish about an existing feature is still an
     existing feature.
  5. `evidence` holds up to 5 review ids (newest reviews first). Review text is never stored; the caller redacts
     personal data from the texts before they get here.

  No search volume, no ranking, no difficulty: only what the reviews contain.
  """

  alias ReviewRelay.ASO.{Language, Text}
  alias ReviewRelay.ASO.Rules.Keywords

  @min_mentions 3
  @limit 50
  @evidence 5

  @noise %{
    "de" =>
      ~w(app apps funktion funktionen problem probleme update updates version versionen leider einfach wirklich schon nutze nutzen
         benutze benutzen gut gute guter gutes super toll schlecht schlechte bitte danke immer wieder gibt geht ging wurde wurden
         habe haben hatte macht machen kann könnte sollte würde mehr viel viele sehr ganz mal bisher jetzt heute gestern seit
         paar sache sachen dinge nutzer user anwendung programm handy smartphone iphone ipad android sterne stern bewertung
         bewertungen entwickler entwickelt dafür dazu damit dabei darum trotzdem eigentlich allerdings vielleicht eher noch),
    "en" =>
      ~w(app apps feature features problem problems update updates version versions really just good great bad nice love like
         please thanks thank always never again have has had does doing make makes made could would should much many very
         lot lots quite still even also since ever phone iphone ipad android stars star review reviews developer developers
         user users thing things use using used work works working worked need needs want wants after before every something
         anything nothing everything because while though overall well best better worst),
    "fr" =>
      ~w(application applications fonction fonctions problème problèmes mise jour version versions vraiment très bien bon bonne
         mauvais merci toujours jamais encore avoir fait faire beaucoup trop depuis téléphone étoiles étoile avis développeur),
    "es" =>
      ~w(aplicación aplicaciones app apps función funciones problema problemas actualización versión versiones realmente muy
         bien bueno buena malo gracias siempre nunca todavía tiene hace hacer mucho demasiado desde teléfono estrellas
         estrella reseña desarrollador),
    "it" =>
      ~w(applicazione applicazioni app funzione funzioni problema problemi aggiornamento versione versioni davvero molto bene
         buono buona male grazie sempre mai ancora fare molto troppo dopo telefono stelle stella recensione sviluppatore),
    "pt" =>
      ~w(aplicativo aplicação app apps função funções problema problemas atualização versão versões realmente muito bom boa
         mau obrigado sempre nunca ainda fazer demais desde telefone estrelas estrela avaliação desenvolvedor),
    "nl" =>
      ~w(app apps functie functies probleem problemen update versie versies echt heel goed goede slecht bedankt altijd nooit
         weer hebben maakt maken veel teveel sinds telefoon sterren ster beoordeling ontwikkelaar)
  }

  # Folded (diacritics removed) regular expressions, matched against one folded sentence.
  @wish %{
    "de" =>
      ~r/\b(?:wunsch\w*|ware (?:\w+ )?(?:schon|toll|super|cool|gut|nett|praktisch|hilfreich|klasse)|fehlt\w*|vermiss\w*|bitte (?:\w+ )?(?:hinzu\w*|erganz\w*|einbau\w*|integrier\w*|erweiter\w*)|hatte (?:ich )?gern\w*|gibt es (?:leider )?(?:kein\w*|nicht)|leider (?:kein\w*|nicht|fehlt)|schade,? dass|wunschen|nicht moglich|wurde mir (?:\w+ )?wunschen)\b/u,
    "en" =>
      ~r/\b(?:wish\w*|would (?:love|like|be (?:nice|great|good|cool|awesome|helpful))|(?:is|are) missing|missing|please (?:add|include|support|make)|should (?:have|support|include)|needs? to (?:have|support|add)|(?:i )?miss(?:ed)?|lacks?|lacking|no way to|can'?t (?:find|do)|hope (?:you|they) (?:add|fix)|feature request|if only|add support|would be a great)\b/u,
    "fr" =>
      ~r/\b(?:il manque|manque|j'?aimerais|il faudrait|ajoutez|ajouter svp|serait (?:bien|genial|super)|souhait\w*|dommage que)\b/u,
    "es" =>
      ~r/\b(?:falta\w*|me gustaria|echo de menos|por favor (?:anad\w*|agreg\w*)|seria (?:bueno|genial|util|ideal)|deberia\w*|ojala)\b/u,
    "it" =>
      ~r/\b(?:manca\w*|vorrei|sarebbe (?:bello|utile|bene|ottimo)|per favore (?:aggiung\w*)|mi manca|desidero)\b/u,
    "pt" =>
      ~r/\b(?:falta\w*|gostaria|seria (?:bom|otimo|util|legal)|por favor (?:adicion\w*)|sinto falta|deveria\w*)\b/u,
    "nl" => ~r/\b(?:mis ik|ontbreekt|zou (?:fijn|handig|mooi|leuk) (?:zijn)?|graag|wens\w*|jammer dat|voeg\w* toe)\b/u
  }

  @praise %{
    "de" =>
      ~r/\b(?:super|toll\w*|top|genial\w*|perfekt\w*|klasse|liebe|begeistert|hervorragend\w*|ausgezeichnet\w*|praktisch\w*|ubersichtlich\w*|zuverlassig\w*|empfehle\w*|einfach|hilfreich\w*|sehr gut|gefallt)\b/u,
    "en" =>
      ~r/\b(?:love\w*|great|awesome|perfect\w*|excellent|amazing|fantastic|helpful|easy|intuitive|reliable|recommend\w*|well done|brilliant|fantastic|handy)\b/u,
    "fr" => ~r/\b(?:genial\w*|super|parfait\w*|excellent\w*|j'?adore|pratique|facile|recommande\w*|top)\b/u,
    "es" => ~r/\b(?:genial|perfect\w*|excelente|me encanta|practic\w*|facil|recomiendo|fantastic\w*)\b/u,
    "it" => ~r/\b(?:ottimo|perfett\w*|fantastic\w*|adoro|comod\w*|facile|consiglio|bellissim\w*)\b/u,
    "pt" => ~r/\b(?:otim\w*|perfeit\w*|excelente|adoro|pratic\w*|facil|recomendo|fantastic\w*)\b/u,
    "nl" => ~r/\b(?:geweldig\w*|perfect\w*|top|fijn\w*|handig\w*|makkelijk\w*|aanrader|super|prima)\b/u
  }

  @use_case %{
    "de" =>
      ~r/\b(?:zum|zur|beim|fur (?:die|den|das|meine\w*|mein|unsere\w*|jeden)|um (?:\w+ ){0,3}zu|unterwegs|im urlaub|taglich|jeden tag|im alltag|auf (?:der|meiner) arbeit|im (?:buro|fitnessstudio|haushalt))\b/u,
    "en" =>
      ~r/\b(?:for (?:my|the|our|tracking|planning|daily|work|school)|to (?:track|plan|manage|keep|log|count|organi[sz]e|monitor|learn|save)|when i|while (?:i|cooking|running|traveling|travelling|commuting)|every day|daily|on the go|at work|at the gym|in the kitchen)\b/u,
    "fr" =>
      ~r/\b(?:pour (?:suivre|gerer|planifier|mon|ma|mes|le|la|les)|au quotidien|tous les jours|en voyage|au travail|en cuisinant)\b/u,
    "es" =>
      ~r/\b(?:para (?:seguir|gestionar|planificar|mi|mis|el|la|los)|a diario|todos los dias|de viaje|en el trabajo|al cocinar)\b/u,
    "it" =>
      ~r/\b(?:per (?:seguire|gestire|pianificare|il mio|la mia|i miei)|ogni giorno|in viaggio|al lavoro|mentre cucino)\b/u,
    "pt" =>
      ~r/\b(?:para (?:acompanhar|gerenciar|planejar|meu|minha|meus)|todos os dias|em viagem|no trabalho|enquanto cozinho)\b/u,
    "nl" => ~r/\b(?:om (?:\w+ ){0,3}te|voor (?:mijn|het|de)|elke dag|onderweg|op het werk|tijdens het koken)\b/u
  }

  @type review :: %{id: String.t(), rating: integer() | nil, language: String.t() | nil, text: String.t()}

  @type idea :: %{
          language: String.t(),
          term: String.t(),
          category: String.t(),
          mentions: pos_integer(),
          rating_avg: float() | nil,
          evidence: [String.t()],
          signals: %{wish: non_neg_integer(), praise: non_neg_integer(), use_case: non_neg_integer()}
        }

  @typedoc """
  Options: `min_mentions` (default #{@min_mentions}), `limit` per language (default #{@limit}), `listing_texts` (store listing
  texts), `release_notes`, `expected` / `unsupported` (capability phrases of `AppMetadataExpectation`), `default_language`
  (used for reviews without a language).
  """
  @type opts :: keyword()

  @doc "Languages the extractor has stop words and patterns for."
  @spec languages() :: [String.t()]
  def languages, do: Map.keys(@noise) |> Enum.sort()

  @doc "Extracts ideas from `reviews` (see the moduledoc). Sorted by language, then mentions descending, then term."
  @spec extract([review()], opts()) :: [idea()]
  def extract(reviews, opts \\ []) do
    default = Keyword.get(opts, :default_language, "en")

    reviews
    |> Enum.map(&Map.put(&1, :language, resolve_language(&1, default)))
    |> Enum.group_by(& &1.language)
    |> Enum.sort_by(&elem(&1, 0))
    |> Enum.flat_map(fn {language, language_reviews} -> extract_language(language, language_reviews, opts) end)
  end

  defp resolve_language(%{language: language, text: text}, default) do
    candidate = if language in languages(), do: language, else: Language.detect_code(text)
    if candidate in languages(), do: candidate, else: default
  end

  # ------------------------------------------------------------------------------------------------ one language

  defp extract_language(language, reviews, opts) do
    min = Keyword.get(opts, :min_mentions, @min_mentions)
    # input order (newest first) of the reviews, so the evidence keeps it after collecting and merging
    order = reviews |> Enum.with_index() |> Map.new(fn {review, index} -> {review.id, index} end)
    context = Map.put(context(language, opts), :order, order)

    reviews
    |> collect(language)
    |> merge_plurals(language)
    |> drop_covered_unigrams()
    |> Enum.filter(fn {_term, data} -> length(data.reviews) >= min end)
    |> Enum.map(fn {term, data} -> build(language, term, data, context) end)
    |> Enum.reject(&drop_complaint?/1)
    |> Enum.sort_by(&{-&1.mentions, &1.term})
    |> Enum.take(Keyword.get(opts, :limit, @limit))
  end

  # term => %{reviews: [{id, rating}], wish: n, praise: n, use_case: n, forms: %{}}
  defp collect(reviews, language) do
    stop = Language.stopwords(language)
    noise = noise_set(language)

    Enum.reduce(reviews, %{}, fn review, acc ->
      review.text
      |> scrub()
      |> Text.sentences()
      |> Enum.flat_map(&sentence_terms(&1, review.rating, language, stop, noise))
      |> Enum.reduce(%{}, fn {term, flags}, per_review ->
        Map.update(per_review, term, flags, &Map.merge(&1, flags, fn _k, a, b -> a or b end))
      end)
      |> Enum.reduce(acc, fn {term, flags}, acc -> add(acc, term, review, flags) end)
    end)
  end

  # e-mail addresses, links and long digit sequences never become terms, whatever the privacy settings say
  defp scrub(text) do
    text
    |> String.replace(~r{\S+@\S+}u, " ")
    |> String.replace(~r{(?:https?://|www\.)\S+}iu, " ")
    |> String.replace(~r/\+?\d[\d\s().\/-]{5,}\d/u, " ")
  end

  defp add(acc, {key, surface}, review, flags) do
    entry =
      Map.get(acc, key, %{reviews: [], wish: 0, praise: 0, use_case: 0, forms: %{}})

    entry = %{
      entry
      | reviews: [{review.id, review.rating} | entry.reviews],
        wish: entry.wish + bool(flags.wish),
        praise: entry.praise + bool(flags.praise),
        use_case: entry.use_case + bool(flags.use_case),
        forms: Map.update(entry.forms, surface, 1, &(&1 + 1))
    }

    Map.put(acc, key, entry)
  end

  defp bool(true), do: 1
  defp bool(_), do: 0

  defp sentence_terms(sentence, rating, language, stop, noise) do
    folded = Text.fold(sentence)

    flags = %{
      wish: Regex.match?(Map.fetch!(@wish, language), folded),
      praise: (rating || 0) >= 4 and Regex.match?(Map.fetch!(@praise, language), folded),
      use_case: Regex.match?(Map.fetch!(@use_case, language), folded)
    }

    tokens =
      sentence
      |> String.replace(~r/[-–—_]+/u, " ")
      |> Text.words()
      |> Enum.map(&clean_token/1)
      |> Enum.map(&content_token(&1, stop, noise))

    unigrams = for token when is_binary(token) <- tokens, String.length(token) >= 4, do: {Text.fold(token), token}

    bigrams =
      tokens
      |> Enum.chunk_every(2, 1, :discard)
      |> Enum.flat_map(fn
        [a, b] when is_binary(a) and is_binary(b) -> [{Text.fold(a) <> " " <> Text.fold(b), a <> " " <> b}]
        _ -> []
      end)

    (unigrams ++ bigrams)
    |> Enum.uniq_by(&elem(&1, 0))
    |> Enum.map(fn term -> {term, flags} end)
  end

  defp clean_token(token), do: token |> String.trim("-") |> String.trim("'") |> String.trim("’")

  defp content_token(token, stop, noise) do
    cond do
      String.length(token) < 3 -> nil
      Regex.match?(~r/[\d@_]/u, token) -> nil
      MapSet.member?(stop, token) -> nil
      MapSet.member?(noise, token) -> nil
      true -> token
    end
  end

  defp noise_set(language), do: @noise |> Map.fetch!(language) |> MapSet.new()

  # ------------------------------------------------------------------------------------------------ merging

  # singular/plural unigrams are merged into the more frequent form
  defp merge_plurals(terms, language) do
    unigrams = for {key, data} <- terms, not String.contains?(key, " "), do: {key, data}

    merges =
      for {a, da} <- unigrams, {b, db} <- unigrams, a < b, Keywords.plural_pair?(a, b, language) do
        if length(da.reviews) >= length(db.reviews), do: {b, a}, else: {a, b}
      end
      |> Map.new()

    Enum.reduce(merges, terms, fn {from, into}, acc ->
      case {Map.pop(acc, from), Map.get(acc, into)} do
        {{nil, _}, _} -> acc
        {_, nil} -> acc
        {{source, rest}, target} -> Map.put(rest, into, combine(target, source))
      end
    end)
  end

  defp combine(a, b) do
    %{
      reviews: Enum.uniq_by(a.reviews ++ b.reviews, &elem(&1, 0)),
      wish: a.wish + b.wish,
      praise: a.praise + b.praise,
      use_case: a.use_case + b.use_case,
      forms: Map.merge(a.forms, b.forms, fn _k, x, y -> x + y end)
    }
  end

  # unigram almost always inside one bigram: keep the bigram only
  defp drop_covered_unigrams(terms) do
    bigrams = for {key, data} <- terms, String.contains?(key, " "), do: {key, MapSet.new(data.reviews, &elem(&1, 0))}

    Map.reject(terms, fn {key, data} ->
      if String.contains?(key, " ") do
        false
      else
        ids = MapSet.new(data.reviews, &elem(&1, 0))

        Enum.any?(bigrams, fn {bigram, bigram_ids} ->
          key in String.split(bigram, " ") and
            MapSet.size(MapSet.intersection(ids, bigram_ids)) >= 0.8 * MapSet.size(ids)
        end)
      end
    end)
  end

  # ------------------------------------------------------------------------------------------------ classification

  defp context(language, opts) do
    texts = Keyword.get(opts, :listing_texts, []) ++ Keyword.get(opts, :release_notes, [])

    folded_texts =
      texts
      |> Enum.map(&String.replace(&1, ~r/[-–—_]+/u, " "))
      |> Enum.map(&Text.folded_words/1)
      |> Enum.map(&Enum.join(&1, " "))

    %{
      language: language,
      evidence_text: " " <> Enum.join(folded_texts, " . ") <> " ",
      expected: Enum.map(Keyword.get(opts, :expected, []), &phrase_words/1),
      unsupported: Enum.map(Keyword.get(opts, :unsupported, []), &phrase_words/1)
    }
  end

  defp phrase_words(phrase), do: phrase |> Text.compound_words() |> MapSet.new()

  defp build(language, term_key, data, context) do
    mentions = length(data.reviews)
    ratings = for {_id, rating} <- data.reviews, is_integer(rating), do: rating
    average = if ratings == [], do: nil, else: Float.round(Enum.sum(ratings) / length(ratings), 2)
    words = String.split(term_key, " ")
    surface = data.forms |> Enum.max_by(fn {form, count} -> {count, form} end) |> elem(0)

    category =
      categorize(
        words,
        %{mentions: mentions, wish: data.wish, praise: data.praise, use_case: data.use_case, average: average},
        context
      )

    %{
      language: language,
      term: surface,
      category: category,
      mentions: mentions,
      rating_avg: average,
      evidence:
        data.reviews
        |> Enum.map(&elem(&1, 0))
        |> Enum.sort_by(&Map.get(context.order, &1, 0))
        |> Enum.take(@evidence),
      signals: %{wish: data.wish, praise: data.praise, use_case: data.use_case}
    }
  end

  defp categorize(words, stats, context) do
    cond do
      covered_by_phrase?(words, context.unsupported) -> "requested_feature"
      evidenced?(words, context) -> "existing_feature"
      stats.wish * 2 >= stats.mentions -> "requested_feature"
      stats.praise * 2 >= stats.mentions and (stats.average || 0) >= 4.0 -> "strength"
      stats.use_case * 10 >= stats.mentions * 3 -> "use_case"
      true -> "descriptive"
    end
  end

  defp covered_by_phrase?(words, phrases),
    do: Enum.any?(phrases, fn phrase -> Enum.all?(words, &variant_in?(&1, phrase)) end)

  defp evidenced?(words, context) do
    covered_by_phrase?(words, context.expected) or in_text?(words, context)
  end

  # unigram: the word (or a plural/singular form) stands in the listing/notes text; bigram: the two words are adjacent
  defp in_text?([word], context), do: Enum.any?(variants(word), &String.contains?(context.evidence_text, " #{&1} "))

  defp in_text?([a, b], context) do
    for va <- variants(a), vb <- variants(b), reduce: false do
      found -> found or String.contains?(context.evidence_text, " #{va} #{vb} ")
    end
  end

  defp in_text?(_words, _context), do: false

  defp variant_in?(word, set), do: Enum.any?(variants(word), &MapSet.member?(set, &1))

  defp variants(word) do
    stem = word |> String.replace(~r/(?:en|es|e|n|s)\z/u, "")

    Enum.uniq(
      [word, stem, stem <> "s", stem <> "e", stem <> "en", stem <> "n", stem <> "es"]
      |> Enum.filter(&(String.length(&1) >= 3))
    )
  end

  # rating awareness: complaint topics are not selling points
  defp drop_complaint?(%{category: category, rating_avg: average})
       when category in ["strength", "use_case", "descriptive"],
       do: is_float(average) and average < 2.5

  defp drop_complaint?(_idea), do: false
end
