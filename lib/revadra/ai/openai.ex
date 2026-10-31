defmodule Revadra.AI.OpenAI do
  @moduledoc """
  OpenAI Responses API client with budget and privacy (owner: AI).

  Contract stub created by the foundation (phase 1). The owning area replaces the bodies; other areas only call
  the documented functions.
  """

  @doc "Runs a budgeted Responses API call. `params`: `instructions`, `input`, `max_output_tokens`, `model`. Returns `{:ok, %{text, model, usage}}`."
  def respond(_tenant_id, _operation, _params, _opts \\ []), do: {:error, :not_implemented}

  @doc "Whether OpenAI is configured for the tenant."
  def configured?(_tenant_id), do: false
end
