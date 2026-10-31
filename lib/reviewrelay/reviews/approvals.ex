defmodule ReviewRelay.Reviews.Approvals do
  @moduledoc "Drafts awaiting approval (owner: Reviews)."

  require Ash.Query

  alias ReviewRelay.Actor
  alias ReviewRelay.Reviews.ReviewDraft
  alias ReviewRelay.Tenancy

  @doc """
  Number of drafts awaiting approval whose review and app still exist (navigation badge). Counts only reviews of
  apps the actor can access; non-admins get 0 (approvals are decided by admins).
  """
  def pending_count(%Actor{role: "admin"} = actor) do
    ReviewDraft
    |> Ash.Query.filter(status == "awaiting_approval" and exists(review, exists(app, true)))
    |> Ash.count!(Tenancy.opts(actor))
  rescue
    _ -> 0
  end

  def pending_count(_actor), do: 0
end
