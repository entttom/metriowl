defmodule ReviewRelay.Insights.Text do
  @moduledoc """
  Tokenisation helpers of the Insights jobs (port of the helpers in `advanced-intelligence.ts` and
  `predictive-intelligence.ts`); the stopword list of `text-stopwords.ts` comes from `ReviewRelay.Intelligence.Stopwords`.
  Tokens are lower-cased and NFC-normalised, so German umlauts stay inside words ("stürzt").
  """

  # The shared list of `text-stopwords.ts` is owned by Intelligence (`ReviewRelay.Intelligence.Stopwords`).
  @stop ReviewRelay.Intelligence.Stopwords.with(["app", "application", "apps"])

  @doc "The shared German + English stopwords (`ReviewRelay.Intelligence.Stopwords.set/0`)."
  def stopwords, do: ReviewRelay.Intelligence.Stopwords.set()

  @doc "Stopwords plus app/application/apps (advanced + predictive intelligence)."
  def stop, do: @stop

  @doc "`norm`: lower-case, NFC, everything but a-z0-9äöüß becomes a single space."
  def norm(nil), do: ""

  def norm(text) when is_binary(text) do
    text
    |> String.downcase()
    |> :unicode.characters_to_nfc_binary()
    |> then(&Regex.replace(~r/[^a-z0-9äöüß]+/iu, &1, " "))
    |> String.trim()
  end

  @doc "Tokens of at least 3 characters, no stopwords, no pure numbers (advanced intelligence)."
  def tokens(text) do
    text
    |> norm()
    |> String.split(" ", trim: true)
    |> Enum.filter(&(String.length(&1) >= 3 and not MapSet.member?(@stop, &1) and not Regex.match?(~r/^[0-9]+$/, &1)))
  end

  @doc "Tokens of at least 4 characters (predictive intelligence `tokenize`)."
  def tokenize4(text) do
    text
    |> norm()
    |> String.split(" ", trim: true)
    |> Enum.filter(&(String.length(&1) >= 4))
  end

  @doc "Up to 8 distinct significant tokens (predictive intelligence `sig`)."
  def sig(text) do
    text |> tokenize4() |> Enum.reject(&MapSet.member?(@stop, &1)) |> Enum.uniq() |> Enum.take(8)
  end

  @doc "SHA-256 hex."
  def hash(value), do: :crypto.hash(:sha256, value) |> Base.encode16(case: :lower)

  @doc "Case-insensitive substring check against a list of needles."
  def includes_any?(text, values) do
    lower = String.downcase(text || "")
    Enum.any?(values, &String.contains?(lower, &1))
  end
end
