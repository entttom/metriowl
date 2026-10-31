defmodule ReviewRelay.AI.Feedback do
  @moduledoc """
  Bilingual feedback of the AI area. Domain functions return `{:ok, %ReviewRelay.AI.Feedback{}}` (success message,
  optional detail) or `{:error, %ReviewRelay.UserError{}}` / `{:error, %ReviewRelay.AI.Feedback{}}` (error with detail).
  `flash/2` turns either into the `%{message, detail}` map the flash component renders.
  """

  alias ReviewRelay.UserError

  defstruct message: nil, detail: nil

  @type t :: %__MODULE__{message: UserError.t(), detail: UserError.t() | nil}

  def new(de, en, detail \\ nil), do: %__MODULE__{message: UserError.new(de, en), detail: detail}

  def with_detail(de, en, detail_de, detail_en),
    do: %__MODULE__{message: UserError.new(de, en), detail: UserError.new(detail_de, detail_en)}

  @doc "Flash value (`%{message, detail}` or a string) for the given locale."
  def flash(%__MODULE__{message: message, detail: nil}, locale), do: UserError.localized(message, locale)

  def flash(%__MODULE__{message: message, detail: detail}, locale),
    do: %{message: UserError.localized(message, locale), detail: UserError.localized(detail, locale)}

  def flash(%UserError{} = error, locale), do: UserError.localized(error, locale)
  def flash(other, locale), do: ReviewRelayWeb.I18n.error_message(other, locale)
end
