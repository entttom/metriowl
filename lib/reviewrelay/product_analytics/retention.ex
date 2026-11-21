defmodule ReviewRelay.ProductAnalytics.Retention do
  @moduledoc """
  Raw-data boundary shared by the read model and the maintenance job: raw events, sessions and installations are
  kept for the UTC days `raw_from(today, settings) .. today`; older days exist only as daily aggregates.
  """

  @doc "First UTC day whose raw events are kept."
  @spec raw_from(Date.t(), map()) :: Date.t()
  def raw_from(today, %{raw_retention_days: days}), do: Date.add(today, 1 - days)

  @doc "First UTC day whose aggregates are kept (`nil` = forever)."
  @spec aggregate_from(Date.t(), map()) :: Date.t() | nil
  def aggregate_from(_today, %{aggregate_retention_days: 0}), do: nil
  def aggregate_from(today, %{aggregate_retention_days: days}), do: Date.add(today, 1 - days)
end
