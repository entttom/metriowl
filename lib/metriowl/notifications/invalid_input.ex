defmodule MetriOwl.Notifications.InvalidInput do
  @moduledoc """
  Validation error of the Notifications actions that carries the bilingual user message (`%MetriOwl.UserError{}`),
  so callers of the Ash actions (settings pages of other areas, LiveViews) can show the same texts as the
  Node.js version. `user_error/1` extracts it from an Ash error.
  """
  use Splode.Error, fields: [:field, :de, :en], class: :invalid

  def message(%{de: de}), do: de

  @doc "Builds the error for a changeset field from a `%MetriOwl.UserError{}`."
  def new(field, %MetriOwl.UserError{de: de, en: en}), do: exception(field: field, de: de, en: en)

  @doc "First user-facing error of an Ash error (or the UserError itself), else nil."
  def user_error(%MetriOwl.UserError{} = error), do: error
  def user_error(%__MODULE__{de: de, en: en}), do: MetriOwl.UserError.new(de, en)

  def user_error(%{errors: errors}) when is_list(errors),
    do: Enum.find_value(errors, &user_error/1)

  def user_error(_), do: nil

  @doc "UserError for any error: the carried message, else a generic text."
  def to_user_error(error) do
    user_error(error) ||
      MetriOwl.UserError.new(
        "Die Aktion konnte nicht abgeschlossen werden.",
        "The action could not be completed."
      )
  end
end
