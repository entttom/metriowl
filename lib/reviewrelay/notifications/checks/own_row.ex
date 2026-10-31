defmodule ReviewRelay.Notifications.Checks.OwnRow do
  @moduledoc """
  Create/update/destroy check: the row belongs to the acting user (`user_id` of the record and of the changeset
  equal `actor.user_id`) inside the actor's own tenant. Reads use the filter `user_id == ^actor(:user_id)`.
  """
  use Ash.Policy.SimpleCheck

  @impl true
  def describe(_), do: "the row belongs to the actor"

  @impl true
  def match?(%ReviewRelay.Actor{user_id: user_id} = actor, %{changeset: %Ash.Changeset{} = changeset} = context, _opts)
      when is_binary(user_id) do
    ReviewRelay.Policies.same_tenant?(actor, context) and owned?(changeset, user_id)
  end

  def match?(_actor, _context, _opts), do: false

  defp owned?(%Ash.Changeset{action_type: :create} = changeset, user_id),
    do: Ash.Changeset.get_attribute(changeset, :user_id) == user_id

  defp owned?(%Ash.Changeset{data: data} = changeset, user_id),
    do: Map.get(data, :user_id) == user_id and Ash.Changeset.get_attribute(changeset, :user_id) == user_id
end
