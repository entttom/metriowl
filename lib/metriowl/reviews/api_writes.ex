defmodule MetriOwl.Reviews.APIWrites do
  @moduledoc """
  Writing operations of the review API (`MetriOwl.Reviews.APIOperations`). Each one calls the same domain function
  as the web UI (`Actions`, `Bulk`, `InboxZero`, `Workspace`, `Publishing`, `Tools`, `SavedViews`, `Templates`,
  `Labels`), so role, app access, assignment, approval rules, quality gate and demo mode apply unchanged. On top of
  that the API checks the finer permissions of the credential: taking over or releasing a colleague's review and
  assigning others needs `reviews:manage`, publishing directly as an admin and overriding a blocking quality gate need
  `reviews:publish`.
  """

  alias MetriOwl.{Actor, Tenancy, UserError}
  alias MetriOwl.Public.APIJSON
  alias MetriOwl.Reviews.{Actions, APIReads, APISupport, Bulk, Context, DetailRequests, InboxZero, Labels}
  alias MetriOwl.Reviews.{Publishing, ReviewDraft, SavedViews, Templates, Tools, WorkQueue, Workspace}

  # ------------------------------------------------------------------------------------------------ assignment

  @doc false
  def claim(%Actor{} = actor, %{"id" => id} = input) do
    with {:ok, review, app} <- APISupport.writable(actor, id) do
      actor.tenant_id
      |> Actions.assign(actor, review, app, :claim,
        expected_version: APISupport.edit_version(input, review),
        takeover?: APISupport.takeover?(actor)
      )
      |> assign_result(actor, review)
    end
  end

  @doc false
  def release(%Actor{} = actor, %{"id" => id} = input) do
    with {:ok, review, app} <- APISupport.writable(actor, id) do
      actor.tenant_id
      |> Actions.assign(actor, review, app, :release,
        expected_version: APISupport.edit_version(input, review),
        takeover?: APISupport.takeover?(actor)
      )
      |> assign_result(actor, review)
    end
  end

  @doc false
  def assign(%Actor{} = actor, %{"id" => id} = input) do
    with {:ok, review, app} <- APISupport.writable(actor, id) do
      actor.tenant_id
      |> Actions.assign(actor, review, app, :assign,
        assigned_user_id: APISupport.blank(input["assignedUserId"]),
        expected_version: APISupport.edit_version(input, review)
      )
      |> assign_result(actor, review)
    end
  end

  defp assign_result({:ok, result}, _actor, review),
    do:
      {:ok,
       %{
         review_id: review.id,
         changed: result.changed,
         assigned_user_id: result.assigned_user_id,
         assigned_at: result.assigned_at,
         edit_version: result.edit_version
       }}

  defp assign_result({:error, reason}, actor, _review), do: assign_error(reason, actor)

  defp assign_error(:forbidden, _actor),
    do:
      APISupport.forbidden("Du hast keine Berechtigung, Reviews zuzuweisen.", "You are not allowed to assign reviews.")

  defp assign_error(reason, %Actor{role: "admin"}) when reason in [:already_assigned, :not_own] do
    {:error,
     {:status, 403, "missing_permission",
      UserError.new(
        "Reviews anderer Bearbeiter übernehmen oder freigeben braucht die Berechtigung reviews:manage.",
        "Taking over or releasing a colleague's review needs the reviews:manage permission."
      ), %{requiredPermissions: ["reviews:manage"], missingPermissions: ["reviews:manage"]}}}
  end

  defp assign_error(:already_assigned, _actor),
    do:
      APISupport.forbidden(
        "Dieser Review ist bereits einem anderen Bearbeiter zugewiesen. Bitte einen Admin um Umverteilung bitten.",
        "This review is already assigned to another editor. Please ask an admin to reassign it."
      )

  defp assign_error(:not_own, _actor),
    do:
      APISupport.forbidden(
        "Nur der zugewiesene Bearbeiter oder ein Admin kann die Zuweisung aufheben.",
        "Only the assigned editor or an admin can release the assignment."
      )

  defp assign_error(:admin_only, _actor),
    do:
      APISupport.forbidden(
        "Nur Admins können Reviews anderen Benutzern zuweisen.",
        "Only admins can assign reviews to other users."
      )

  defp assign_error(:invalid_assignee, _actor),
    do: {:error, {:validation, %{"assignedUserId" => "must be an enabled editor or admin with access to the app"}}}

  defp assign_error(:conflict, _actor), do: conflict()

  defp conflict do
    {:error,
     {:status, 409, "conflict",
      UserError.new(
        "Der Review wurde zwischenzeitlich von jemand anderem geändert. Bitte neu laden und erneut versuchen.",
        "The review was changed by someone else in the meantime. Please reload and try again."
      )}}
  end

  # ------------------------------------------------------------------------------------------------ status, snooze

  @doc false
  def set_status(%Actor{} = actor, %{"id" => id, "status" => status}) do
    action = if status == "ignored", do: "ignore", else: "no_reply"
    decide(actor, id, action, [])
  end

  @doc false
  def snooze(%Actor{} = actor, %{"id" => id} = input) do
    now = DateTime.utc_now()

    case input["until"] && DateTime.from_iso8601(input["until"]) do
      {:ok, until, _} ->
        cond do
          DateTime.compare(until, now) != :gt ->
            {:error, {:validation, %{"until" => "must be in the future"}}}

          DateTime.diff(until, now, :second) > 720 * 3600 ->
            {:error, {:validation, %{"until" => "must be at most 30 days ahead"}}}

          true ->
            decide(actor, id, "snooze", snooze_until: until)
        end

      _ ->
        if is_integer(input["hours"]),
          do: decide(actor, id, "snooze", snooze_hours: input["hours"]),
          else: {:error, {:validation, %{"until" => "until or hours is required"}}}
    end
  end

  @doc false
  def unsnooze(%Actor{} = actor, %{"id" => id}), do: decide(actor, id, "unsnooze", [])

  @doc false
  def reopen(%Actor{} = actor, %{"id" => id}) do
    with {:ok, review, _app} <- APISupport.writable(actor, id),
         :ok <- decision_permitted(actor, review, "reopen") do
      case InboxZero.reopen(actor.tenant_id, actor, review.id) do
        :ok -> current_review(actor, review.id)
        {:error, %UserError{} = error} -> {:error, error}
        {:error, :not_found} -> {:error, :not_found}
      end
    end
  end

  # ------------------------------------------------------------------------------------------------ notes

  @doc false
  def add_note(%Actor{} = actor, %{"id" => id, "body" => body}) do
    with {:ok, review, _app} <- APISupport.writable(actor, id) do
      actor
      |> Workspace.add_note(review.id, body)
      |> APISupport.feedback(created: true, extra: %{review_id: review.id})
    end
  end

  @doc false
  def inbox_decide(%Actor{} = actor, %{"reviewId" => id, "action" => action} = input) do
    decide(actor, id, action, snooze_hours: input["snoozeHours"])
  end

  defp decide(actor, id, action, opts) do
    with {:ok, review, _app} <- APISupport.writable(actor, id),
         :ok <- decision_permitted(actor, review, action) do
      opts = Keyword.put(opts, :takeover?, APISupport.takeover?(actor))

      case InboxZero.apply(actor.tenant_id, actor, review.id, action, opts) do
        :ok -> current_review(actor, review.id)
        {:error, %UserError{} = error} -> {:error, error}
        {:error, :already_assigned} -> assign_error(:already_assigned, actor)
        {:error, :not_found} -> {:error, :not_found}
        {:error, _} -> {:error, {:validation, %{"action" => "is invalid"}}}
      end
    end
  end

  defp decision_permitted(actor, review, action) do
    cond do
      not Actor.editor?(actor) ->
        APISupport.forbidden("Keine Berechtigung.", "No permission.")

      action == "claim" ->
        :ok

      not InboxZero.decision_permitted?(actor, review) ->
        APISupport.forbidden(
          "Dieser Review ist einem anderen Bearbeiter zugewiesen. Nur der zugewiesene Bearbeiter oder ein Admin kann darüber entscheiden.",
          "This review is assigned to another editor. Only the assigned editor or an admin can decide on it."
        )

      true ->
        :ok
    end
  end

  defp current_review(actor, review_id) do
    case APISupport.readable(actor, review_id) do
      {:ok, review, _app} ->
        review =
          Ash.load!(review, [:app, :assigned_user, :triage_state, label_assignments: :label], Tenancy.opts(actor))

        {:ok, APISupport.review(review)}

      error ->
        error
    end
  end

  # ------------------------------------------------------------------------------------------------ labels, priority

  @doc false
  def set_label(%Actor{} = actor, %{"id" => id, "labelId" => label_id} = input) do
    mode = if input["mode"] == "remove", do: :remove, else: :add

    with {:ok, review, _app} <- APISupport.writable(actor, id),
         :ok <- APISupport.ensure_work(actor, review),
         :ok <- label_available(actor, label_id) do
      actor |> Tools.set_label(review.id, label_id, mode) |> APISupport.feedback()
    end
  end

  defp label_available(actor, label_id) do
    case Labels.get(actor.tenant_id, label_id) do
      %{enabled: true} ->
        :ok

      _ ->
        {:error, UserError.new("Das ausgewählte Label ist nicht verfügbar.", "The selected label is not available.")}
    end
  end

  @doc false
  def set_priority(%Actor{} = actor, %{"id" => id, "priority" => priority}) do
    with {:ok, review, _app} <- APISupport.writable(actor, id),
         :ok <- APISupport.ensure_work(actor, review) do
      case Actions.set_priority(actor.tenant_id, actor, review, priority) do
        {:ok, result} -> {:ok, %{review_id: review.id, priority: priority, changed: result.changed}}
        {:error, _} -> APISupport.forbidden("Keine Berechtigung.", "No permission.")
      end
    end
  end

  # ------------------------------------------------------------------------------------------------ bulk

  @doc false
  def bulk(%Actor{} = actor, input) do
    with {:ok, action} <- bulk_action(input),
         :ok <- bulk_allowed(actor, action),
         {:ok, ids} <- bulk_ids(actor, input) do
      result = Bulk.apply(actor.tenant_id, actor, ids, action, takeover?: APISupport.takeover?(actor))

      message =
        case Bulk.feedback(result) do
          %{error: {_de, en}} -> en
          %{success: {_de, en}} = fb -> Enum.join([en | if(fb[:detail], do: [elem(fb.detail, 1)], else: [])], " ")
        end

      {:ok,
       %{
         requested: result.requested,
         updated: result.updated,
         unchanged: result.unchanged,
         skipped: result.skipped,
         results: result.results,
         message: message
       }}
    end
  end

  defp bulk_action(input) do
    value = input["value"]
    raw = if value in [nil, ""], do: input["action"], else: "#{input["action"]}:#{value}"

    case Bulk.parse_action(raw) do
      nil -> {:error, {:validation, %{"value" => "is missing or invalid for this action"}}}
      action -> {:ok, action}
    end
  end

  defp bulk_allowed(actor, {:assign, _user_id}) do
    cond do
      not Actor.permitted?(actor, "reviews:manage") ->
        {:error,
         {:status, 403, "missing_permission",
          UserError.new(
            "Reviews anderen zuweisen braucht die Berechtigung reviews:manage.",
            "Assigning reviews to others needs the reviews:manage permission."
          ), %{requiredPermissions: ["reviews:write", "reviews:manage"], missingPermissions: ["reviews:manage"]}}}

      actor.role != "admin" ->
        assign_error(:admin_only, actor)

      true ->
        :ok
    end
  end

  defp bulk_allowed(actor, {:label, label_id, _mode}), do: label_available(actor, label_id)
  defp bulk_allowed(_actor, _action), do: :ok

  defp bulk_ids(actor, %{"selectAll" => true} = input) do
    {:ok, WorkQueue.ids_for_filters(actor, APISupport.filters(input["filters"] || %{}, "open"), Bulk.max_ids())}
  end

  defp bulk_ids(_actor, input) do
    case Bulk.normalize_ids(input["ids"] || []) do
      nil -> {:error, {:validation, %{"ids" => "must have at most #{Bulk.max_ids()} items"}}}
      [] -> {:error, {:validation, %{"ids" => "is required (or selectAll with filters)"}}}
      ids -> {:ok, ids}
    end
  end

  # ------------------------------------------------------------------------------------------------ drafts

  @doc false
  def create_draft(%Actor{} = actor, %{"id" => id, "body" => body} = input) do
    with {:ok, review, _app} <- APISupport.writable(actor, id),
         :ok <- APISupport.ensure_work(actor, review) do
      actor
      |> Workspace.save_manual_draft(review.id, APISupport.edit_version(input, review), body)
      |> APISupport.feedback(created: true)
    end
  end

  @doc false
  def create_ai_draft(%Actor{} = actor, %{"id" => id} = input) do
    with {:ok, review, _app} <- APISupport.writable(actor, id),
         :ok <- APISupport.ensure_work(actor, review) do
      actor
      |> Workspace.create_ai_draft(
        review.id,
        APISupport.edit_version(input, review),
        input["instruction"],
        input["includeNotes"] == true
      )
      |> ai_status()
      |> APISupport.feedback(created: true)
    end
  end

  @doc false
  def create_template_draft(%Actor{} = actor, %{"id" => id, "templateId" => template_id} = input) do
    with {:ok, review, _app} <- APISupport.writable(actor, id),
         :ok <- APISupport.ensure_work(actor, review) do
      actor
      |> Workspace.apply_template(review.id, APISupport.edit_version(input, review), template_id)
      |> ai_status()
      |> APISupport.feedback(created: true)
    end
  end

  # An exhausted AI budget or a missing AI configuration is a known, explained state (422 with the web's message),
  # not a failure of a foreign service.
  defp ai_status({:error, %{status: 502} = feedback}), do: {:error, %{feedback | status: 422}}
  defp ai_status(result), do: result

  @doc false
  def delete_draft(%Actor{} = actor, %{"id" => id, "draft_id" => draft_id} = input) do
    with {:ok, review, _app} <- APISupport.writable(actor, id),
         {:ok, _draft} <- draft_of(actor, review, draft_id),
         :ok <- APISupport.ensure_work(actor, review) do
      actor
      |> Workspace.delete_ai_draft(draft_id, APISupport.edit_version(input, review))
      |> APISupport.feedback()
    end
  end

  defp draft_of(actor, review, draft_id) do
    case Ash.get(ReviewDraft, draft_id, Tenancy.system_opts(actor.tenant_id, not_found_error?: false)) do
      {:ok, %ReviewDraft{review_id: review_id} = draft} when review_id == review.id -> {:ok, draft}
      _ -> {:error, :not_found}
    end
  rescue
    _ -> {:error, :not_found}
  end

  # ------------------------------------------------------------------------------------------------ publishing

  @doc false
  def publish(%Actor{} = actor, %{"id" => id, "draft_id" => draft_id} = input) do
    with {:ok, review, _app} <- APISupport.writable(actor, id),
         {:ok, _draft} <- draft_of(actor, review, draft_id),
         :ok <- publish_allowed(actor, input),
         :ok <- APISupport.ensure_work(actor, review) do
      run_publish(actor, review, draft_id, input)
    end
  end

  @doc false
  def approve(%Actor{} = actor, %{"draft_id" => draft_id} = input) do
    with {:ok, draft} <- awaiting_draft(actor, draft_id),
         {:ok, review, _app} <- APISupport.writable(actor, draft.review_id) do
      run_publish(actor, review, draft.id, input)
    end
  end

  defp awaiting_draft(actor, draft_id) do
    case Ash.get(ReviewDraft, draft_id, Tenancy.system_opts(actor.tenant_id, not_found_error?: false)) do
      {:ok, %ReviewDraft{status: "awaiting_approval"} = draft} ->
        {:ok, draft}

      {:ok, %ReviewDraft{}} ->
        {:error,
         {:status, 409, "conflict",
          UserError.new("Dieser Entwurf wartet nicht auf eine Freigabe.", "This draft is not awaiting approval.")}}

      _ ->
        {:error, :not_found}
    end
  rescue
    _ -> {:error, :not_found}
  end

  # Admins publish at once (reviews:publish); overriding a blocking gate is reviews:publish as well.
  defp publish_allowed(actor, input) do
    reason = APISupport.blank(input["overrideReason"])

    cond do
      not Actor.editor?(actor) ->
        APISupport.forbidden(
          "Du hast keine Berechtigung, Antworten zu veröffentlichen.",
          "You do not have permission to publish responses."
        )

      (actor.role == "admin" or reason != nil) and not Actor.permitted?(actor, "reviews:publish") ->
        {:error,
         {:status, 403, "missing_permission",
          UserError.new(
            "Sofort veröffentlichen und das Quality Gate übersteuern braucht die Berechtigung reviews:publish.",
            "Publishing at once and overriding the quality gate need the reviews:publish permission."
          ), %{requiredPermissions: ["responses:write", "reviews:publish"], missingPermissions: ["reviews:publish"]}}}

      true ->
        :ok
    end
  end

  defp run_publish(actor, review, draft_id, input) do
    result =
      Publishing.publish(actor.tenant_id, actor, review.id, draft_id,
        source: "api",
        edit_version: APISupport.edit_version(input, review),
        acknowledge_warning: input["acknowledgeWarning"] == true,
        override_reason: APISupport.blank(input["overrideReason"])
      )

    case result do
      {:quality_gate, gate} ->
        {code, error} = gate_error(gate)
        extra = APIJSON.clean(%{draft_id: draft_id, quality_gate: APISupport.gate(gate)})
        {:error, {:status, 422, code, error, extra}}

      other ->
        APISupport.feedback(other)
    end
  end

  defp gate_error(%{status: "warning"}),
    do:
      {"quality_gate_warning",
       UserError.new(
         "Das Quality Gate hat Warnungen. Nach menschlicher Prüfung erneut mit acknowledgeWarning: true senden.",
         "The quality gate has warnings. After a human checked the text, send again with acknowledgeWarning: true."
       )}

  defp gate_error(_gate),
    do:
      {"quality_gate_block",
       UserError.new(
         "Das Quality Gate blockiert diesen Entwurf. Text überarbeiten, oder ein Admin übersteuert mit overrideReason (mindestens 8 Zeichen).",
         "The quality gate blocks this draft. Revise the text, or an admin overrides with overrideReason (at least 8 characters)."
       )}

  # ------------------------------------------------------------------------------------------------ tools

  @doc false
  def classify(%Actor{} = actor, %{"id" => id}) do
    with {:ok, review, _app} <- APISupport.writable(actor, id),
         :ok <- APISupport.ensure_work(actor, review) do
      actor |> Tools.classify(review.id) |> APISupport.feedback()
    end
  end

  @doc false
  def escalate(%Actor{} = actor, %{"id" => id} = input) do
    params = %{
      "kind" => input["kind"] || "support",
      "note" => input["note"] || "",
      "sendSupportEmail" => if(input["sendSupportEmail"] == true, do: "1", else: "0"),
      "createGithubIssue" => if(input["createGithubIssue"] == true, do: "1", else: "0"),
      "githubRepository" => input["githubRepository"] || ""
    }

    with {:ok, review, _app} <- APISupport.writable(actor, id),
         :ok <- APISupport.ensure_work(actor, review) do
      actor |> Tools.escalate(review.id, params) |> APISupport.feedback(created: true)
    end
  end

  @doc false
  def resolve_escalation(%Actor{} = actor, %{"id" => id, "escalation_id" => escalation_id}) do
    with {:ok, review, _app} <- APISupport.writable(actor, id),
         %{review_id: review_id} when review_id == review.id <- Context.get_escalation(actor.tenant_id, escalation_id),
         :ok <- APISupport.ensure_work(actor, review) do
      actor |> Tools.resolve_escalation(escalation_id) |> APISupport.feedback()
    else
      {:error, _} = error -> error
      _ -> {:error, :not_found}
    end
  end

  @doc false
  def translate(%Actor{} = actor, %{"id" => id} = input) do
    integration(actor, id, %{"action" => "translate_review", "targetLanguage" => input["targetLanguage"] || "German"})
  end

  @doc false
  def backtranslate(%Actor{} = actor, %{"id" => id, "draft_id" => draft_id} = input) do
    integration(actor, id, %{
      "action" => "backtranslate_draft",
      "draftId" => draft_id,
      "targetLanguage" => input["targetLanguage"] || "German"
    })
  end

  @doc false
  def create_ticket(%Actor{} = actor, %{"id" => id, "integrationId" => integration_id}) do
    integration(actor, id, %{"action" => "support_ticket", "integrationId" => integration_id}, created: true)
  end

  @doc false
  def set_spam(%Actor{} = actor, %{"id" => id, "state" => state}) do
    integration(actor, id, %{"action" => "spam_set", "state" => state})
  end

  defp integration(actor, id, params, opts \\ []) do
    with {:ok, review, _app} <- APISupport.writable(actor, id),
         :ok <- APISupport.ensure_work(actor, review) do
      actor |> Tools.integration(review.id, params) |> APISupport.feedback(opts)
    end
  end

  @doc false
  def detail_request(%Actor{} = actor, %{"id" => id}) do
    with {:ok, review, _app} <- APISupport.writable(actor, id),
         :ok <- APISupport.ensure_work(actor, review) do
      case Tools.operation(actor, review.id, %{"action" => "detail_request"}) do
        {:ok, _} = ok ->
          request = actor.tenant_id |> DetailRequests.for_review(review.id) |> List.first()

          extra =
            if request,
              do: %{request_id: request.id, draft_id: request.draft_id, question: request.question},
              else: %{}

          APISupport.feedback(ok, created: true, extra: extra)

        error ->
          APISupport.feedback(error)
      end
    end
  end

  @doc false
  def create_issue(%Actor{} = actor, %{"id" => id, "integrationId" => integration_id}) do
    with {:ok, review, _app} <- APISupport.writable(actor, id),
         :ok <- APISupport.ensure_work(actor, review) do
      actor
      |> Tools.operation(review.id, %{"action" => "issue_create", "integrationId" => integration_id})
      |> APISupport.feedback(created: true)
    end
  end

  @doc false
  def create_handoff(%Actor{} = actor, %{"id" => id} = input) do
    with {:ok, review, _app} <- APISupport.writable(actor, id) do
      case Tools.create_handoff(actor, review.id, input["ttlDays"] || 14) do
        {:ok, %{url: url, display_code: code}} -> {:created, %{url: url, display_code: code}}
        error -> APISupport.feedback(error)
      end
    end
  end

  # ------------------------------------------------------------------------------------------------ views

  @doc false
  def create_view(%Actor{} = actor, %{"name" => name} = input) do
    query =
      case input["filters"] do
        %{} = filters -> filters |> APISupport.filters("open") |> WorkQueue.query_string()
        _ -> input["query"] || ""
      end

    case SavedViews.create_view(actor, name, query) do
      {:ok, view} -> {:created, APIReads.view(view)}
      {:error, text} -> {:error, APISupport.user_error(text, nil)}
    end
  end

  @doc false
  def delete_view(%Actor{} = actor, %{"id" => id}) do
    case SavedViews.delete(actor, id) do
      {:ok, _text} -> {:ok, %{id: id, deleted: true}}
      {:error, _text} -> {:error, :not_found}
    end
  end

  # ------------------------------------------------------------------------------------------------ templates, labels

  @doc false
  def create_template(%Actor{} = actor, input) do
    params = %{
      "name" => input["name"] || "",
      "appId" => input["appId"] || "",
      "kind" => input["kind"] || "text",
      "body" => input["body"] || ""
    }

    case Templates.create_template(actor, params) do
      {:ok, template, _text} -> {:created, APIReads.template(template)}
      {:error, text} -> {:error, APISupport.user_error(text, nil)}
    end
  end

  @doc false
  def update_template(%Actor{} = actor, %{"id" => id} = input) do
    case Templates.get(actor.tenant_id, id) do
      nil ->
        {:error, :not_found}

      current ->
        params = %{
          "templateId" => current.id,
          "name" => Map.get(input, "name") || current.name,
          "appId" => if(Map.has_key?(input, "appId"), do: input["appId"] || "", else: current.app_id || ""),
          "kind" => Map.get(input, "kind") || current.kind,
          "body" => Map.get(input, "body") || current.body,
          "enabled" => flag(input["enabled"], current.enabled)
        }

        case Templates.update_template(actor, params) do
          {:ok, template, _text} -> {:ok, APIReads.template(template)}
          {:error, text} -> {:error, APISupport.user_error(text, nil)}
        end
    end
  end

  @doc false
  def create_label(%Actor{} = actor, input) do
    params = %{
      "name" => input["name"] || "",
      "slug" => input["slug"] || "",
      "description" => input["description"] || ""
    }

    case Labels.create_label(actor, params) do
      {:ok, label} -> {:created, APIReads.label(label)}
      {:error, error} -> {:error, error}
    end
  end

  @doc false
  def update_label(%Actor{} = actor, %{"id" => id} = input) do
    case Labels.get(actor.tenant_id, id) do
      nil ->
        {:error, :not_found}

      current ->
        params = %{
          "labelId" => current.id,
          "name" => Map.get(input, "name") || current.name,
          "description" =>
            if(Map.has_key?(input, "description"), do: input["description"] || "", else: current.description || ""),
          "enabled" => flag(input["enabled"], current.enabled)
        }

        case Labels.update_label(actor, params) do
          {:ok, label} -> {:ok, APIReads.label(label)}
          {:error, error} -> {:error, error}
        end
    end
  end

  # PATCH: a missing or null flag keeps the current value (form value "1" = on).
  defp flag(nil, current), do: if(current == true, do: "1", else: "0")
  defp flag(value, _current), do: if(value == true, do: "1", else: "0")
end
