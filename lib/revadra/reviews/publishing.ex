defmodule Revadra.Reviews.Publishing do
  @moduledoc """
  Publishing a draft to the store (owner: Reviews). Used by the web workspace, approvals, Telegram, Slack/Teams and the REST API.

  Contract stub created by the foundation (phase 1). The owning area replaces the bodies; other areas only call
  the documented functions.
  """

  @doc """
  Publishes `draft_id` of `review_id`. `actor` is the acting `%Revadra.Actor{}` (nil for Telegram/Slack where
  `opts[:actor_label]` names the actor). Options: `:skip_quality_gate`, `:acknowledge_warning`, `:override_reason`,
  `:source` ("web" | "telegram" | "api" | "collaboration").
  Returns `{:ok, %{state: String.t(), response_id: String.t() | nil}}` or `{:error, %Revadra.UserError{} | atom}`.
  """
  def publish_draft(_tenant_id, _actor, _review_id, _draft_id, _opts \\ []), do: {:error, :not_implemented}
end
