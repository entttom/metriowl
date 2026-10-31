defmodule ReviewRelay.Settings.Checks.OwnOnboardingFlag do
  @moduledoc "A tenant member creates a personal onboarding flag (`user_id` = own user) in their own tenant."
  use Ash.Policy.SimpleCheck

  @impl true
  def describe(_), do: "actor creates a personal flag for themselves"

  @impl true
  def match?(%ReviewRelay.Actor{user_id: user_id} = actor, %{changeset: %Ash.Changeset{} = changeset} = context, _opts)
      when is_binary(user_id) do
    ReviewRelay.Policies.same_tenant?(actor, context) and Ash.Changeset.get_attribute(changeset, :user_id) == user_id
  end

  def match?(_actor, _context, _opts), do: false
end
