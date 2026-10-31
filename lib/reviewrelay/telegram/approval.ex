defmodule ReviewRelay.Telegram.Approval do
  @moduledoc """
  Submits a Telegram draft for admin approval instead of publishing it (port of src/lib/telegram-approval.ts).
  The decision itself is made by the publish handler (quality gate first, then the approval policies).
  """

  alias ReviewRelay.Notifications.{Core, Data}
  alias ReviewRelay.Telegram.API

  @doc "Draft and review → awaiting_approval, notify admins, edit the message, answer the callback, audit."
  def submit(ctx, draft, review, _app, user) do
    now = Data.now()

    Data.update!(ctx.tenant_id, draft, %{
      status: "awaiting_approval",
      approval_requested_by_user_id: user.id,
      approval_requested_at: now
    })

    Data.update!(ctx.tenant_id, Data.reload(ctx.tenant_id, review), %{status: "awaiting_approval"})
    Core.notify_approval_required(ctx.tenant_id, review, draft, user)

    callback = ctx.callback
    chat_id = callback |> get_in(["message", "chat", "id"]) |> to_string()
    message_id = get_in(callback, ["message", "message_id"])

    text =
      "<b>Zur Admin-Freigabe eingereicht</b>\n\n#{API.escape(draft.body)}\n\nEs wurde noch nichts an Apple gesendet."

    if chat_id != "" and message_id do
      case API.edit_message(ctx.tenant_id, ctx.bot, chat_id, message_id, text) do
        {:ok, _} -> :ok
        _ -> API.send_message(ctx.tenant_id, ctx.bot, chat_id, text)
      end
    end

    _ = API.answer_callback(ctx.tenant_id, ctx.bot, callback["id"], "Zur Freigabe eingereicht")

    ReviewRelay.Audit.log(ctx.tenant_id, "review.approval_requested",
      entity_type: "review",
      entity_id: review.id,
      user_id: user.id,
      actor: "telegram:#{get_in(callback, ["from", "id"]) || "unknown"}",
      detail: %{draftId: draft.id, versionNumber: draft.version_number}
    )
  end
end
