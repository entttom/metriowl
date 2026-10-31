defmodule ReviewRelay.Insights.Processing do
  @moduledoc """
  Advanced/predictive intelligence steps of the processing pass (owner: Insights).

  * `clocks[:advanced]` (every 10 minutes): `runAdvancedIntelligence` – review insights, incident intelligence,
    watchlists, phrase trends, cross-app signals, release evidence, draft quality.
  * `clocks[:hourly]`: `runScheduledInsights` (reports, knowledge graph, predictive) and `runV7Governance`.

  Every step runs on its own; a failing step is logged and reported as `{:error, message}` without stopping the rest
  (the TS worker caught each step the same way).
  """

  require Logger

  alias ReviewRelay.Insights.{Advanced, Governance, InsightEngine}

  @doc "Advanced intelligence every 10 min; insights, knowledge graph, predictive and governance hourly (`clocks` tells which are due)."
  def run_tenant(tenant_id, clocks \\ %{}) do
    results =
      %{}
      |> step(clocks[:advanced], :advanced, fn -> Advanced.run(tenant_id) end)
      |> step(clocks[:hourly], :insights, fn -> InsightEngine.run(tenant_id) end)
      |> step(clocks[:hourly], :governance, fn -> Governance.run(tenant_id) end)

    {:ok, results}
  end

  defp step(results, due, _name, _fun) when due in [nil, false], do: results

  defp step(results, _due, name, fun) do
    Map.put(results, name, fun.())
  rescue
    error ->
      Logger.error("[insights] #{name} failed: #{Exception.format(:error, error) |> String.slice(0, 500)}")
      Map.put(results, name, {:error, Exception.message(error) |> String.slice(0, 300)})
  end
end
