defmodule ReviewRelay.Public.LiveRevision do
  @moduledoc """
  "Something changed" signal for open pages (replaces the polling part of `src/components/LiveActions.tsx`).

  * `revision/1` – the opaque revision string of `GET /api/live` (JSON of `{updated, count}` for
    `reviews.updated_at`, `apps.updated_at`, `notifications.updated_at`, `review_label_assignments.created_at`).
  * `subscribe/1` / `broadcast/2` – PubSub topic `live:<tenant_id>`. Areas broadcast after changes that other open
    pages should pick up; LiveViews subscribe in `mount/3` (when connected) and reload on
    `{:live_changed, what}`. The `LiveRevision` JS hook (`assets/js/hooks/public.js`) polls `/api/live` as a
    fallback for pages without a subscription and sends `live_revision_changed` to the LiveView.
  """

  alias ReviewRelay.Tenancy

  @sources [
    {ReviewRelay.Reviews.Review, :updated_at},
    {ReviewRelay.Reviews.App, :updated_at},
    {ReviewRelay.Notifications.Notification, :updated_at},
    {ReviewRelay.Reviews.ReviewLabelAssignment, :created_at}
  ]

  @doc "PubSub topic of a tenant."
  def topic(tenant_id), do: "live:" <> tenant_id

  @doc "Subscribes the calling process to change notifications of the tenant."
  def subscribe(tenant_id), do: Phoenix.PubSub.subscribe(ReviewRelay.PubSub, topic(tenant_id))

  @doc "Tells subscribers of the tenant that `what` (e.g. `:reviews`) changed. Delivered as `{:live_changed, what}`."
  def broadcast(tenant_id, what \\ :any),
    do: Phoenix.PubSub.broadcast(ReviewRelay.PubSub, topic(tenant_id), {:live_changed, what})

  @doc "Revision string of the tenant (changes whenever one of the four tables changes)."
  def revision(tenant_id) do
    opts = Tenancy.system_opts(tenant_id)

    @sources
    |> Enum.map(fn {resource, column} ->
      updated = Ash.max!(resource, column, opts)
      %{updated: updated && DateTime.to_iso8601(updated), count: Ash.count!(resource, opts)}
    end)
    |> Jason.encode!()
  end
end
