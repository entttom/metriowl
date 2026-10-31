defmodule ReviewRelay.Reviews.Checks.AccessibleReview do
  @moduledoc """
  Filter check for rows that belong to a review (`review_id`): the review's app must be accessible to the actor.
  Admins and users with `access_all_apps` see every review (`app_ids: :all`).

      authorize_if ReviewRelay.Reviews.Checks.AccessibleReview
  """
  use Ash.Policy.FilterCheck

  @impl true
  def describe(_opts), do: "the review belongs to an app accessible to the actor"

  @impl true
  def filter(%ReviewRelay.Actor{app_ids: :all}, _context, _opts), do: true

  def filter(%ReviewRelay.Actor{app_ids: ids}, _context, _opts) when is_list(ids),
    do: Ash.Expr.expr(exists(review, app_id in ^ids))

  def filter(_actor, _context, _opts), do: false
end
