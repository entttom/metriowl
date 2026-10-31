defmodule Revadra.Notifications.Ext do
  @moduledoc """
  Calls into the contract modules of other areas (Reviews publishing, AI drafts, Settings integrations, …).

  In an area's worktree those modules are stubs with fixed return values; calling them through `apply/3` keeps the
  compiler's type inference from treating a stub's current return value as the contract, so code written against
  the documented return values compiles without "clause will never match" warnings.

  Tests can substitute a contract module for the current process tree with `put_override/2` (a module exposing the
  same functions), e.g. to simulate a successful publish while the Reviews port is not merged yet.
  """

  @key :revadra_notifications_ext_overrides

  @doc "`apply(module, fun, args)` (or the test override of `module`)."
  def call(module, fun, args) when is_atom(module) and is_atom(fun) and is_list(args),
    do: apply(resolve(module), fun, args)

  defp resolve(module) do
    case Application.get_env(:revadra, @key) do
      %{} = overrides -> Map.get(overrides, module, module)
      _ -> module
    end
  end

  @doc "Test helper: routes calls of `module` to `replacement` (global; use in `async: false` tests)."
  def put_override(module, replacement) do
    overrides = Application.get_env(:revadra, @key) || %{}
    Application.put_env(:revadra, @key, Map.put(overrides, module, replacement))
  end

  @doc "Test helper: removes all overrides."
  def clear_overrides, do: Application.delete_env(:revadra, @key)
end
