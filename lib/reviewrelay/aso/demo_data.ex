defmodule ReviewRelay.ASO.DemoData do
  @moduledoc """
  Synthetic ASO data for the demo workspace (store listings in several locales with deliberate weaknesses, listing
  snapshots, analyses, suggestions, keyword ideas). **Owner: ASO agent (4).** Called by `ReviewRelay.Sales.DemoData.seed/1`
  after the demo sales/engagement data exists. Stub: returns `:ok` without writing anything. No outbound requests, ever.
  """

  @doc "Seeds ASO demo rows for the demo apps of `ctx` (see `ReviewRelay.DemoSeed`)."
  @spec seed(map()) :: :ok
  def seed(_ctx), do: :ok
end
