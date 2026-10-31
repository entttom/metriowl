defmodule Revadra.UserError do
  @moduledoc """
  An error whose message is safe to show to the user, in German and English (`UserError` of the Node.js version).
  `message/1` returns the text for the current Gettext locale.
  """
  defexception de: "Fehler", en: "Error"

  @type t :: %__MODULE__{de: String.t(), en: String.t()}

  def new(de, en), do: %__MODULE__{de: de, en: en}

  @impl true
  def message(%__MODULE__{} = error), do: localized(error, Gettext.get_locale(RevadraWeb.Gettext))

  @doc ~S|Text for the given locale ("de" or "en").|
  def localized(%__MODULE__{de: de}, "de"), do: de
  def localized(%__MODULE__{en: en}, _), do: en
end
