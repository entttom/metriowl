defmodule ReviewRelay.Notifications.DraftReady do
  @moduledoc """
  "AI draft ready" notifications (port of src/lib/draft-notifications.ts). Looks at the newest 500 drafts of the last
  24 hours created by a user with an `ai_*` source; a draft is notified once (dedupe: a `draft_ready` row of the same
  user and review created at or after the draft).

  The time window is new compared to the Node.js version: a draft whose notification was not created (event or app
  muted, every channel off, user disabled) was otherwise notified as soon as the setting changed, so re-enabling
  "AI draft ready" or unmuting an app flooded the user with notifications for old drafts.
  """

  require Ash.Query
  alias ReviewRelay.Notifications.{Core, Data, Notification}
  alias ReviewRelay.Reviews.ReviewDraft

  @window_hours 24

  @doc "Returns the number of drafts notified."
  def process(tenant_id, now \\ DateTime.utc_now()) do
    since = DateTime.add(now, -@window_hours, :hour)

    ReviewDraft
    |> Ash.Query.filter(
      not is_nil(created_by_user_id) and status not in ["manual_input", "consumed"] and created_at >= ^since
    )
    |> Ash.Query.sort(created_at: :desc)
    |> Ash.Query.limit(500)
    |> Ash.read!(Data.opts(tenant_id))
    |> Enum.filter(&String.starts_with?(to_string(&1.source), "ai_"))
    |> Enum.reduce(0, fn draft, generated ->
      if notified?(tenant_id, draft) do
        generated
      else
        case Data.review(tenant_id, draft.review_id) do
          nil ->
            generated

          review ->
            if Data.app(tenant_id, review.app_id) do
              Core.notify_draft_ready(tenant_id, review, draft)
              generated + 1
            else
              generated
            end
        end
      end
    end)
  end

  defp notified?(tenant_id, draft) do
    Notification
    |> Ash.Query.filter(
      user_id == ^draft.created_by_user_id and review_id == ^draft.review_id and type == "draft_ready" and
        created_at >= ^draft.created_at
    )
    |> Ash.Query.limit(1)
    |> Ash.read!(Data.opts(tenant_id))
    |> Kernel.!=([])
  end
end
