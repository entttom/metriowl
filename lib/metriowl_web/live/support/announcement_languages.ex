defmodule MetriOwlWeb.SupportLive.AnnouncementLanguages do
  @moduledoc """
  Languages the announcement form offers besides English and German (which always have their own fields), with their
  names in German and English. The codes are the primary tags devices send (`MetriOwl.Support.Announcements.language/2`),
  so `pt` covers every kind of Portuguese. The API accepts any two- or three-letter code; one that is not listed here is
  shown with its code.
  """

  alias MetriOwlWeb.I18n

  @names %{
    "ar" => {"Arabisch", "Arabic"},
    "bg" => {"Bulgarisch", "Bulgarian"},
    "ca" => {"Katalanisch", "Catalan"},
    "cs" => {"Tschechisch", "Czech"},
    "da" => {"Dänisch", "Danish"},
    "el" => {"Griechisch", "Greek"},
    "es" => {"Spanisch", "Spanish"},
    "et" => {"Estnisch", "Estonian"},
    "fi" => {"Finnisch", "Finnish"},
    "fr" => {"Französisch", "French"},
    "he" => {"Hebräisch", "Hebrew"},
    "hi" => {"Hindi", "Hindi"},
    "hr" => {"Kroatisch", "Croatian"},
    "hu" => {"Ungarisch", "Hungarian"},
    "id" => {"Indonesisch", "Indonesian"},
    "it" => {"Italienisch", "Italian"},
    "ja" => {"Japanisch", "Japanese"},
    "ko" => {"Koreanisch", "Korean"},
    "lt" => {"Litauisch", "Lithuanian"},
    "lv" => {"Lettisch", "Latvian"},
    "ms" => {"Malaiisch", "Malay"},
    "nb" => {"Norwegisch", "Norwegian"},
    "nl" => {"Niederländisch", "Dutch"},
    "pl" => {"Polnisch", "Polish"},
    "pt" => {"Portugiesisch", "Portuguese"},
    "ro" => {"Rumänisch", "Romanian"},
    "ru" => {"Russisch", "Russian"},
    "sk" => {"Slowakisch", "Slovak"},
    "sl" => {"Slowenisch", "Slovenian"},
    "sr" => {"Serbisch", "Serbian"},
    "sv" => {"Schwedisch", "Swedish"},
    "th" => {"Thailändisch", "Thai"},
    "tr" => {"Türkisch", "Turkish"},
    "uk" => {"Ukrainisch", "Ukrainian"},
    "vi" => {"Vietnamesisch", "Vietnamese"},
    "zh" => {"Chinesisch", "Chinese"}
  }

  @doc "Whether the form offers this language."
  @spec offered?(term()) :: boolean()
  def offered?(code), do: is_binary(code) and is_map_key(@names, code)

  @doc "The name of a language in the language of the page; the code in capitals for one without a name here."
  @spec name(String.t(), String.t()) :: String.t()
  def name(code, locale) do
    case @names do
      %{^code => {de, en}} -> I18n.tr(locale, de, en)
      _ -> String.upcase(code)
    end
  end

  @doc "`{code, name}` of the languages that can still be added, by name."
  @spec addable([String.t()], String.t()) :: [{String.t(), String.t()}]
  def addable(used, locale), do: sorted(Map.keys(@names) -- used, locale)

  @doc "`{code, name}` of the given codes, by name."
  @spec sorted([String.t()], String.t()) :: [{String.t(), String.t()}]
  def sorted(codes, locale), do: codes |> Enum.map(&{&1, name(&1, locale)}) |> Enum.sort_by(&elem(&1, 1))
end
