defmodule ReviewRelay.ASO.Text do
  @moduledoc """
  Small, pure text helpers of the ASO area (tokens, folding, sentences, syllables, readability, emoji and script
  detection). **Owner: ASO agent (4).** No database, no network; deterministic.
  """

  @word ~r/[\p{L}\p{N}][\p{L}\p{N}'’-]*/u
  @emoji ~r/[\x{1F000}-\x{1FAFF}\x{2600}-\x{27BF}\x{2B00}-\x{2BFF}\x{FE0F}\x{200D}\x{1F1E6}-\x{1F1FF}\x{231A}-\x{23FF}]/u
  @url ~r{(?:https?://|www\.)[^\s<>"')]+}iu

  @scripts %{
    "han" => ~r/\p{Han}/u,
    "hiragana" => ~r/\p{Hiragana}/u,
    "katakana" => ~r/\p{Katakana}/u,
    "hangul" => ~r/\p{Hangul}/u,
    "cyrillic" => ~r/\p{Cyrillic}/u,
    "arabic" => ~r/\p{Arabic}/u,
    "hebrew" => ~r/\p{Hebrew}/u,
    "thai" => ~r/\p{Thai}/u,
    "greek" => ~r/\p{Greek}/u,
    "devanagari" => ~r/\p{Devanagari}/u
  }

  # language (ISO 639-1) => scripts in which its texts are written (languages not listed are Latin script)
  @language_scripts %{
    "ja" => ["han", "hiragana", "katakana"],
    "zh" => ["han"],
    "ko" => ["hangul"],
    "ru" => ["cyrillic"],
    "uk" => ["cyrillic"],
    "bg" => ["cyrillic"],
    "ar" => ["arabic"],
    "he" => ["hebrew"],
    "th" => ["thai"],
    "el" => ["greek"],
    "hi" => ["devanagari"]
  }

  @doc """
  Lower-cased words (letters and digits, inner apostrophes and hyphens kept).

      iex> ReviewRelay.ASO.Text.words("Das ist Kochbuch-Pro, 2x besser!")
      ["das", "ist", "kochbuch-pro", "2x", "besser"]
  """
  @spec words(String.t() | nil) :: [String.t()]
  def words(nil), do: []
  def words(text), do: @word |> Regex.scan(String.downcase(text)) |> Enum.map(&hd/1)

  @doc """
  Comparison form of a text: lower case, `ß` as `ss`, diacritics removed.

      iex> ReviewRelay.ASO.Text.fold("Größe Café")
      "grosse cafe"
  """
  @spec fold(String.t() | nil) :: String.t()
  def fold(nil), do: ""

  def fold(text) do
    text
    |> String.downcase()
    |> String.replace("ß", "ss")
    |> :unicode.characters_to_nfd_binary()
    |> String.replace(~r/\p{Mn}/u, "")
  end

  @doc "Folded words (see `fold/1`)."
  @spec folded_words(String.t() | nil) :: [String.t()]
  def folded_words(text), do: text |> fold() |> words()

  @doc """
  Folded words with hyphenated compounds split into their parts (for capability and term comparisons).

      iex> ReviewRelay.ASO.Text.compound_words("Apple-Watch-App, Offline-Modus")
      ["apple", "watch", "app", "offline", "modus"]
  """
  @spec compound_words(String.t() | nil) :: [String.t()]
  def compound_words(nil), do: []
  def compound_words(text), do: text |> String.replace(~r/[-–—_]+/u, " ") |> folded_words()

  @doc """
  Sentences of a text (split after `.`, `!`, `?` and at line breaks); empty parts are dropped.

      iex> ReviewRelay.ASO.Text.sentences("Hallo Welt. Wie geht es?\\nGut!")
      ["Hallo Welt.", "Wie geht es?", "Gut!"]
  """
  @spec sentences(String.t() | nil) :: [String.t()]
  def sentences(nil), do: []

  def sentences(text) do
    text
    |> String.split(~r/\R+/u, trim: true)
    |> Enum.flat_map(&String.split(&1, ~r/(?<=[.!?…])\s+/u, trim: true))
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
  end

  @doc """
  Paragraphs: blocks separated by a blank line; when there is none, the lines are the paragraphs.

      iex> ReviewRelay.ASO.Text.paragraphs("A\\n\\nB\\nC")
      ["A", "B\\nC"]
  """
  @spec paragraphs(String.t() | nil) :: [String.t()]
  def paragraphs(nil), do: []

  def paragraphs(text) do
    text = String.trim(text)

    parts =
      if Regex.match?(~r/\R\s*\R/u, text),
        do: String.split(text, ~r/\R\s*\R/u, trim: true),
        else: String.split(text, ~r/\R/u, trim: true)

    parts |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == ""))
  end

  @doc "True when the text contains an emoji or pictograph."
  @spec emoji?(String.t() | nil) :: boolean()
  def emoji?(nil), do: false
  def emoji?(text), do: Regex.match?(@emoji, text)

  @doc "Emoji and pictographs of a text (unique, in order of appearance, at most 5)."
  @spec emojis(String.t() | nil) :: [String.t()]
  def emojis(nil), do: []

  def emojis(text),
    do: @emoji |> Regex.scan(text) |> Enum.map(&hd/1) |> Enum.reject(&(&1 in ["‍", "️"])) |> Enum.uniq() |> Enum.take(5)

  @doc "URLs contained in a text."
  @spec urls(String.t() | nil) :: [String.t()]
  def urls(nil), do: []
  def urls(text), do: @url |> Regex.scan(text) |> Enum.map(&hd/1)

  @doc """
  Number of vowel groups of a word (a rough syllable count, at least 1). English words lose a silent final `e`.

      iex> ReviewRelay.ASO.Text.syllables("kochbuch", "de")
      2
      iex> ReviewRelay.ASO.Text.syllables("recipe", "en")
      2
  """
  @spec syllables(String.t(), String.t() | nil) :: pos_integer()
  def syllables(word, language) do
    word = String.downcase(word)
    groups = ~r/[aeiouyäöüéèêàâîïôûáíóúãõ]+/u |> Regex.scan(word) |> length()

    silent =
      if language == "en" and Regex.match?(~r/[^aeiouy]e\z/, word) and not Regex.match?(~r/le\z/, word), do: 1, else: 0

    max(groups - silent, 1)
  end

  @doc """
  Reading ease for German (Amstad: `180 - ASL - 58.5 * ASW`) and English (Flesch: `206.835 - 1.015 * ASL - 84.6 * ASW`),
  `nil` for other languages or when there is too little text (fewer than 3 sentences or 40 words). Marketing copy
  usually lies between 30 and 70; below 30 is hard to read. A heuristic, not a verdict.
  """
  @spec reading_ease(String.t() | nil, String.t() | nil) :: float() | nil
  def reading_ease(text, language) when language in ["de", "en"] do
    sentences = sentences(text)
    words = words(text)

    if length(sentences) >= 3 and length(words) >= 40 do
      asl = length(words) / length(sentences)
      asw = Enum.sum(Enum.map(words, &syllables(&1, language))) / length(words)

      score = if language == "de", do: 180 - asl - 58.5 * asw, else: 206.835 - 1.015 * asl - 84.6 * asw
      Float.round(score, 1)
    end
  end

  def reading_ease(_text, _language), do: nil

  @doc """
  Fraction (0.0..1.0) of the letters of `text` that are written in one of the scripts of `language` (Latin script for
  languages that are not listed). `nil` when the text has no letters.
  """
  @spec script_share(String.t() | nil, String.t() | nil) :: float() | nil
  def script_share(text, language) do
    letters = if text, do: Regex.scan(~r/\p{L}/u, text) |> length(), else: 0

    if letters == 0 do
      nil
    else
      case Map.get(@language_scripts, language) do
        nil ->
          non_latin = @scripts |> Map.values() |> Enum.map(&count(&1, text)) |> Enum.sum()
          1.0 - min(non_latin, letters) / letters

        scripts ->
          matching = scripts |> Enum.map(&count(Map.fetch!(@scripts, &1), text)) |> Enum.sum()
          min(matching, letters) / letters
      end
    end
  end

  defp count(regex, text), do: regex |> Regex.scan(text) |> length()

  @doc "True for languages written in a non-Latin script that `script_share/2` can check."
  @spec non_latin_language?(String.t() | nil) :: boolean()
  def non_latin_language?(language), do: Map.has_key?(@language_scripts, language)

  @doc """
  Base language of a locale tag (`"de-DE"` and `"de_AT"` give `"de"`, `"zh-Hans"` gives `"zh"`, `"es-419"` gives `"es"`).

      iex> ReviewRelay.ASO.Text.language_of("pt-BR")
      "pt"
      iex> ReviewRelay.ASO.Text.language_of(nil)
      nil
  """
  @spec language_of(String.t() | nil) :: String.t() | nil
  def language_of(nil), do: nil

  def language_of(locale) do
    case locale |> String.trim() |> String.split(~r/[-_]/, parts: 2) do
      [""] -> nil
      [code | _] -> String.downcase(code)
    end
  end

  @doc "Share of letters that are upper case (0.0..1.0; `nil` without letters)."
  @spec upper_share(String.t() | nil) :: float() | nil
  def upper_share(nil), do: nil

  def upper_share(text) do
    letters = Regex.scan(~r/\p{L}/u, text) |> length()
    if letters == 0, do: nil, else: (Regex.scan(~r/\p{Lu}/u, text) |> length()) / letters
  end
end
