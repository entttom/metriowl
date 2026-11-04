defmodule ReviewRelay.ASO.Language do
  @moduledoc """
  Lightweight language heuristic of the ASO area: function-word (stop word) lists for German, English, French,
  Spanish, Italian, Portuguese and Dutch, and a detector built on them. **Owner: ASO agent (4).**

  The detector is deliberately conservative: it needs at least 6 words, the best language must reach a function-word
  share of 15 % and clearly beat the runner-up, otherwise it answers `nil` ("cannot tell"). It is a heuristic for
  hints ("this text looks English"), never a verdict, and it only knows the languages above.
  """

  alias ReviewRelay.ASO.Text

  @stopwords %{
    "de" =>
      ~w(der die das den dem des ein eine einen einem einer eines und oder aber nicht ist sind war waren wird werden wurde kann können
         mit von zu zum zur für auf aus bei nach auch noch nur sich es sie er wir ihr ich du im in an am als wie wenn dass über unter
         durch um so sehr mehr alle ihre ihren ihrer dein deine deinen jede jeder jedes keine kein man hat haben habe dich dir mich mir
         bis ohne dann nun wo was wer schon immer jetzt hier dort ganz viele vieles diese dieser dieses jetzt),
    "en" =>
      ~w(the a an and or but not is are was were be been will can with of to for on in at from by as it its this that these those
         you your we our they their more all any just also have has had do does your my me i he she them us so if when what which
         who how about into than then there here very much many some such only over out up one new get),
    "fr" =>
      ~w(le la les un une des et ou mais ne pas est sont avec de du au aux pour sur dans par en qui que vous votre vos nous notre
         nos ce cette ces il elle ils elles plus très tout tous toutes sans ont être avoir fait faire comme aussi si où dont
         mon ma mes ton ta tes son sa ses leur leurs je tu),
    "es" =>
      ~w(el la los las un una unos unas y o pero no es son con de del al para por en que se su sus tu tus te lo como más muy
         todo todos todas sin este esta estos estas ese esa eso nuestro nuestra también si ya hay ser está están tiene tienen
         puede pueden mi mis yo usted ustedes cada),
    "it" =>
      ~w(il lo la i gli le un uno una e o ma non è sono con di del della dei delle da per su in che si suo suoi tuo tuoi come
         più molto tutto tutti tutte senza questo questa questi queste anche già ha hanno essere nel nella nei nelle al alla
         ai alle mio mia miei io tu lui lei noi voi loro),
    "pt" =>
      ~w(o a os as um uma uns umas e ou mas não é são com de do da dos das para por em que se seu sua seus suas você como mais
         muito todo todos todas sem este esta estes estas esse essa isso também já há ser está estão tem têm pode podem meu
         minha eu nós eles elas cada no na nos nas ao aos),
    "nl" =>
      ~w(de het een en of maar niet is zijn was waren met van voor op in aan uit bij naar ook nog alleen zich je jouw we ons
         onze ze hun meer alle zeer dat dit deze die er als dan wel geen kan kunnen wordt worden heeft hebben om te tot door
         over ik jij hij zij wij jullie mijn uw)
  }

  @sets Map.new(@stopwords, fn {code, words} -> {code, MapSet.new(words)} end)

  @min_words 6
  @min_share 0.15
  @margin 1.4

  @doc "Languages with stop words, sorted."
  @spec languages() :: [String.t()]
  def languages, do: @stopwords |> Map.keys() |> Enum.sort()

  @doc "Stop words of a language as a `MapSet` (empty for unknown languages)."
  @spec stopwords(String.t() | nil) :: MapSet.t(String.t())
  def stopwords(language), do: Map.get(@sets, language, MapSet.new())

  @doc "True when the word is a stop word of the language (the word must be lower case)."
  @spec stopword?(String.t(), String.t() | nil) :: boolean()
  def stopword?(word, language), do: MapSet.member?(stopwords(language), word)

  @doc "True when the word is a stop word of any known language."
  @spec any_stopword?(String.t()) :: boolean()
  def any_stopword?(word), do: Enum.any?(@sets, fn {_code, set} -> MapSet.member?(set, word) end)

  @doc """
  Detected language of a text as `{code, share}` (share = function-word share of the winner), or `nil` when the text
  is too short or the result is not clear.

      iex> ReviewRelay.ASO.Language.detect("Die App ist sehr gut und wir sind mit dem Ergebnis zufrieden.")
      {"de", 0.5}
      iex> {code, _} = ReviewRelay.ASO.Language.detect("This is the best way to plan your meals and save time with it.")
      iex> code
      "en"
      iex> ReviewRelay.ASO.Language.detect("Kochbuch")
      nil
  """
  @spec detect(String.t() | nil) :: {String.t(), float()} | nil
  def detect(nil), do: nil

  def detect(text) do
    words = Text.words(text)
    total = length(words)

    if total < @min_words do
      nil
    else
      ranked =
        @sets
        |> Enum.map(fn {code, set} -> {code, Enum.count(words, &MapSet.member?(set, &1)) / total} end)
        |> Enum.sort_by(fn {code, share} -> {-share, code} end)

      pick(ranked)
    end
  end

  defp pick([{code, best} | rest]) do
    second = rest |> List.first() |> then(&if(&1, do: elem(&1, 1), else: 0.0))
    if best >= @min_share and best >= second * @margin, do: {code, Float.round(best, 3)}, else: nil
  end

  @doc "Detected language code only (`nil` when unclear)."
  @spec detect_code(String.t() | nil) :: String.t() | nil
  def detect_code(text) do
    case detect(text) do
      {code, _share} -> code
      nil -> nil
    end
  end
end
