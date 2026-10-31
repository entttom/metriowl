defmodule Revadra.AI.Processing do
  @moduledoc """
  AI steps of the processing pass (owner: AI).

  Contract stub created by the foundation (phase 1). The owning area replaces the bodies; other areas only call
  the documented functions.
  """

  @doc "Enrichment, auto classification, draft backtranslations, draft explanations backfill; style learning every 10 min (`clocks` tells which periodic steps are due)."
  def run_tenant(_tenant_id, _clocks \\ %{}), do: {:ok, %{}}
end
