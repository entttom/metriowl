defmodule Revadra.AI.Drafts do
  @moduledoc """
  AI drafts, translation and classification (owner: AI).

  Contract stub created by the foundation (phase 1). The owning area replaces the bodies; other areas only call
  the documented functions.
  """

  @doc "Generates a draft for a review. Options: `:instruction`, `:previous_draft`, `:notes`, `:actor`. Returns `{:ok, %{body, model}}`."
  def generate(_tenant_id, _review, _opts \\ []), do: {:error, :not_implemented}

  @doc "Translates a review into the given language. Returns `{:ok, %{title, body, language}}`."
  def translate_review(_tenant_id, _review, _target \\ "de"), do: {:error, :not_implemented}

  @doc "Classifies a review into enabled label slugs. Returns `{:ok, [slug]}`."
  def classify(_tenant_id, _review), do: {:error, :not_implemented}

  @doc "Stores the deterministic draft explanation (facts used)."
  def store_draft_explanation(_tenant_id, _draft), do: :ok
end
