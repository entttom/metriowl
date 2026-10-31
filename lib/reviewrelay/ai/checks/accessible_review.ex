defmodule ReviewRelay.AI.Checks.AccessibleReview do
  @moduledoc """
  Filter check for rows that belong to a review (`review_id` + `belongs_to :review`): the review's app must be
  accessible to the actor. Admins and users with `access_all_apps` see every row.

      authorize_if ReviewRelay.AI.Checks.AccessibleReview
  """
  use Ash.Policy.FilterCheck

  @impl true
  def describe(_opts), do: "the review's app is accessible to the actor"

  @impl true
  def filter(%ReviewRelay.Actor{app_ids: :all}, _context, _opts), do: true

  def filter(%ReviewRelay.Actor{app_ids: ids}, _context, _opts) when is_list(ids),
    do: Ash.Expr.expr(exists(review, app_id in ^ids))

  def filter(_actor, _context, _opts), do: false
end
