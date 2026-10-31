defmodule ReviewRelay.MachineRateLimit do
  @moduledoc """
  In-memory fixed-window counters (Hammer, ETS backend) for the machine endpoints (security review finding 6).

  Used by `ReviewRelayWeb.Plugs.MachineRateLimit`. Counters live per node; with several nodes every node applies
  its own limit, which still bounds the load per client.
  """
  use Hammer, backend: :ets
end
