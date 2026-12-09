defmodule MetriOwl.Support.Checks.HiddenRequested do
  @moduledoc """
  True when a read action was called with `include_hidden: true` (see `MetriOwl.Support.Preparations.ExcludeHidden`).
  Used as a policy condition so that only tenant admins (and the system actor, which bypasses the policies) can ask
  for hidden rows.
  """
  use Ash.Policy.SimpleCheck

  @impl true
  def describe(_), do: "the query asks for hidden rows"

  @impl true
  def match?(_actor, %{subject: %Ash.Query{} = query}, _opts),
    do: Ash.Query.get_argument(query, :include_hidden) == true

  def match?(_actor, %{query: %Ash.Query{} = query}, _opts), do: Ash.Query.get_argument(query, :include_hidden) == true
  def match?(_actor, _context, _opts), do: false
end
