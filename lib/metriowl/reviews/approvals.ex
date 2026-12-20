defmodule MetriOwl.Reviews.Approvals do
  @moduledoc "Drafts awaiting approval (owner: Reviews)."

  require Ash.Query

  alias MetriOwl.Actor
  alias MetriOwl.Reviews.ReviewDraft
  alias MetriOwl.Tenancy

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

  @doc """
  Waiting approvals for the compact overview of the API: `%{pending, top}` with the drafts awaiting approval (review
  and app still exist, accessible apps only) and the `:limit` (3) longest waiting ones, oldest request first, each
  with its review and app loaded. Options: `:app_id` (one app), `:app_ids` (several apps, wins over `:app_id`),
  `:limit`. Admins only (who decide approvals in the
  web); `nil` for everybody else.
  """
  def summary(actor, opts \\ [])

  def summary(%Actor{role: "admin"} = actor, opts) do
    app_ids = Keyword.get(opts, :app_ids) || (Keyword.get(opts, :app_id) && [Keyword.get(opts, :app_id)])
    limit = max(1, Keyword.get(opts, :limit, 3))
    ash_opts = Tenancy.opts(actor)

    base =
      ReviewDraft
      |> Ash.Query.filter(status == "awaiting_approval" and exists(review, exists(app, true)))
      |> then(&if(app_ids, do: Ash.Query.filter(&1, exists(review, app_id in ^app_ids)), else: &1))

    top =
      base
      |> Ash.Query.sort(approval_requested_at: :asc_nils_last, id: :asc)
      |> Ash.Query.limit(limit)
      |> Ash.Query.load(review: :app)
      |> Ash.read!(ash_opts)

    %{pending: Ash.count!(base, ash_opts), top: top}
  end

  def summary(_actor, _opts), do: nil
end
