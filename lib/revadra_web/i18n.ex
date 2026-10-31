defmodule RevadraWeb.I18n do
  @moduledoc """
  Locale helpers. `tr(locale, de, en)` mirrors `tr()` of the Node.js version for texts that domain code returns as
  German/English pairs (e.g. `%Revadra.UserError{}`); static template texts use Gettext.
  """

  def tr("en", _de, en), do: en
  def tr(_, de, _en), do: de

  def tr(de, en), do: tr(Gettext.get_locale(RevadraWeb.Gettext), de, en)

  @doc "Localized message of an error (UserError, Ash error or string)."
  def error_message(%Revadra.UserError{} = error, locale), do: Revadra.UserError.localized(error, locale)
  def error_message(message, _locale) when is_binary(message), do: message

  def error_message(error, locale) do
    tr(locale, "Die Aktion ist fehlgeschlagen.", "The action failed.") <> " " <> safe_detail(error)
  end

  defp safe_detail(%{__exception__: true} = e),
    do: Revadra.ExternalHTTP.sanitize_upstream_text(Exception.message(e), 200)

  defp safe_detail(_), do: ""
end
