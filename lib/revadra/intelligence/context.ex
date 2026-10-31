defmodule Revadra.Intelligence.Context do
  @moduledoc """
  Prompt and gate context from product intelligence (owner: Intelligence).

  Contract stub created by the foundation (phase 1). The owning area replaces the bodies; other areas only call
  the documented functions.
  """

  @doc "Known-issue, outage and guardrail context for an app (used by AI drafts and the quality gate)."
  def for_app(_tenant_id, _app_id), do: %{known_issues: [], outage: nil, guardrails: nil}
end
