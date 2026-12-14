defmodule MetriOwl.PushRelay.RateLimit do
  @moduledoc """
  In-memory fixed-window counters (Hammer, ETS backend) of the push relay: per address, per sender address (push)
  and per client address (new addresses). Started in the relay's supervision tree (`MetriOwl.Application`); counters
  live per node and are lost on restart, which is intended (no storage).
  """
  use Hammer, backend: :ets
end
