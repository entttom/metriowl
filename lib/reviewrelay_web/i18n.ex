defmodule ReviewRelayWeb.I18n do
  @moduledoc """
  Locale helpers. `tr(locale, de, en)` mirrors `tr()` of the Node.js version for texts that domain code returns as
  German/English pairs (e.g. `%ReviewRelay.UserError{}`); static template texts use Gettext.
  """

  def tr("en", _de, en), do: en
  def tr(_, de, _en), do: de

  def tr(de, en), do: tr(Gettext.get_locale(ReviewRelayWeb.Gettext), de, en)

  @doc "Localized message of an error (UserError, Ash error or string)."
  def error_message(%ReviewRelay.UserError{} = error, locale), do: ReviewRelay.UserError.localized(error, locale)
  def error_message(message, _locale) when is_binary(message), do: message

  # Security review finding 12: internal error text (Ash, SQL, upstream bodies) is logged, never shown.
  def error_message(error, locale) do
    require Logger

    if is_exception(error),
      do: Logger.warning("[web] action failed: #{Exception.message(error) |> String.slice(0, 500)}")

    tr(locale, "Die Aktion ist fehlgeschlagen.", "The action failed.")
  end
end
