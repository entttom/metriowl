defmodule MetriOwl.Sales.Checks.DashboardCreate do
  @moduledoc """
  Create check of `SalesDashboard`: a user creates personal dashboards only for themselves (`user_id` = the actor's
  user); a team template (`user_id` `nil`) needs a tenant admin. API tokens never create dashboards.
  """
  use Ash.Policy.SimpleCheck

  @impl true
  def describe(_), do: "dashboard belongs to the actor, or is a team template created by an admin"

  @impl true
  def match?(
        %MetriOwl.Actor{kind: kind, user_id: user_id} = actor,
        %{changeset: %Ash.Changeset{action_type: :create} = cs},
        _opts
      )
      when kind in [:user, :api_token] and is_binary(user_id) do
    case Ash.Changeset.get_attribute(cs, :user_id) do
      nil -> MetriOwl.Actor.admin?(actor)
      ^user_id -> true
      _other -> false
    end
  end

  def match?(_actor, _context, _opts), do: false
end
