defmodule ReviewRelay.ASO.Rules.Keywords do
  @moduledoc """
  Checks of the Apple keyword field (100 bytes, comma separated): wasted bytes, duplicates, words already in the
  title or subtitle, singular/plural pairs, too short and generic terms. **Owner: ASO agent (4).** Pure.

  The analysis never claims what a term is worth: it only points at bytes that carry no additional information
  (spaces around commas, the same word twice, words the store already indexes from the title and subtitle).
  """

  alias ReviewRelay.ASO.{Language, Text}
  alias ReviewRelay.ASO.Rules.Finding

  @generic ~w(app apps application applikation free gratis kostenlos umsonst best beste top neu new)
  @min_term_chars 3
  @unused_bytes 25
  @max 100

  @plural_suffixes %{
    "de" => ["e", "en", "n", "s", "nen"],
    "en" => ["s", "es"],
    "fr" => ["s", "x"],
    "es" => ["s", "es"],
    "pt" => ["s", "es"],
    "nl" => ["en", "s"]
  }

  @type analysis :: %{
          terms: [String.t()],
          wasted_bytes: non_neg_integer(),
          free_bytes: integer(),
          bytes: non_neg_integer()
        }

  @doc """
  Findings and statistics of the keyword field. Returns `{findings, stats}`; `stats` has `"keyword_count"`,
  `"wasted_bytes"`, `"free_bytes"` and `"keyword_bytes"`. Without keywords nothing is reported (the empty field is
  reported by the caller).
  """
  @spec check(map()) :: {[Finding.t()], map()}
  def check(%{listing: %{keywords: keywords}} = ctx) when is_binary(keywords) and keywords != "" do
    parts = String.split(keywords, ",")
    terms = parts |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == ""))
    space_bytes = parts |> Enum.map(&(byte_size(&1) - byte_size(String.trim(&1)))) |> Enum.sum()
    empty_parts = Enum.count(parts, &(String.trim(&1) == ""))
    classes = classify(terms, ctx)
    waste = Enum.sum(for {_term, {_cause, bytes}} <- classes.waste, do: bytes)
    bytes = byte_size(keywords)

    findings =
      Enum.reject(
        [
          space_finding(ctx, space_bytes),
          empty_finding(ctx, empty_parts)
        ] ++
          waste_findings(ctx, classes.waste) ++
          [
            plural_finding(ctx, classes.plural),
            short_finding(ctx, classes.short),
            generic_finding(ctx, classes.generic),
            unused_finding(ctx, bytes)
          ],
        &is_nil/1
      )

    stats = %{
      "keyword_count" => length(Enum.uniq_by(terms, &Text.fold/1)),
      "wasted_bytes" => waste + space_bytes + max(empty_parts, 0),
      "free_bytes" => @max - bytes,
      "keyword_bytes" => bytes
    }

    {findings, stats}
  end

  def check(_ctx), do: {[], %{}}

  # ------------------------------------------------------------------------------------------------ classification

  defp classify(terms, ctx) do
    title = word_set(ctx.listing[:name])
    subtitle = word_set(ctx.listing[:subtitle])
    lang = ctx.lang

    initial = %{seen: MapSet.new(), waste: [], plural: [], short: [], generic: [], folded: []}

    result =
      Enum.reduce(terms, initial, fn term, acc ->
        folded = Text.fold(term)
        cause = waste_cause(folded, acc.seen, title, subtitle)

        acc
        |> add_waste(term, folded, cause)
        |> add_plural(term, folded, lang)
        |> add_flags(term, folded, lang)
      end)

    %{result | waste: Enum.reverse(result.waste), plural: Enum.reverse(result.plural)}
  end

  defp waste_cause(folded, seen, title, subtitle) do
    words = Text.words(folded)

    cond do
      MapSet.member?(seen, folded) -> :duplicate
      words != [] and Enum.all?(words, &MapSet.member?(title, &1)) -> :title
      words != [] and Enum.all?(words, &MapSet.member?(subtitle, &1)) -> :subtitle
      true -> nil
    end
  end

  defp add_waste(acc, _term, folded, nil), do: %{acc | seen: MapSet.put(acc.seen, folded)}

  defp add_waste(acc, term, folded, cause) do
    %{acc | seen: MapSet.put(acc.seen, folded), waste: [{term, {cause, byte_size(term) + 1}} | acc.waste]}
  end

  defp add_plural(acc, term, folded, lang) do
    case Enum.find(acc.folded, fn {other, _raw} -> plural_pair?(other, folded, lang) end) do
      nil -> %{acc | folded: acc.folded ++ [{folded, term}]}
      {_other, raw} -> %{acc | folded: acc.folded ++ [{folded, term}], plural: [{raw, term} | acc.plural]}
    end
  end

  defp add_flags(acc, term, folded, lang) do
    acc
    |> then(&if(String.length(term) < @min_term_chars, do: %{&1 | short: [term | &1.short]}, else: &1))
    |> then(
      &if(folded in @generic or Language.stopword?(String.downcase(term), lang),
        do: %{&1 | generic: [term | &1.generic]},
        else: &1
      )
    )
  end

  defp word_set(text), do: text |> Text.folded_words() |> MapSet.new()

  @doc """
  True when one folded word is the plural (or singular) of the other in the language (`a != b`).

      iex> ReviewRelay.ASO.Rules.Keywords.plural_pair?("rezept", "rezepte", "de")
      true
      iex> ReviewRelay.ASO.Rules.Keywords.plural_pair?("recipe", "recipes", "en")
      true
      iex> ReviewRelay.ASO.Rules.Keywords.plural_pair?("track", "tracker", "en")
      false
  """
  @spec plural_pair?(String.t(), String.t(), String.t() | nil) :: boolean()
  def plural_pair?(a, b, _lang) when a == b, do: false

  def plural_pair?(a, b, lang) do
    {short, long} = if byte_size(a) <= byte_size(b), do: {a, b}, else: {b, a}
    suffixes = Map.get(@plural_suffixes, lang, ["s", "es"])

    String.length(short) >= 3 and
      (Enum.any?(suffixes, &(long == short <> &1)) or y_plural?(short, long, lang))
  end

  defp y_plural?(short, long, lang) when lang in [nil, "en"],
    do: String.ends_with?(short, "y") and long == String.slice(short, 0..-2//1) <> "ies"

  defp y_plural?(_short, _long, _lang), do: false

  # ------------------------------------------------------------------------------------------------ findings

  defp space_finding(_ctx, 0), do: nil

  defp space_finding(ctx, bytes) do
    Finding.new(
      ctx,
      "keywords_space_after_comma",
      "warning",
      "keywords",
      {"Leerzeichen um die Kommas kosten #{bytes} Byte im Keyword-Feld.",
       "Spaces around the commas waste #{bytes} byte(s) of the keyword field."},
      data: %{"wasted_bytes" => bytes},
      hint:
        {"Keywords nur mit Komma trennen, ohne Leerzeichen.", "Separate keywords with a comma only, without spaces."}
    )
  end

  defp empty_finding(_ctx, count) when count <= 0, do: nil

  defp empty_finding(ctx, count) do
    Finding.new(
      ctx,
      "keywords_empty_term",
      "warning",
      "keywords",
      {"Das Keyword-Feld enthält #{count} leere Einträge (doppelte oder überzählige Kommas).",
       "The keyword field contains #{count} empty entries (doubled or superfluous commas)."},
      data: %{"count" => count}
    )
  end

  defp waste_findings(ctx, waste) do
    [
      {:duplicate, "keywords_duplicate", "kommen mehrfach vor", "appear more than once"},
      {:title, "keywords_duplicate_of_title", "stehen schon im App-Namen", "are already in the app name"},
      {:subtitle, "keywords_duplicate_of_subtitle", "stehen schon im Untertitel", "are already in the subtitle"}
    ]
    |> Enum.flat_map(fn {cause, id, de, en} ->
      case for({term, {^cause, bytes}} <- waste, do: {term, bytes}) do
        [] -> []
        items -> [waste_finding(ctx, id, de, en, items)]
      end
    end)
  end

  defp waste_finding(ctx, id, de, en, items) do
    terms = Enum.map(items, &elem(&1, 0))
    bytes = items |> Enum.map(&elem(&1, 1)) |> Enum.sum()

    Finding.new(
      ctx,
      id,
      "warning",
      "keywords",
      {"Diese Keywords #{de}: #{Finding.list(terms)} (#{bytes} Byte).",
       "These keywords #{en}: #{Finding.list(terms)} (#{bytes} bytes)."},
      data: %{"terms" => terms, "wasted_bytes" => bytes},
      hint: {"Streiche sie und nutze die Bytes für neue Begriffe.", "Remove them and use the bytes for new terms."}
    )
  end

  defp plural_finding(_ctx, []), do: nil

  defp plural_finding(ctx, pairs) do
    shown = Enum.map(pairs, fn {a, b} -> "#{a}/#{b}" end)

    Finding.new(
      ctx,
      "keywords_plural_singular",
      "info",
      "keywords",
      {"Singular und Plural stehen beide im Keyword-Feld: #{Finding.list(shown)}.",
       "Singular and plural forms are both in the keyword field: #{Finding.list(shown)}."},
      data: %{"pairs" => Enum.map(pairs, &Tuple.to_list/1)},
      hint:
        {"Der Store ordnet Wortformen oft zusammen; prüfe, ob beide Formen nötig sind.",
         "The store often groups word forms together; check whether both forms are needed."}
    )
  end

  defp short_finding(_ctx, []), do: nil

  defp short_finding(ctx, terms) do
    terms = Enum.reverse(terms)

    Finding.new(
      ctx,
      "keywords_short_term",
      "warning",
      "keywords",
      {"Keywords sollten mehr als 2 Zeichen haben: #{Finding.list(terms)}.",
       "Keywords should be longer than 2 characters: #{Finding.list(terms)}."},
      data: %{"terms" => terms}
    )
  end

  defp generic_finding(_ctx, []), do: nil

  defp generic_finding(ctx, terms) do
    terms = Enum.reverse(terms)

    Finding.new(
      ctx,
      "keywords_generic_term",
      "info",
      "keywords",
      {"Sehr allgemeine Begriffe unterscheiden die App kaum: #{Finding.list(terms)}.",
       "Very generic terms hardly distinguish the app: #{Finding.list(terms)}."},
      data: %{"terms" => terms}
    )
  end

  defp unused_finding(ctx, bytes) do
    free = @max - bytes

    if free >= @unused_bytes do
      Finding.new(
        ctx,
        "keywords_unused_bytes",
        "info",
        "keywords",
        {"Im Keyword-Feld sind noch #{free} von #{@max} Byte frei.",
         "#{free} of #{@max} bytes of the keyword field are still free."},
        data: %{"free_bytes" => free, "limit" => @max}
      )
    end
  end
end
