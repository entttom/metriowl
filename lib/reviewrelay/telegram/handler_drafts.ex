defmodule ReviewRelay.Telegram.HandlerDrafts do
  @moduledoc """
  Draft actions of the Telegram bot (`createDraftAndSend`, `createManualInputRequest`, `sendManualDraft`, the
  discard/regen/shorter/friendly/edit/publish callbacks and text replies of src/lib/review-service.ts).

  Publishing follows the web publish route: stale check (the reviewer edited the review or another response was
  submitted after the draft) → quality gate → approval decision (linked non-admins only) → submit for admin
  approval, fail on block/warning, or publish without running the gate again.
  """

  require Ash.Query
  alias ReviewRelay.Notifications.{ApprovalPolicies, Data, Ext}
  alias ReviewRelay.Reviews.{ReviewDelivery, ReviewDraft}
  alias ReviewRelay.Telegram.{API, Approval, Authorization, Handler, ReviewMessages}
  import ReviewRelay.Telegram.ReviewMessages, only: [t: 3]
  import ReviewRelay.Telegram.Handler, only: [send!: 4, edit!: 4, answer: 3]

  @shorter "Make the response noticeably shorter and more concise while preserving the important meaning."
  @friendlier "Make the response warmer and friendlier while staying professional and factual."
  @regen "Generate a fresh alternative with different wording while keeping the same factual constraints."

  defp linked_user_id(ctx) do
    case Authorization.linked_user(ctx.tenant_id, ctx[:telegram_user_id]) do
      %{id: id} -> id
      _ -> nil
    end
  end

  @doc "Generates an AI draft (optionally with an instruction / previous draft) and sends it with the draft buttons."
  def create_draft_and_send(ctx, review_id, instruction, previous_draft) do
    review = Data.review(ctx.tenant_id, review_id)
    if is_nil(review), do: raise(Handler.ActionError, error: "Review not found", context: :generic)

    result =
      Ext.call(ReviewRelay.AI.Drafts, :generate, [
        ctx.tenant_id,
        review,
        [
          instruction: instruction,
          previous_draft: previous_draft && previous_draft.body,
          actor: "telegram:#{ctx[:telegram_user_id] || "unknown"}"
        ]
      ])

    body =
      case Handler.ok!(result, :openai) do
        %{body: body} when is_binary(body) and body != "" -> body
        _ -> raise Handler.ActionError, error: "OpenAI returned an empty response", context: :openai
      end

    draft_id = Ash.UUID.generate()
    de = ctx.de

    sent =
      send!(
        ctx,
        ctx.chat_id,
        "<b>#{t(de, "AI-Vorschlag", "AI draft")}</b>\n\n#{API.escape(body)}\n\n#{t(de, "Antworte mit Änderungswünschen oder verwende die Buttons.", "Reply with revision instructions or use the buttons.")}",
        ReviewMessages.draft_keyboard(draft_id, de)
      )

    Data.create!(
      ctx.tenant_id,
      ReviewDraft,
      Map.merge(
        %{id: draft_id, review_id: review.id, body: body, human_instruction: instruction, status: "draft"},
        telegram_ids(sent)
      )
    )

    Data.update!(ctx.tenant_id, Data.reload(ctx.tenant_id, review), %{
      status: "draft_ready",
      snoozed_until: nil,
      error: nil
    })

    ReviewRelay.Audit.log(ctx.tenant_id, "review.draft_created",
      entity_type: "review",
      entity_id: review.id,
      actor: "telegram",
      user_id: linked_user_id(ctx)
    )

    draft_id
  end

  defp telegram_ids(sent),
    do: %{telegram_message_id: to_string(sent["message_id"]), telegram_chat_id: to_string(get_in(sent, ["chat", "id"]))}

  @doc "Asks for the complete response text (force reply); records a `manual_input` placeholder draft."
  def create_manual_input_request(ctx, review_id, previous_draft) do
    de = ctx.de

    prompt =
      if previous_draft && previous_draft.body not in [nil, ""] do
        "<b>#{t(de, "Antwort bearbeiten", "Edit response")}</b>\n\n#{t(de, "Antworte auf diese Nachricht mit dem vollständigen neuen Antworttext. Er wird unverändert als Entwurf übernommen.", "Reply to this message with the complete replacement response. It will be used unchanged as the draft.")}\n\n<b>#{t(de, "Aktuell", "Current")}</b>\n#{API.escape(previous_draft.body)}"
      else
        "<b>#{t(de, "Direkte Antwort", "Direct reply")}</b>\n\n#{t(de, "Antworte auf diese Nachricht mit dem vollständigen Text, der öffentlich im App Store erscheinen soll. ReviewRelay verändert diesen Text nicht und zeigt ihn vor dem Veröffentlichen nochmals zur Freigabe.", "Reply to this message with the complete text that should appear publicly in the App Store. ReviewRelay will not alter it and will show it again for approval before publishing.")}"
      end

    sent = send!(ctx, ctx.chat_id, prompt, %{force_reply: true, selective: true})

    Data.create!(
      ctx.tenant_id,
      ReviewDraft,
      Map.merge(
        %{
          review_id: review_id,
          body: (previous_draft && previous_draft.body) || "",
          human_instruction: "manual-input",
          status: "manual_input"
        },
        telegram_ids(sent)
      )
    )
  end

  defp send_manual_draft(ctx, review_id, body) do
    de = ctx.de
    draft_id = Ash.UUID.generate()

    sent =
      send!(
        ctx,
        ctx.chat_id,
        "<b>#{t(de, "Antwortvorschau", "Response preview")}</b>\n\n#{API.escape(body)}\n\n#{t(de, "Dieser Text wird erst nach deiner Freigabe an Apple gesendet.", "This text will only be sent to Apple after your approval.")}",
        ReviewMessages.draft_keyboard(draft_id, de)
      )

    Data.create!(
      ctx.tenant_id,
      ReviewDraft,
      Map.merge(
        %{id: draft_id, review_id: review_id, body: body, human_instruction: "manual", status: "draft"},
        telegram_ids(sent)
      )
    )

    case Data.review(ctx.tenant_id, review_id) do
      nil -> :ok
      review -> Data.update!(ctx.tenant_id, review, %{status: "draft_ready", snoozed_until: nil, error: nil})
    end

    ReviewRelay.Audit.log(ctx.tenant_id, "review.manual_draft_created",
      entity_type: "review",
      entity_id: review_id,
      actor: "telegram",
      user_id: linked_user_id(ctx)
    )
  end

  defp draft!(ctx, draft_id) do
    case Data.draft(ctx.tenant_id, draft_id) do
      nil -> raise Handler.ActionError, error: "Draft not found", context: :generic
      draft -> draft
    end
  end

  def discard(ctx, draft_id) do
    draft = draft!(ctx, draft_id)
    Data.update!(ctx.tenant_id, draft, %{status: "discarded"})

    case Data.review(ctx.tenant_id, draft.review_id) do
      nil -> :ok
      review -> Data.update!(ctx.tenant_id, review, %{status: "notified"})
    end

    edit!(
      ctx,
      ctx.chat_id,
      ctx.message_id,
      "<b>#{t(ctx.de, "Entwurf verworfen", "Draft discarded")}</b>\n\n#{API.escape(draft.body)}"
    )

    answer(ctx, ctx.callback, t(ctx.de, "Verworfen", "Discarded"))
  end

  def revise(ctx, draft_id, kind) do
    draft = draft!(ctx, draft_id)

    instruction =
      case kind do
        :shorter -> @shorter
        :friendly -> @friendlier
        :regen -> @regen
      end

    create_draft_and_send(ctx, draft.review_id, instruction, draft)
    answer(ctx, ctx.callback, t(ctx.de, "Neue Variante erstellt", "New version created"))
  end

  def edit(ctx, draft_id) do
    draft = draft!(ctx, draft_id)
    create_manual_input_request(ctx, draft.review_id, draft)
    answer(ctx, ctx.callback, t(ctx.de, "Neuen Text eingeben", "Enter replacement text"))
  end

  # ------------------------------------------------------------------------------------------- publish

  def publish(ctx, draft_id) do
    draft = draft!(ctx, draft_id)
    de = ctx.de

    cond do
      draft.status in ["published", "submitted"] ->
        answer(ctx, ctx.callback, t(de, "Bereits an Apple gesendet", "Already sent to Apple"))

      draft.status not in ["draft", "awaiting_approval"] ->
        answer(
          ctx,
          ctx.callback,
          t(de, "Dieser Entwurf kann nicht mehr veröffentlicht werden", "This draft can no longer be published")
        )

      true ->
        {review, app} = Handler.review_and_app!(ctx, draft.review_id)

        case Ext.call(ReviewRelay.Reviews.Collaboration, :draft_stale_reason, [ctx.tenant_id, review, draft]) do
          nil -> publish_checked(ctx, draft, review, app)
          reason -> stale(ctx, review, reason)
        end
    end
  end

  defp stale(ctx, review, reason) do
    de = ctx.de

    answer(
      ctx,
      ctx.callback,
      t(de, "Entwurf veraltet – bitte neu erstellen", "Draft is outdated – please create a new one")
    )

    text =
      if reason in [:review_edited, :review_changed, "review_changed"],
        do:
          t(
            de,
            "Der Review wurde nach diesem Entwurf vom Verfasser geändert. Bitte einen neuen Entwurf erstellen und prüfen.",
            "The reviewer changed the review after this draft was written. Please create and check a new draft."
          ),
        else:
          t(
            de,
            "Für diesen Review wurde inzwischen eine andere Antwort gesendet. Bitte einen neuen Entwurf erstellen, falls die Antwort ersetzt werden soll.",
            "Another response has been sent for this review in the meantime. Please create a new draft if it should be replaced."
          )

    send!(ctx, ctx.chat_id, text, ReviewMessages.review_keyboard(review.id, de))
  end

  defp publish_checked(ctx, draft, review, app) do
    de = ctx.de
    actor = "telegram:#{ctx.from["id"] || "unknown"}"
    linked = Authorization.linked_user(ctx.tenant_id, ctx.from["id"])

    gate =
      Ext.call(ReviewRelay.Reviews.QualityGate, :run, [ctx.tenant_id, review, draft, [actor_label: actor]])
      |> Handler.ok!(:appstore)

    approval =
      if linked && linked.role != "admin",
        do: ApprovalPolicies.decide(ctx.tenant_id, review, draft, linked.role),
        else: nil

    cond do
      linked && approval && approval.required && draft.status == "awaiting_approval" ->
        answer(ctx, ctx.callback, t(de, "Bereits zur Freigabe eingereicht", "Already submitted for approval"))

      linked && approval && approval.required ->
        Approval.submit(ctx, draft, review, app, linked)

      true ->
        detail =
          (gate[:issues] || [])
          |> Enum.map_join(" | ", &to_string(Map.get(&1, :message) || Map.get(&1, "message") || ""))
          |> String.slice(0, 1800)

        case gate[:status] do
          "block" ->
            raise Handler.ActionError, error: "QUALITY_GATE_BLOCKED:#{gate[:id]}:#{detail}", context: :appstore

          "warning" ->
            raise Handler.ActionError, error: "QUALITY_GATE_WARNING:#{gate[:id]}:#{detail}", context: :appstore

          _ ->
            do_publish(ctx, draft, actor)
        end
    end
  end

  defp do_publish(ctx, draft, actor) do
    de = ctx.de

    result =
      Ext.call(ReviewRelay.Reviews.Publishing, :publish_draft, [
        ctx.tenant_id,
        nil,
        draft.review_id,
        draft.id,
        [skip_quality_gate: true, actor_label: actor, source: "telegram"]
      ])
      |> Handler.ok!(:appstore)

    state = result[:state] || "PENDING_PUBLISH"
    Data.update!(ctx.tenant_id, Data.reload(ctx.tenant_id, draft), %{status: "submitted"})

    case Data.review(ctx.tenant_id, draft.review_id) do
      nil ->
        :ok

      review ->
        Data.update!(ctx.tenant_id, review, %{
          status: if(state == "PUBLISHED", do: "published", else: "pending_publish"),
          snoozed_until: nil,
          published_response_id: result[:response_id],
          published_response_body: draft.body,
          published_response_state: state,
          error: nil
        })
    end

    edit!(
      ctx,
      ctx.chat_id,
      ctx.message_id,
      "<b>#{t(de, "An App Store Connect gesendet", "Sent to App Store Connect")}</b> (#{API.escape(state)})\n\n#{API.escape(draft.body)}"
    )

    answer(
      ctx,
      ctx.callback,
      if(state == "PUBLISHED",
        do: t(de, "Veröffentlicht", "Published"),
        else: t(de, "An Apple gesendet", "Sent to Apple")
      )
    )

    ReviewRelay.Audit.log(ctx.tenant_id, "review.submitted",
      entity_type: "review",
      entity_id: draft.review_id,
      actor: actor,
      detail: %{appleResponseId: result[:response_id], appleState: state}
    )
  end

  # ------------------------------------------------------------------------------------------- replies

  @doc "Text reply to a bot message: a review message → AI draft with instruction; a draft prompt → manual text or revision."
  def reply(ctx, replied_message_id, text) do
    chat = ctx.chat_id

    delivery =
      ReviewDelivery
      |> Ash.Query.filter(telegram_chat_id == ^chat and telegram_message_id == ^replied_message_id)
      |> Ash.Query.limit(1)
      |> Ash.read_one!(Data.opts(ctx.tenant_id))

    if delivery do
      create_draft_and_send(ctx, delivery.review_id, text, nil)
    else
      previous =
        ReviewDraft
        |> Ash.Query.filter(telegram_chat_id == ^chat and telegram_message_id == ^replied_message_id)
        |> Ash.Query.limit(1)
        |> Ash.read_one!(Data.opts(ctx.tenant_id))

      cond do
        is_nil(previous) ->
          :ok

        previous.status == "manual_input" ->
          Data.update!(ctx.tenant_id, previous, %{status: "consumed"})
          send_manual_draft(ctx, previous.review_id, text)

        true ->
          create_draft_and_send(ctx, previous.review_id, text, previous)
      end
    end
  end
end
