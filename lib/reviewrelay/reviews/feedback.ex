defmodule ReviewRelay.Reviews.Feedback do
  @moduledoc """
  Bilingual results of review workspace operations (the `actionFeedback`/`redirectWithFeedback` texts of the Node.js
  routes). `{:ok, %{text: {de, en}, detail: {de, en} | nil, data: map}}` or
  `{:error, %{text: {de, en}, detail: {de, en} | nil, status: integer, data: map}}`.
  """

  def ok(text, opts \\ []), do: {:ok, %{text: text, detail: opts[:detail], data: Map.new(opts[:data] || %{})}}

  def error(text, opts \\ []) do
    {:error, %{text: text, detail: opts[:detail], status: opts[:status] || 400, data: Map.new(opts[:data] || %{})}}
  end

  @doc "Converts an upstream/domain error into feedback without leaking raw exceptions."
  def from_error(%ReviewRelay.UserError{de: de, en: en}, opts \\ []), do: error({de, en}, opts)

  def generic(fallback, opts \\ []), do: error(fallback, opts)

  @doc "Text of a `{de, en}` pair for the locale."
  def localize({de, en}, locale), do: ReviewRelayWeb.I18n.tr(locale, de, en)
  def localize(nil, _locale), do: nil
end
