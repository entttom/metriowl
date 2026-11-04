defmodule ReviewRelay.ASO.Rules.Copy do
  @moduledoc """
  Copy-quality checks of listing texts: title stuffing and repetition, subtitle repeating the title, ALL CAPS, emoji,
  special characters, URLs, description structure, sentence length, readability, term repetition, language
  mismatch and identical text across locales. **Owner: ASO agent (4).** Pure, no AI.

  Thresholds are heuristics for advice; the findings carry the numbers (`data`) so a human can judge them.
  """

  alias ReviewRelay.ASO.{Language, Text}
  alias ReviewRelay.ASO.Rules.Finding

  @style_fields ~w(name subtitle short_description promotional_text)
  @emoji_fields ~w(name subtitle short_description keywords)
  @url_fields ~w(name subtitle short_description keywords promotional_text description whats_new)
  @language_fields ~w(subtitle short_description promotional_text description whats_new)
  @identical_fields ~w(subtitle keywords short_description promotional_text description whats_new)

  # {average words per sentence above which the text is flagged, sentence length counted as "long"}
  @sentence_limits %{"de" => {20, 28}, "en" => {18, 26}}
  @default_sentence_limit {20, 28}

  @allowed_punctuation ~r/[^\p{L}\p{N}\p{M}\s\-–—:&'’.,+!?\/()@]/u
  @repeated_special ~r/([^\p{L}\p{N}\s])\1+/u

  # ------------------------------------------------------------------------------------------------ title

  @doc "Name checks: stuffing and repeated terms."
  @spec title(map()) :: [Finding.t()]
  def title(%{listing: %{name: name}} = ctx) when is_binary(name) and name != "" do
    Enum.reject([stuffing(ctx, name), repeated_term(ctx, name)], &is_nil/1)
  end

  def title(_ctx), do: []

  defp stuffing(ctx, name) do
    separators = Regex.scan(~r/[,|\/•·]/u, name) |> length()
    dashes = Regex.scan(~r/\s[-–—]\s/u, name) |> length()
    words = length(Text.words(name))

    if separators >= 2 or dashes >= 2 or words >= 6 do
      Finding.new(
        ctx,
        "title_stuffing",
        "warning",
        "name",
        {"Der Name wirkt wie eine Keyword-Liste (#{words} Wörter, #{separators + dashes} Trennzeichen).",
         "The name reads like a keyword list (#{words} words, #{separators + dashes} separators)."},
        data: %{"words" => words, "separators" => separators + dashes},
        hint:
          {"Ein kurzer, markanter Name ist besser; Suchbegriffe gehören in Untertitel und Keyword-Feld.",
           "A short, distinctive name works better; put search terms into the subtitle and the keyword field."}
      )
    end
  end

  defp repeated_term(ctx, name) do
    repeated =
      name
      |> Text.folded_words()
      |> Enum.reject(&(String.length(&1) < 3 or Language.any_stopword?(&1)))
      |> Enum.frequencies()
      |> Enum.filter(fn {_word, count} -> count > 1 end)
      |> Enum.map(&elem(&1, 0))
      |> Enum.sort()

    if repeated != [] do
      Finding.new(
        ctx,
        "title_repeated_term",
        "warning",
        "name",
        {"Der Name wiederholt Begriffe: #{Finding.list(repeated)}.",
         "The name repeats terms: #{Finding.list(repeated)}."},
        data: %{"terms" => repeated}
      )
    end
  end

  @doc "Apple: the subtitle repeats the name; Google Play: the short description repeats the name."
  @spec repeats_title(map()) :: [Finding.t()]
  def repeats_title(%{store: "apple", listing: %{name: name, subtitle: subtitle}} = ctx)
      when is_binary(name) and name != "" and is_binary(subtitle) and subtitle != "" do
    repeated_share = share_in(subtitle, name)

    if repeated_share >= 0.6 do
      [
        Finding.new(
          ctx,
          "subtitle_repeats_title",
          "warning",
          "subtitle",
          {"Der Untertitel wiederholt den App-Namen (#{percent(repeated_share)} der Wörter).",
           "The subtitle repeats the app name (#{percent(repeated_share)} of its words)."},
          data: %{"share" => Float.round(repeated_share, 2)},
          hint:
            {"Der Name ist bereits indexiert; nutze den Untertitel für zusätzliche Begriffe und den Nutzen.",
             "The name is already indexed; use the subtitle for additional terms and the benefit."}
        )
      ]
    else
      []
    end
  end

  def repeats_title(%{store: "google_play", listing: %{name: name, short_description: short}} = ctx)
      when is_binary(name) and name != "" and is_binary(short) and short != "" do
    if Text.fold(short) == Text.fold(name) do
      [
        Finding.new(
          ctx,
          "short_description_repeats_title",
          "warning",
          "short_description",
          {"Die Kurzbeschreibung ist identisch mit dem Titel.", "The short description is identical to the title."},
          data: %{}
        )
      ]
    else
      []
    end
  end

  def repeats_title(_ctx), do: []

  # Share of the (content) words of `text` that also occur in `reference`.
  defp share_in(text, reference) do
    reference_words = reference |> Text.folded_words() |> MapSet.new()

    words =
      text |> Text.folded_words() |> Enum.reject(&Language.any_stopword?/1)

    if words == [], do: 0.0, else: Enum.count(words, &MapSet.member?(reference_words, &1)) / length(words)
  end

  defp percent(share), do: "#{round(share * 100)} %"

  # ------------------------------------------------------------------------------------------------ style per field

  @doc "ALL CAPS, emoji, special characters and URL checks of one field."
  @spec style(map(), String.t(), String.t() | nil) :: [Finding.t()]
  def style(_ctx, _field, nil), do: []
  def style(_ctx, _field, ""), do: []

  def style(ctx, field, text) do
    Enum.reject(
      [
        all_caps(ctx, field, text),
        emoji(ctx, field, text),
        special_characters(ctx, field, text),
        url(ctx, field, text)
      ],
      &is_nil/1
    )
  end

  defp all_caps(ctx, field, text) do
    caps_words =
      ~r/\b\p{Lu}{4,}\b/u |> Regex.scan(text) |> Enum.map(&hd/1) |> Enum.uniq()

    words = length(Text.words(text))
    share = Text.upper_share(text)

    flagged? =
      cond do
        field in @style_fields -> (share != nil and share == 1.0 and letters(text) >= 5) or length(caps_words) >= 2
        field in ["description", "whats_new"] -> length(caps_words) >= 3 and length(caps_words) / max(words, 1) >= 0.03
        true -> false
      end

    if flagged? do
      Finding.new(
        ctx,
        "all_caps",
        "warning",
        field,
        {"Der Text enthält Großbuchstaben-Wörter: #{Finding.list(caps_words)}.",
         "The text contains ALL CAPS words: #{Finding.list(caps_words)}."},
        data: %{"words" => Enum.take(caps_words, 10)},
        hint:
          {"Durchgehende Großschreibung wirkt aufdringlich und kann von den Stores beanstandet werden.",
           "Continuous capitals look pushy and can be rejected by the stores."}
      )
    end
  end

  defp letters(text), do: Regex.scan(~r/\p{L}/u, text) |> length()

  defp emoji(ctx, field, text) when field in @emoji_fields do
    if Text.emoji?(text) do
      Finding.new(
        ctx,
        "emoji",
        if(ctx.store == "google_play" and field == "name", do: "error", else: "warning"),
        field,
        {"Das Feld enthält Emojis: #{Enum.join(Text.emojis(text), " ")}",
         "The field contains emoji: #{Enum.join(Text.emojis(text), " ")}"},
        data: %{"emojis" => Text.emojis(text)},
        hint:
          {"Emojis in Name, Untertitel und Keywords werden von den Stores nicht empfohlen oder abgelehnt.",
           "Emoji in the name, subtitle and keywords are discouraged or rejected by the stores."}
      )
    end
  end

  defp emoji(_ctx, _field, _text), do: nil

  defp special_characters(ctx, field, text) when field in ["name", "subtitle", "short_description"] do
    cleaned =
      Regex.replace(
        ~r/[\x{1F000}-\x{1FAFF}\x{2600}-\x{27BF}\x{2B00}-\x{2BFF}\x{FE0F}\x{200D}\x{231A}-\x{23FF}]/u,
        text,
        ""
      )

    odd = @allowed_punctuation |> Regex.scan(cleaned) |> Enum.map(&hd/1) |> Enum.uniq()
    repeated = @repeated_special |> Regex.scan(cleaned) |> Enum.map(&hd/1) |> Enum.uniq()
    chars = Enum.uniq(odd ++ repeated)

    if chars != [] do
      Finding.new(
        ctx,
        "special_characters",
        "warning",
        field,
        {"Das Feld enthält Sonderzeichen oder wiederholte Zeichen: #{Finding.list(chars)}.",
         "The field contains special or repeated characters: #{Finding.list(chars)}."},
        data: %{"characters" => Enum.take(chars, 10)}
      )
    end
  end

  defp special_characters(_ctx, _field, _text), do: nil

  defp url(ctx, field, text) when field in @url_fields do
    case Text.urls(text) do
      [] ->
        nil

      urls ->
        Finding.new(
          ctx,
          "url_in_text",
          if(field in ["description", "whats_new", "promotional_text"], do: "info", else: "warning"),
          field,
          {"Das Feld enthält #{length(urls)} Link(s).", "The field contains #{length(urls)} link(s)."},
          data: %{"count" => length(urls)},
          hint:
            {"Links in Beschreibungen sind im Store meist nicht anklickbar; Support- und Marketing-URL haben eigene Felder.",
             "Links in descriptions are usually not clickable in the store; support and marketing URLs have their own fields."}
        )
    end
  end

  defp url(_ctx, _field, _text), do: nil

  # ------------------------------------------------------------------------------------------------ description

  @doc "Description structure and readability (the long text of both stores)."
  @spec description(map()) :: [Finding.t()]
  def description(%{listing: %{description: text}} = ctx) when is_binary(text) and text != "" do
    stats = description_stats(text, ctx.lang)

    findings =
      Enum.reject(
        [
          too_short(ctx, stats),
          first_paragraph(ctx, stats),
          long_sentences(ctx, stats),
          readability(ctx, stats),
          repetition(ctx, text, stats),
          no_structure(ctx, stats)
        ],
        &is_nil/1
      )

    {findings, stats_map(stats)}
  end

  def description(_ctx), do: {[], %{}}

  defp description_stats(text, lang) do
    sentences = Text.sentences(text)
    words = Text.words(text)
    sentence_words = Enum.map(sentences, &length(Text.words(&1)))
    paragraphs = Text.paragraphs(text)

    %{
      length: String.length(text),
      words: length(words),
      sentences: length(sentences),
      sentence_words: sentence_words,
      average_sentence_words:
        if(sentences == [], do: 0.0, else: Float.round(Enum.sum(sentence_words) / length(sentences), 1)),
      first_paragraph: paragraphs |> List.first() |> Kernel.||(""),
      paragraph_count: length(paragraphs),
      reading_ease: Text.reading_ease(text, lang),
      lang: lang
    }
  end

  defp stats_map(stats) do
    %{
      "words" => stats.words,
      "sentences" => stats.sentences,
      "average_sentence_words" => stats.average_sentence_words,
      "first_paragraph_length" => String.length(stats.first_paragraph),
      "paragraphs" => stats.paragraph_count,
      "reading_ease" => stats.reading_ease
    }
  end

  defp too_short(ctx, %{length: length}) when length < 300 do
    Finding.new(
      ctx,
      "description_too_short",
      "info",
      "description",
      {"Die Beschreibung ist mit #{length} Zeichen sehr kurz.",
       "The description is very short at #{length} characters."},
      data: %{"length" => length}
    )
  end

  defp too_short(_ctx, _stats), do: nil

  defp first_paragraph(ctx, stats) do
    length = String.length(stats.first_paragraph)

    cond do
      stats.length >= 300 and length < 40 ->
        Finding.new(
          ctx,
          "description_short_first_paragraph",
          "info",
          "description",
          {"Der erste Absatz ist nur #{length} Zeichen lang.",
           "The first paragraph is only #{length} characters long."},
          data: %{"length" => length},
          hint:
            {"Im Store sind nur die ersten Zeilen sichtbar; fasse dort Nutzen und Kernfunktion zusammen.",
             "Only the first lines are visible in the store; summarise the benefit and core function there."}
        )

      length > 500 ->
        Finding.new(
          ctx,
          "description_long_first_paragraph",
          "info",
          "description",
          {"Der erste Absatz ist mit #{length} Zeichen sehr lang.",
           "The first paragraph is very long at #{length} characters."},
          data: %{"length" => length},
          hint:
            {"Beginne mit einem kurzen Einstieg; der Rest ist erst nach dem Aufklappen sichtbar.",
             "Start with a short hook; the rest is only visible after expanding."}
        )

      true ->
        nil
    end
  end

  defp long_sentences(ctx, %{sentences: sentences} = stats) when sentences >= 3 do
    {average_limit, long_limit} = Map.get(@sentence_limits, stats.lang, @default_sentence_limit)
    long = Enum.count(stats.sentence_words, &(&1 > long_limit))

    if stats.average_sentence_words > average_limit or long / sentences >= 0.25 do
      Finding.new(
        ctx,
        "description_long_sentences",
        if(stats.average_sentence_words > average_limit + 6, do: "warning", else: "info"),
        "description",
        {"Die Sätze sind lang: im Schnitt #{stats.average_sentence_words} Wörter, #{long} Satz/Sätze über #{long_limit} Wörter.",
         "The sentences are long: #{stats.average_sentence_words} words on average, #{long} sentence(s) over #{long_limit} words."},
        data: %{"average" => stats.average_sentence_words, "long_sentences" => long, "limit" => average_limit},
        hint:
          {"Kurze Sätze und Stichpunkte lassen sich auf dem Handy leichter lesen.",
           "Short sentences and bullet points are easier to read on a phone."}
      )
    end
  end

  defp long_sentences(_ctx, _stats), do: nil

  defp readability(ctx, %{reading_ease: ease} = _stats) when is_float(ease) and ease < 30 do
    Finding.new(
      ctx,
      "description_low_readability",
      "info",
      "description",
      {"Die Beschreibung ist schwer lesbar (Lesbarkeitswert #{ease}).",
       "The description is hard to read (reading ease #{ease})."},
      data: %{"reading_ease" => ease},
      hint: {"Heuristik: Werte unter 30 gelten als sehr schwer.", "Heuristic: values below 30 count as very difficult."}
    )
  end

  defp readability(_ctx, _stats), do: nil

  defp repetition(ctx, text, %{words: words}) when words >= 120 do
    {term, count} =
      text
      |> Text.folded_words()
      |> Enum.reject(&(String.length(&1) < 4 or Language.any_stopword?(&1)))
      |> Enum.frequencies()
      |> Enum.max_by(fn {word, count} -> {count, word} end, fn -> {nil, 0} end)

    density = count / words

    if (term && count >= 8) and density >= 0.03 do
      Finding.new(
        ctx,
        "description_repetition",
        "warning",
        "description",
        {"Der Begriff „#{term}“ kommt #{count}-mal vor (#{percent(density)} der Wörter).",
         "The term “#{term}” appears #{count} times (#{percent(density)} of the words)."},
        data: %{"term" => term, "count" => count, "density" => Float.round(density, 3)},
        hint:
          {"Wiederholungen bringen keinen Vorteil und können als Keyword-Stuffing gelten.",
           "Repetition brings no benefit and can count as keyword stuffing."}
      )
    end
  end

  defp repetition(_ctx, _text, _stats), do: nil

  defp no_structure(ctx, %{length: length, paragraph_count: 1}) when length > 800 do
    Finding.new(
      ctx,
      "description_no_structure",
      "info",
      "description",
      {"Die Beschreibung besteht aus einem einzigen Textblock.", "The description is a single block of text."},
      data: %{"length" => length},
      hint: {"Absätze und Aufzählungen verbessern die Lesbarkeit.", "Paragraphs and bullet lists improve readability."}
    )
  end

  defp no_structure(_ctx, _stats), do: nil

  # ------------------------------------------------------------------------------------------------ language

  @doc "Language-mismatch findings of the long text fields (the text does not look like the language of the locale)."
  @spec language(map()) :: [Finding.t()]
  def language(%{expected: nil}), do: []

  def language(%{listing: listing, expected: expected} = ctx) do
    for field <- @language_fields,
        text = Map.get(listing, String.to_existing_atom(field)),
        is_binary(text),
        detected = mismatch(text, expected),
        detected != nil do
      Finding.new(
        ctx,
        "language_mismatch",
        "warning",
        field,
        {"Der Text sieht nicht nach der Sprache der Lokalisierung aus (erwartet: #{expected}, erkannt: #{detected}).",
         "The text does not look like the language of the locale (expected: #{expected}, detected: #{detected})."},
        data: %{"expected_language" => expected, "detected_language" => detected},
        hint:
          {"Heuristik auf Basis häufiger Funktionswörter; prüfe den Text von Hand.",
           "Heuristic based on common function words; check the text by hand."}
      )
    end
  end

  @doc """
  The detected language when `text` does not look like `expected` (language code), otherwise `nil`. Texts with fewer
  than 6 words are never judged.

      iex> ReviewRelay.ASO.Rules.Copy.mismatch("This is the best way to plan your meals and save time with it.", "de")
      "en"
      iex> ReviewRelay.ASO.Rules.Copy.mismatch("Das ist der beste Weg, deine Mahlzeiten zu planen und Zeit zu sparen.", "de")
      nil
  """
  @spec mismatch(String.t(), String.t()) :: String.t() | nil
  def mismatch(text, expected) do
    cond do
      Text.non_latin_language?(expected) ->
        share = Text.script_share(text, expected)
        if share != nil and share < 0.2, do: Language.detect_code(text) || "latin"

      expected in Language.languages() ->
        detected = Language.detect_code(text)
        if detected && detected != expected, do: detected

      true ->
        # A language without stop words (sv, pl, tr, ...): only a very clear de/en/... text is a mismatch.
        case Language.detect(text) do
          {code, share} when share >= 0.25 -> code
          _ -> nil
        end
    end
  end

  # ------------------------------------------------------------------------------------------------ identical text

  @doc "Fields whose identical text in another language's locale is reported."
  @spec identical_fields() :: [String.t()]
  def identical_fields, do: @identical_fields

  @doc """
  `locale_identical_text` findings: the same text (case and spacing ignored, at least 15 characters) also stands in a
  sibling listing of another language, which usually means the translation is missing.
  """
  @spec identical(map()) :: [Finding.t()]
  def identical(%{siblings: siblings} = ctx) when is_list(siblings) and siblings != [] do
    for field <- @identical_fields,
        key = String.to_existing_atom(field),
        text = normalized(Map.get(ctx.listing, key)),
        String.length(text) >= 15,
        locales = identical_locales(ctx, key, text),
        locales != [] do
      Finding.new(
        ctx,
        "locale_identical_text",
        "warning",
        field,
        {"Derselbe Text steht auch in: #{Finding.list(locales)}.",
         "The same text also appears in: #{Finding.list(locales)}."},
        data: %{"locales" => locales},
        hint:
          {"Identischer Text in einer anderen Sprache ist meist eine fehlende Übersetzung.",
           "Identical text in another language usually means a missing translation."}
      )
    end
  end

  def identical(_ctx), do: []

  defp identical_locales(ctx, key, text) do
    ctx.siblings
    |> Enum.filter(fn sibling ->
      sibling_locale = sibling[:locale]

      sibling_locale != ctx.locale and Text.language_of(sibling_locale) != ctx.expected and
        normalized(Map.get(sibling, key)) == text
    end)
    |> Enum.map(& &1[:locale])
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
    |> Enum.sort()
  end

  @doc "Whitespace- and case-normalised text used to compare texts across locales (`\"\"` for `nil`)."
  @spec normalized(String.t() | nil) :: String.t()
  def normalized(nil), do: ""
  def normalized(text), do: text |> String.downcase() |> String.replace(~r/\s+/u, " ") |> String.trim()
end
