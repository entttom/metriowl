defmodule MetriOwl.SignalProbe do
  @moduledoc """
  Stands in for `MetriOwl.Notifications.Signals` in tests (`config :metriowl, :signals_module`): every `touch/3` is
  sent to the calling process as `{:signal, tenant_id, topic, opts}`. `install/0` sets it for one test, `take/0`
  returns the calls received so far.
  """
  import ExUnit.Callbacks, only: [on_exit: 1]

  def touch(tenant_id, topic, opts) do
    send(self(), {:signal, String.downcase(tenant_id), topic, opts})
    :ok
  end

  def install do
    Application.put_env(:metriowl, :signals_module, __MODULE__)
    on_exit(fn -> Application.delete_env(:metriowl, :signals_module) end)
  end

  def take(acc \\ []) do
    receive do
      {:signal, tenant_id, topic, opts} -> take([{tenant_id, topic, opts} | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end
end
