defmodule ReviewRelay.Public.Checks.ReviewAccessible do
  @moduledoc """
  Create check: the `review_id` of the changeset names a review of an app the actor may access
  (`userCanAccessApp` of the Node.js version). Used for support hand-off links.
  """
  use Ash.Policy.SimpleCheck

  alias ReviewRelay.Actor

  @impl true
  def describe(_), do: "the review of the changeset belongs to an app the actor may access"

  @impl true
  def match?(%Actor{} = actor, %{changeset: %Ash.Changeset{} = changeset}, _opts) do
    review_id = Ash.Changeset.get_attribute(changeset, :review_id)

    with true <- Actor.tenant_member?(actor),
         true <- is_binary(review_id),
         {:ok, %{app_id: app_id}} <-
           Ash.get(
             ReviewRelay.Reviews.Review,
             review_id,
             ReviewRelay.Tenancy.system_opts(actor.tenant_id, not_found_error?: false)
           ) do
      Actor.can_access_app?(actor, app_id)
    else
      _ -> false
    end
  end

  def match?(_actor, _context, _opts), do: false
end
