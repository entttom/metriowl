defmodule ReviewRelay.UserError do
  @moduledoc """
  An error whose message is safe to show to the user, in German and English (`UserError` of the Node.js version).
  `message/1` returns the text for the current Gettext locale.
  """
  defexception de: "Fehler", en: "Error", detail_de: nil, detail_en: nil

  @type t :: %__MODULE__{de: String.t(), en: String.t(), detail_de: String.t() | nil, detail_en: String.t() | nil}

  def new(de, en), do: %__MODULE__{de: de, en: en}

  @doc "Error with an additional detail line (`UserError(text, detailText)` of the Node.js version)."
  def new(de, en, detail_de, detail_en), do: %__MODULE__{de: de, en: en, detail_de: detail_de, detail_en: detail_en}

  @doc "Detail text for the given locale, or nil."
  def detail(%__MODULE__{detail_de: de}, "de"), do: de
  def detail(%__MODULE__{detail_en: en}, _), do: en

  @impl true
  def message(%__MODULE__{} = error), do: localized(error, Gettext.get_locale(ReviewRelayWeb.Gettext))

  @doc ~S|Text for the given locale ("de" or "en").|
  def localized(%__MODULE__{de: de}, "de"), do: de
  def localized(%__MODULE__{en: en}, _), do: en
end
