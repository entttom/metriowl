defmodule ReviewRelay.Reviews.Publishing do
  @moduledoc """
  Publishing a draft to the store (owner: Reviews). Used by the web workspace, approvals, Telegram, Slack/Teams and
  the REST API. Port of `/api/reviews/web/publish` and `publishReviewResponse`/`reconcilePublishAttempts` of
  `src/lib/appstore.ts`:

  quality gate → approval decision → (non-admin needing approval: `awaiting_approval` + notification) → warning
  without acknowledgement / block without admin override → quality-gate page → claim `edit_version` → store call
  with a `review_publish_attempts` marker → draft `submitted`, review `published` / `pending_publish`.
  """

  require Ash.Query
  require Logger

  alias ReviewRelay.Actor
  alias ReviewRelay.Auth.Access
  alias ReviewRelay.Reviews.{AppStore, Collaboration, Deps, Feedback, GooglePlay, QualityGate, Records}
  alias ReviewRelay.Reviews.{Review, ReviewDraft, ReviewPublishAttempt}
  alias ReviewRelay.Tenancy
  alias ReviewRelay.UserError

  @events %{
    "web" => "review.web_published",
    "api" => "review.api_published",
    "telegram" => "review.submitted",
    "collaboration" => "review.collaboration_published"
  }

  @doc """
  Publishes `draft_id` of `review_id`. `actor` is the acting `%ReviewRelay.Actor{}` (nil for Telegram/Slack where
  `opts[:actor_label]` names the actor). Options: `:skip_quality_gate`, `:acknowledge_warning`, `:override_reason`
  (admin override of a blocking gate), `:source` ("web" | "telegram" | "api" | "collaboration"), `:edit_version`,
  `:user_id` (audit user and draft approver for Slack/Teams, whose `actor` is nil), `:quality_gate_id` (API audit).

  Returns `{:ok, %{state: review_status, store_state: store_state | nil, response_id: id | nil, approval: map}}`:
  `state` is the review status ("published", "pending_publish" or "awaiting_approval"), `store_state` the store's
  response state ("PUBLISHED", "PENDING_PUBLISH"; nil while awaiting approval), `approval` the approval decision in
  the TS shape (see `approval_json/1`). The draft and review updates and the audit event of the source
  (`review.web_published`, `review.api_published`, `review.submitted`, `review.collaboration_published`) are already
  written; callers must not repeat them. Errors: `{:error, %ReviewRelay.UserError{} | :quality_gate_warning |
  :quality_gate_block}`.
  """
  def publish_draft(tenant_id, actor, review_id, draft_id, opts \\ []) do
    case publish(tenant_id, actor, review_id, draft_id, opts) do
      {:ok, %{data: data}} -> {:ok, data}
      {:quality_gate, %{status: "warning"}} -> {:error, :quality_gate_warning}
      {:quality_gate, _gate} -> {:error, :quality_gate_block}
      {:error, %{text: {de, en}, detail: detail}} -> {:error, user_error(de, en, detail)}
    end
  end

  defp user_error(de, en, nil), do: UserError.new(de, en)
  defp user_error(de, en, {dde, den}), do: UserError.new(de <> " " <> dde, en <> " " <> den)

  @doc """
  Same flow as `publish_draft/5` with full feedback for the web UI: `{:ok, feedback}`, `{:error, feedback}` (see
  `ReviewRelay.Reviews.Feedback`) or `{:quality_gate, gate}` when the user must review the gate result first.
  """
  def publish(tenant_id, actor, review_id, draft_id, opts \\ []) do
    sys = Tenancy.system_opts(tenant_id)
    draft = draft_id && Ash.get!(ReviewDraft, draft_id, Keyword.put(sys, :error?, false))

    with :ok <- found(draft, {"Der Entwurf wurde nicht gefunden.", "The draft was not found."}),
         :ok <- same_review(draft, review_id),
         :ok <- can_publish(actor),
         :ok <- publishable(draft),
         {:ok, review, app} <- load(tenant_id, actor, draft.review_id),
         :ok <- can_work(tenant_id, actor, review),
         :ok <- version(review, opts[:edit_version]) do
      run(tenant_id, actor, review, app, draft, opts)
    end
  end

  defp found(nil, text), do: Feedback.error(text, status: 404)
  defp found(_record, _text), do: :ok

  defp same_review(_draft, nil), do: :ok
  defp same_review(%{review_id: id}, id), do: :ok

  defp same_review(_draft, _id),
    do: Feedback.error({"Der Entwurf wurde nicht gefunden.", "The draft was not found."}, status: 404)

  defp can_publish(nil), do: :ok

  defp can_publish(%Actor{} = actor) do
    if Access.can_publish_reviews?(actor),
      do: :ok,
      else:
        Feedback.error(
          {"Du hast keine Berechtigung, Antworten zu veröffentlichen.",
           "You do not have permission to publish responses."},
          status: 403
        )
  end

  defp publishable(%{status: status}) when status in ["draft", "awaiting_approval"], do: :ok

  defp publishable(%{status: status}) do
    Feedback.error({"Dieser Entwurf kann nicht mehr veröffentlicht werden.", "This draft can no longer be published."},
      detail: {"Aktueller Status: #{status}", "Current status: #{status}"},
      status: 409
    )
  end

  defp load(tenant_id, nil, review_id) do
    review = Records.get_review(tenant_id, review_id)
    app = review && Records.get_app(tenant_id, review.app_id)

    if review && app,
      do: {:ok, review, app},
      else:
        Feedback.error({"Der zugehörige Review wurde nicht gefunden.", "The associated review was not found."},
          status: 404
        )
  end

  defp load(_tenant_id, %Actor{} = actor, review_id) do
    case Records.review_and_app(actor, review_id) do
      {:ok, review, app} ->
        {:ok, review, app}

      _ ->
        Feedback.error({"Der zugehörige Review wurde nicht gefunden.", "The associated review was not found."},
          status: 404
        )
    end
  end

  defp can_work(_tenant_id, nil, _review), do: :ok

  defp can_work(tenant_id, actor, review) do
    if Collaboration.user_can_work_on_review?(tenant_id, actor, review),
      do: :ok,
      else:
        Feedback.error({"Dieser Review ist dir nicht zugewiesen.", "This review is not assigned to you."},
          detail:
            {"Nur der zugewiesene Bearbeiter oder ein Admin kann die Antwort weiterbearbeiten.",
             "Only the assigned editor or an admin can continue working on the response."},
          status: 409
        )
  end

  defp version(_review, nil), do: :ok
  defp version(%{edit_version: v}, v), do: :ok

  defp version(_review, _expected) do
    Feedback.error({"Der Review wurde inzwischen geändert.", "The review has been changed in the meantime."},
      detail:
        {"Die Ansicht wird aktualisiert. Bitte danach prüfen, ob wirklich diese Entwurfsversion verwendet werden soll.",
         "The view is being refreshed. Please then check whether this draft version should really be used."},
      status: 409
    )
  end

  defp label(actor, opts), do: opts[:actor_label] || Records.actor_label(actor)

  defp run(tenant_id, actor, review, app, draft, opts) do
    actor_label = label(actor, opts)
    role = actor && actor.role
    gate = gate(tenant_id, review, draft, actor_label, opts)
    approval = approval(tenant_id, review, draft, role)
    for_approval? = approval.required and actor != nil and role != "admin"
    override_reason = opts[:override_reason]

    cond do
      gate && not for_approval? && gate.status == "warning" && !opts[:acknowledge_warning] ->
        {:quality_gate, gate}

      gate && not for_approval? && gate.status == "block" && override_reason in [nil, ""] && !opts[:override] ->
        {:quality_gate, gate}

      gate && not for_approval? && gate.status == "block" && role != "admin" ->
        Feedback.error(
          {"Nur ein Admin darf ein blockierendes Quality Gate übersteuern.",
           "Only an admin may override a blocking quality gate."},
          status: 403
        )

      true ->
        with :ok <- maybe_override(tenant_id, actor, gate, for_approval?, override_reason, actor_label),
             {:ok, expected} <- claim(tenant_id, review, opts[:edit_version]) do
          if for_approval?,
            do: submit_for_approval(tenant_id, actor, review, app, draft, gate, approval, expected, actor_label),
            else: store_publish(tenant_id, actor, review, app, draft, gate, approval, expected, actor_label, opts)
        end
    end
  end

  defp gate(tenant_id, review, draft, actor_label, opts) do
    if opts[:skip_quality_gate] do
      nil
    else
      {:ok, gate} = QualityGate.run(tenant_id, review, draft, actor: actor_label, draft_id: draft.id)
      gate
    end
  end

  defp approval(tenant_id, review, draft, role) do
    case Deps.approval_policies().decide(tenant_id, review, draft, role) do
      %{required: required} = decision -> Map.put(decision, :required, required == true)
      _ -> %{required: false, policy_id: nil, reason: nil}
    end
  end

  @doc """
  The approval decision of `ReviewRelay.Notifications.ApprovalPolicies.decide/4` (`required`, `policy_id`, `reason` =
  name of the matching policy) in the shape of the TS `approvalDecision` (`requireAdmin`, `policyId`, `policyName`,
  `source` "policy" | "app_default") for audit details and API responses.
  """
  def approval_json(decision) when is_map(decision) do
    policy_id = decision[:policy_id]

    %{
      requireAdmin: decision[:required] == true,
      policyId: policy_id,
      policyName: if(policy_id, do: decision[:policy_name] || decision[:reason]),
      source: if(policy_id, do: "policy", else: "app_default")
    }
  end

  def approval_json(_decision), do: approval_json(%{})

  defp maybe_override(tenant_id, actor, %{status: "block"} = gate, false, reason, actor_label) when is_binary(reason) do
    case QualityGate.override(tenant_id, gate.id, actor && actor.user_id, reason, actor_label) do
      :ok -> :ok
      {:error, %UserError{de: de, en: en}} -> Feedback.error({de, en})
    end
  end

  defp maybe_override(_tenant_id, _actor, _gate, _for_approval, _reason, _label), do: :ok

  defp claim(tenant_id, review, expected) do
    expected = expected || review.edit_version

    case Records.claim_version(tenant_id, review.id, expected) do
      {:ok, _} ->
        {:ok, expected}

      :conflict ->
        Feedback.error(
          {"Ein anderer Benutzer bearbeitet diesen Review gerade.", "Another user is currently editing this review."},
          detail: {"Die Ansicht wird aktualisiert.", "The view is being refreshed."},
          status: 409
        )
    end
  end

  defp submit_for_approval(tenant_id, actor, review, _app, draft, gate, approval, expected, actor_label) do
    now = Records.now()

    Records.update!(tenant_id, draft, %{
      status: "awaiting_approval",
      approval_requested_by_user_id: actor.user_id,
      approval_requested_at: now
    })

    {:ok, updated} = Records.claim_version(tenant_id, review.id, expected + 1, %{status: "awaiting_approval"})
    Deps.notifications().notify_approval_required(tenant_id, updated, draft, actor.user)

    ReviewRelay.Audit.log(tenant_id, "review.approval_requested",
      entity_type: "review",
      entity_id: review.id,
      user_id: actor.user_id,
      actor: actor_label,
      detail: %{
        draftId: draft.id,
        versionNumber: draft.version_number,
        qualityGate: (gate && gate.status) || "pass",
        approval: approval_json(approval)
      }
    )

    gate_status = (gate && gate.status) || "pass"
    rule = approval[:reason]

    detail =
      if gate_status == "block",
        do:
          {"Quality Gate: blockiert. Der Admin muss den Entwurf ändern oder die Sperre begründet übersteuern.",
           "Quality gate: blocked. The admin must change the draft or override the block with a justification."},
        else:
          {"Quality Gate: #{gate_status}. Freigaberegel: #{rule || "App-Standard"}. Es wurde noch nichts veröffentlicht.",
           "Quality gate: #{gate_status}. Approval rule: #{rule || "app default"}. Nothing has been published yet."}

    Feedback.ok(
      {"Antwort Version #{draft.version_number} wurde zur Admin-Freigabe eingereicht.",
       "Response version #{draft.version_number} was submitted for admin approval."},
      detail: detail,
      data: %{
        state: "awaiting_approval",
        store_state: nil,
        response_id: nil,
        draft_id: draft.id,
        review_id: review.id,
        approval: approval_json(approval)
      }
    )
  end

  defp store_publish(tenant_id, actor, review, app, draft, gate, approval, expected, actor_label, opts) do
    source = opts[:source] || "web"

    case send_to_store(tenant_id, review, app, draft.body, draft_id: draft.id, actor: actor_label) do
      {:ok, response} ->
        now = Records.now()
        state = get_in(response, ["attributes", "state"]) || "PENDING_PUBLISH"
        status = if state == "PUBLISHED", do: "published", else: "pending_publish"
        approver = approver(actor, opts)

        Records.update!(tenant_id, draft, %{
          status: "submitted",
          approved_by_user_id: approver || draft.approved_by_user_id,
          approved_at: if(approver, do: now, else: draft.approved_at)
        })

        current = Records.get_review(tenant_id, review.id)

        review_changes = %{
          status: status,
          published_response_id: response["id"],
          published_response_body: draft.body,
          published_response_state: state,
          error: nil,
          edit_version: max(current.edit_version, expected + 1)
        }

        # Telegram and Slack/Teams also clear a snooze (TS review-service.ts, collaboration.ts).
        review_changes =
          if source in ["telegram", "collaboration"],
            do: Map.put(review_changes, :snoozed_until, nil),
            else: review_changes

        Records.update_review!(tenant_id, current, review_changes)

        gate_status = (gate && gate.status) || "skipped"
        approval_map = approval_json(approval)

        audit_publish(tenant_id, source, %{
          review: review,
          draft: draft,
          actor: actor,
          actor_label: actor_label,
          opts: opts,
          response_id: response["id"],
          state: state,
          approval: approval_map,
          gate_status: gate_status
        })

        store = if review.source == "google_play", do: "Google Play", else: "Apple"
        rule_de = if approval[:reason], do: " · Freigaberegel: #{approval[:reason]}", else: ""
        rule_en = if approval[:reason], do: " · Approval rule: #{approval[:reason]}", else: ""

        text =
          if state == "PUBLISHED",
            do:
              {"Antwort Version #{draft.version_number} wurde veröffentlicht.",
               "Response version #{draft.version_number} was published."},
            else:
              {"Antwort Version #{draft.version_number} wurde an #{store} gesendet.",
               "Response version #{draft.version_number} was sent to #{store}."}

        {demo_de, demo_en} =
          if ReviewRelay.DemoMode.simulated_response?(response["id"]),
            do:
              {" · Demo: simuliert, nichts wurde an #{store} gesendet",
               " · Demo: simulated, nothing was sent to #{store}"},
            else: {"", ""}

        Feedback.ok(text,
          detail:
            {"Quality Gate: #{gate_status} · #{store}-Status: #{state}#{rule_de}#{demo_de}",
             "Quality gate: #{gate_status} · #{store} status: #{state}#{rule_en}#{demo_en}"},
          data: %{
            state: status,
            response_id: response["id"],
            store_state: state,
            draft_id: draft.id,
            review_id: review.id,
            approval: approval_map
          }
        )

      {:error, message} ->
        Feedback.error({"Die Antwort konnte nicht veröffentlicht werden.", "The response could not be published."},
          detail: {message, message},
          status: 502
        )
    end
  end

  # Web: admins approve with the publish (TS web route); API and Slack/Teams record the acting user; Telegram never.
  defp approver(actor, opts) do
    cond do
      opts[:source] == "telegram" -> nil
      opts[:user_id] -> opts[:user_id]
      opts[:source] == "api" and actor != nil -> actor.user_id
      actor != nil and actor.role == "admin" -> actor.user_id
      true -> nil
    end
  end

  # One audit event per publish, with the detail shape of the TS route of each source.
  defp audit_publish(tenant_id, "telegram", p) do
    ReviewRelay.Audit.log(tenant_id, "review.submitted",
      entity_type: "review",
      entity_id: p.review.id,
      actor: p.actor_label,
      detail: %{appleResponseId: p.response_id, appleState: p.state}
    )
  end

  defp audit_publish(tenant_id, "collaboration", p) do
    ReviewRelay.Audit.log(tenant_id, "review.collaboration_published",
      entity_type: "review",
      entity_id: p.review.id,
      user_id: p.opts[:user_id],
      actor: p.actor_label,
      detail: %{
        draftId: p.draft.id,
        versionNumber: p.draft.version_number,
        responseId: p.response_id,
        storeState: p.state
      }
    )
  end

  defp audit_publish(tenant_id, "api", p) do
    ReviewRelay.Audit.log(tenant_id, "review.api_published",
      entity_type: "review",
      entity_id: p.review.id,
      user_id: p.actor && p.actor.user_id,
      actor: p.actor_label,
      detail: %{
        draftId: p.draft.id,
        versionNumber: p.draft.version_number,
        responseId: p.response_id,
        state: p.state,
        approval: p.approval,
        qualityGateId: p.opts[:quality_gate_id]
      }
    )
  end

  defp audit_publish(tenant_id, source, p) do
    gate_status = p.gate_status

    ReviewRelay.Audit.log(tenant_id, Map.get(@events, source, "review.web_published"),
      entity_type: "review",
      entity_id: p.review.id,
      user_id: (p.actor && p.actor.user_id) || p.opts[:user_id],
      actor: p.actor_label,
      detail: %{
        draftId: p.draft.id,
        versionNumber: p.draft.version_number,
        responseId: p.response_id,
        storeState: p.state,
        source: p.review.source,
        approval: p.approval,
        qualityGate: gate_status,
        qualityGateWarningAcknowledged: gate_status == "warning" and p.opts[:acknowledge_warning] == true,
        qualityGateOverridden: gate_status == "block" and p.opts[:override_reason] not in [nil, ""]
      }
    )
  end

  @doc """
  Sends a response to the store (Apple POST create-or-replace, Google reply). With `:draft_id` a publish-attempt
  marker is written first (reconciliation after a lost local write) and removed again on errors. On errors the
  assignee and the app's admins are notified and `review.publish_failed` is audited. In demo mode the store answer is
  simulated (`ReviewRelay.DemoMode.simulated_store_response/1`). Returns `{:ok, response}` or `{:error, message}`.
  """
  def send_to_store(tenant_id, review, app, body, opts \\ []) do
    # Public demo: the store answer is simulated, nothing is sent to Apple or Google (ReviewRelay.DemoMode).
    if ReviewRelay.DemoMode.enabled?(),
      do: {:ok, ReviewRelay.DemoMode.simulated_store_response(body)},
      else: store_request(tenant_id, review, app, body, opts)
  end

  defp store_request(tenant_id, review, app, body, opts) do
    attempt =
      if opts[:draft_id] do
        Records.create!(tenant_id, ReviewPublishAttempt, %{
          review_id: review.id,
          draft_id: opts[:draft_id],
          actor: opts[:actor]
        })
      end

    result =
      if review.source == "google_play",
        do: GooglePlay.reply(tenant_id, review, body),
        else: AppStore.post_response(tenant_id, app, review, body)

    case result do
      {:ok, response} ->
        {:ok, response}

      {:error, reason} ->
        message = AppStore.error_text(reason)
        if attempt, do: Ash.destroy(attempt, Tenancy.system_opts(tenant_id))
        notify_publish_error(tenant_id, review, app, message)

        ReviewRelay.Audit.log(tenant_id, "review.publish_failed",
          entity_type: "review",
          entity_id: review.id,
          actor: "system",
          detail: %{source: review.source, message: String.slice(message, 0, 1000)}
        )

        {:error, message}
    end
  end

  defp notify_publish_error(tenant_id, review, app, message) do
    users = Collaboration.users_for_app(tenant_id, app.id)
    admins = Enum.filter(users, &(&1.role == "admin")) |> Enum.map(& &1.id)

    assigned =
      if review.assigned_user_id do
        case Ash.get(ReviewRelay.Accounts.User, review.assigned_user_id, Tenancy.system_opts(tenant_id, error?: false)) do
          {:ok, %{enabled: true, id: id}} -> [id]
          _ -> []
        end
      else
        []
      end

    for user_id <- Enum.uniq(assigned ++ admins) do
      Deps.notifications().notify_user(tenant_id, user_id, "publish_error",
        review_id: review.id,
        app_id: app.id,
        title: "Veröffentlichung fehlgeschlagen: #{app.name}",
        body: message,
        rating: review.rating
      )
    end

    :ok
  end

  @doc """
  Recovers "store accepted the response, local write failed": for publish attempts older than 2 minutes whose draft
  is still open, compares the store's current response with the draft body and, on an exact (trimmed) match, records
  the draft as submitted. Attempts older than 48 h or of closed drafts are pruned. Returns the number reconciled.
  """
  def reconcile_attempts(tenant_id, limit \\ 20) do
    sys = Tenancy.system_opts(tenant_id)
    now = DateTime.utc_now()
    cutoff = DateTime.add(now, -48 * 3600, :second)
    settled = DateTime.add(now, -120, :second)

    ReviewPublishAttempt
    |> Ash.Query.filter(created_at < ^cutoff or not exists(draft, status in ["draft", "awaiting_approval"]))
    |> Ash.bulk_destroy!(:destroy, %{}, Keyword.merge(sys, strategy: [:atomic, :stream], return_errors?: true))

    ReviewPublishAttempt
    |> Ash.Query.filter(created_at <= ^settled)
    |> Ash.Query.sort(created_at: :desc)
    |> Ash.Query.limit(limit)
    |> Ash.Query.load([:draft, :review])
    |> Ash.read!(sys)
    |> Enum.count(&reconcile_one(tenant_id, &1))
  end

  defp reconcile_one(tenant_id, %{draft: %ReviewDraft{status: status} = draft, review: %Review{} = review} = attempt)
       when status in ["draft", "awaiting_approval"] do
    with {:ok, remote} <- AppStore.get_review_response(tenant_id, review),
         body when is_binary(body) <- get_in(remote, ["attributes", "responseBody"]),
         true <- String.trim(body) == String.trim(draft.body) do
      state = get_in(remote, ["attributes", "state"]) || "PENDING_PUBLISH"

      {:ok, _} =
        ReviewRelay.Repo.transaction(fn ->
          Records.update!(tenant_id, draft, %{status: "submitted"})

          Records.update_review!(tenant_id, review, %{
            status: if(state == "PUBLISHED", do: "published", else: "pending_publish"),
            snoozed_until: nil,
            published_response_id: remote["id"],
            published_response_body: draft.body,
            published_response_state: state,
            error: nil
          })

          draft_id = draft.id

          ReviewPublishAttempt
          |> Ash.Query.filter(draft_id == ^draft_id)
          |> Ash.bulk_destroy!(
            :destroy,
            %{},
            Tenancy.system_opts(tenant_id, strategy: [:atomic, :stream], return_notifications?: true)
          )
        end)

      ReviewRelay.Audit.log(tenant_id, "review.publish_reconciled",
        entity_type: "review",
        entity_id: review.id,
        actor: "worker",
        detail: %{
          draftId: draft.id,
          versionNumber: draft.version_number,
          responseId: remote["id"],
          state: state,
          originalActor: attempt.actor
        }
      )

      true
    else
      {:error, reason} ->
        unless String.contains?(AppStore.error_text(reason), " 404"),
          do: Logger.warning("[worker] publish reconciliation check failed: #{AppStore.error_text(reason)}")

        false

      _ ->
        false
    end
  end

  defp reconcile_one(_tenant_id, _attempt), do: false
end
