defmodule Revadra.Insights.Text do
  @moduledoc """
  Tokenisation helpers of the intelligence jobs (port of the helpers in `advanced-intelligence.ts`,
  `predictive-intelligence.ts` and the shared German/English stopword list `text-stopwords.ts`).
  Tokens are lower-cased and NFC-normalised, so German umlauts stay inside words ("stürzt").
  """

  @stopwords MapSet.new(~w(
    aber alle allem allen aller alles als also am an andere anderen auch auf aus bei beim bin bis bist bitte
    da dabei dadurch dafür damit dann daran darauf darf darum das dass daß dazu dem den denen denn der deren des deshalb
    dich die dies diese diesem diesen dieser dieses dir doch dort du durch ein eine einem einen einer eines einfach einmal
    er es etwas euch euer eure für gab gar gegen geht gibt habe haben hat hatte hätte hier hin ich ihm ihn ihnen ihr ihre
    ihrem ihren ihrer im immer in ins ist ja jede jedem jeden jeder jedes jetzt kann kein keine keinem keinen keiner können
    könnte machen macht mal man mehr mein meine meinem meinen meiner mich mir mit muss musste nach nachdem nein nicht nichts
    noch nun nur ob oder ohne schon sehr sein seine seit sich sie sind so sogar soll sollte sondern über um und uns unser
    unsere unter viel viele vom von vor wann war waren warum was weil weiter welche wenn wer werde werden wie wieder will
    wir wird wo wurde wurden wäre zu zum zur zwar zwischen
    a about after again all also am an and any are as at be been before being both but by can cannot could did do
    does doing dont don't down during each even every few for from get gets got had has have having he her here him his
    how i i'm if in into is it it's its just let many me more most much my no nor not now of off on once only or
    other our out over own please really same she should so some still such than that the their them then there these they
    this those through to too under until up us very was we were what when where which while who whom why will with
    would you your yours
  ))

  @stop MapSet.union(@stopwords, MapSet.new(["app", "application", "apps"]))

  @doc "The shared German + English stopwords."
  def stopwords, do: @stopwords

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
