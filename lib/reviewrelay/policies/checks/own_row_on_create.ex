defmodule ReviewRelay.Policies.Checks.OwnRowOnCreate do
  @moduledoc """
  Create check (security review finding 10): a user may only create rows attributed to themselves. Passes when the
  changeset's `attribute` (default `:user_id`) is nil or the actor's `user_id`; other action types pass (they have
  their own policies). Background work uses the system actor, which bypasses the policies.

      policy action_type(:create) do
        authorize_if {ReviewRelay.Policies.Checks.OwnRowOnCreate, attribute: :created_by_user_id}
      end
  """
  use Ash.Policy.SimpleCheck

  @impl true
  def describe(opts), do: "#{opts[:attribute] || :user_id} is the actor or empty"

  @impl true
  def match?(%ReviewRelay.Actor{user_id: user_id}, %{changeset: %Ash.Changeset{action_type: :create} = cs}, opts) do
    Ash.Changeset.get_attribute(cs, opts[:attribute] || :user_id) in [nil, user_id]
  end

  def match?(_actor, %{changeset: %Ash.Changeset{action_type: :create}}, _opts), do: false
  def match?(_actor, _context, _opts), do: true
end
