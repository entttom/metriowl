defmodule ReviewRelay.Intelligence.Checks.ChangesetApp do
  @moduledoc """
  Write check: the app of the changed row is accessible to the actor. With `attribute:` the app id is read from the
  changeset (a missing app id never matches, so app-less rows stay admin-only); with `review:` the attribute holds a
  review id and the review's app is looked up.

      authorize_if {ReviewRelay.Intelligence.Checks.ChangesetApp, attribute: :app_id}
      authorize_if {ReviewRelay.Intelligence.Checks.ChangesetApp, review: :review_id}
  """
  use Ash.Policy.SimpleCheck
  require Ash.Query

  @impl true
  def describe(opts), do: "app of #{opts[:attribute] || opts[:review]} is accessible to the actor"

  @impl true
  def match?(%ReviewRelay.Actor{} = actor, %{changeset: %Ash.Changeset{} = changeset}, opts) do
    case app_id(changeset, opts) do
      app_id when is_binary(app_id) -> ReviewRelay.Actor.can_access_app?(actor, app_id)
      _ -> false
    end
  end

  def match?(_actor, _context, _opts), do: false

  defp app_id(changeset, opts) do
    cond do
      opts[:attribute] -> Ash.Changeset.get_attribute(changeset, opts[:attribute])
      opts[:review] -> review_app(changeset, Ash.Changeset.get_attribute(changeset, opts[:review]))
      true -> nil
    end
  end

  defp review_app(%{tenant: tenant}, review_id) when is_binary(review_id) and is_binary(tenant) do
    ReviewRelay.Reviews.Review
    |> Ash.Query.filter(id == ^review_id)
    |> Ash.Query.select([:app_id])
    |> Ash.read_one(actor: ReviewRelay.Actor.system(), tenant: tenant)
    |> case do
      {:ok, %{app_id: app_id}} -> app_id
      _ -> nil
    end
  end

  defp review_app(_changeset, _review_id), do: nil
end
