defmodule ReviewRelay.Notifications.Ext do
  @moduledoc """
  Calls into the contract modules of other areas (Reviews publishing, AI drafts, Settings integrations, …).

  Calls go to the real module unless a test substituted it with `put_override/2` (a module exposing the same
  functions), e.g. to simulate a successful store publish without network access.
  """

  @key :reviewrelay_notifications_ext_overrides

  @doc "`apply(module, fun, args)` (or the test override of `module`)."
  def call(module, fun, args) when is_atom(module) and is_atom(fun) and is_list(args),
    do: apply(resolve(module), fun, args)

  defp resolve(module) do
    case Application.get_env(:reviewrelay, @key) do
      %{} = overrides -> Map.get(overrides, module, module)
      _ -> module
    end
  end

  @doc "Test helper: routes calls of `module` to `replacement` (global; use in `async: false` tests)."
  def put_override(module, replacement) do
    overrides = Application.get_env(:reviewrelay, @key) || %{}
    Application.put_env(:reviewrelay, @key, Map.put(overrides, module, replacement))
  end

  @doc "Test helper: removes all overrides."
  def clear_overrides, do: Application.delete_env(:reviewrelay, @key)
end
