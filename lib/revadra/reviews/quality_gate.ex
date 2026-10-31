defmodule Revadra.Reviews.QualityGate do
  @moduledoc """
  Quality gate for draft responses (owner: Reviews).

  Contract stub created by the foundation (phase 1). The owning area replaces the bodies; other areas only call
  the documented functions.
  """

  @doc ~S"""
  Runs the gate for a draft body. Returns `{:ok, %{id, status: "pass" | "warning" | "block", issues: [map]}}`.
  """
  def run(_tenant_id, _review, _draft, _opts \\ []), do: {:ok, %{id: nil, status: "pass", issues: []}}
end
