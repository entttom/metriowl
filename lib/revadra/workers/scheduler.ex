defmodule Revadra.Workers.Scheduler do
  @moduledoc """
  Per-tenant scheduling (replaces the loops of `src/worker.ts`). Filled in phase 3 (integration).
  """
  use GenServer

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @impl true
  def init(_opts), do: {:ok, %{}}
end
