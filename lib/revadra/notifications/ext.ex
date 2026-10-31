defmodule Revadra.Notifications.Ext do
  @moduledoc """
  Calls into the contract modules of other areas (Reviews publishing, AI drafts, Settings integrations, …).
  In an area's worktree those modules are stubs with fixed return values; calling them through `apply/3` keeps the
  compiler's type inference from treating a stub's current return value as the contract, so code written against
  the documented return values compiles without "clause will never match" warnings.
  """

  @doc "`apply(module, fun, args)`."
  def call(module, fun, args) when is_atom(module) and is_atom(fun) and is_list(args), do: apply(module, fun, args)
end
