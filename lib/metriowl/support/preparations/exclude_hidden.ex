defmodule MetriOwl.Support.Preparations.ExcludeHidden do
  @moduledoc """
  Read preparation of the support resources with a `hidden` flag (shadow-banned installations, see design 8 of
  `add-in-app-support`): rows with `hidden = true` are filtered out unless the action is called with the argument
  `include_hidden: true`.

      Ash.Query.for_read(Conversation, :read, %{include_hidden: true}, opts)

  Everything that is not the explicit "blocked installations" view (notifications, feedback hub, AI, API lists,
  counters) keeps the default and never sees hidden rows. Asking for them needs a tenant admin or the system actor
  (`MetriOwl.Support.Checks.HiddenRequested` in the resource policies); the installation's own app endpoints run as
  the system actor and ask for them so a blocked user sees their own history.
  """
  use Ash.Resource.Preparation

  require Ash.Query

  @impl true
  def prepare(query, _opts, _context) do
    if Ash.Query.get_argument(query, :include_hidden) == true do
      query
    else
      Ash.Query.filter(query, hidden == false)
    end
  end
end
