defmodule Revadra.Reviews.Tools do
  @moduledoc """
  Actions of the review "Aktionen" and "Kontext" tabs: escalation (`/api/reviews/escalate`, `/escalations/resolve`),
  labels (`/labels/set`, `/labels/classify`), translation/back-translation, support ticket and spam state
  (`/api/reviews/integrations`), follow-up draft and external issue (`/api/reviews/operations`) and support links
  (`/api/reviews/handoff`). Calls other areas only through their contracts. Returns `Revadra.Reviews.Feedback` tuples.
  """

  require Ash.Query

  alias Revadra.Actor
  alias Revadra.Auth.Access
  alias Revadra.Reviews.{Actions, Collaboration, Context, Deps, DetailRequests, Feedback, FriendlyError, Labels}
  alias Revadra.Reviews.{Records, ReviewDraft, ReviewLabelAssignment}
  alias Revadra.Tenancy
  alias Revadra.UserError

  @spam_states ~w(clean spam nonsense abusive wrong_app duplicate)

  def spam_states, do: @spam_states

  defp not_found, do: Feedback.error({"Der Review wurde nicht gefunden.", "The review was not found."}, status: 404)

  defp load(actor, review_id) do
    case Records.review_and_app(actor, review_id) do
      {:ok, review, app} -> {:ok, review, app}
      _ -> not_found()
    end
  end

  defp work(actor, review, text, detail \\ nil) do
    if Collaboration.user_can_work_on_review?(actor.tenant_id, actor, review),
      do: :ok,
      else: Feedback.error(text, detail: detail, status: 409)
  end

  defp upstream(error, context) do
    {message, detail} = FriendlyError.explain(error, context)
    Feedback.error(message, detail: detail, status: 502)
  end

  defp audit(actor, event, review_id, detail) do
    Revadra.Audit.log(actor.tenant_id, event,
      entity_type: "review",
      entity_id: review_id,
      user_id: actor.user_id,
      actor: Records.actor_label(actor),
      detail: detail
    )
  end

  # --------------------------------------------------------------------------------------------- escalation

  def escalate(%Actor{} = actor, review_id, params) do
    kind = Map.get(params, "kind", "support")
    note = params |> Map.get("note", "") |> to_string() |> String.trim()

    with :ok <-
           if(Access.can_edit_reviews?(actor),
             do: :ok,
             else:
               Feedback.error(
                 {"Du hast keine Berechtigung, Reviews zu eskalieren.", "You are not allowed to escalate reviews."},
                 status: 403
               )
           ),
         {:ok, review, _app} <- load(actor, review_id),
         :ok <-
           work(
             actor,
             review,
             {"Dieser Review ist dir nicht zugewiesen.", "This review is not assigned to you."},
             {"Nur der zugewiesene Bearbeiter oder ein Admin kann eskalieren.",
              "Only the assigned editor or an admin can escalate."}
           ),
         :ok <-
           if(kind in ["support", "development"],
             do: :ok,
             else: Feedback.error({"Ungültige Eskalationsart.", "Invalid escalation type."})
           ),
         :ok <-
           if(String.length(note) > 5000,
             do: Feedback.error({"Die Eskalationsnotiz ist zu lang.", "The escalation note is too long."}),
             else: :ok
           ) do
      opts = [
        send_support_email: Map.get(params, "sendSupportEmail") == "1",
        create_github_issue: Map.get(params, "createGithubIssue") == "1"
      ]

      mod = Deps.escalations()

      result =
        if function_exported?(mod, :create, 6),
          do: mod.create(actor.tenant_id, actor, review, kind, blank(note), opts),
          else: mod.create(actor.tenant_id, actor, review, kind, blank(note))

      case result do
        {:ok, escalation} ->
          details =
            [
              if(field(escalation, :support_email_sent_at), do: {"Support-Mail gesendet", "Support email sent"}),
              if(n = field(escalation, :github_issue_number),
                do: {"GitHub-Issue ##{n} erstellt", "GitHub issue ##{n} created"}
              )
            ] ++ Enum.map(List.wrap(field(escalation, :delivery_errors)), &{to_string(&1), to_string(&1)})

          details = Enum.reject(details, &is_nil/1)

          detail =
            if details == [],
              do: {"Die Eskalation wurde intern gespeichert.", "The escalation was saved internally."},
              else: {Enum.map_join(details, " · ", &elem(&1, 0)), Enum.map_join(details, " · ", &elem(&1, 1))}

          label = if kind == "support", do: {"Support", "Support"}, else: {"Entwicklungs", "Development"}

          Feedback.ok({"#{elem(label, 0)}-Eskalation wurde angelegt.", "#{elem(label, 1)} escalation was created."},
            detail: detail
          )

        {:error, %UserError{} = error} ->
          Feedback.from_error(error)

        {:error, reason} ->
          upstream(reason, :generic)
      end
    end
  end

  defp field(%{} = map, key), do: Map.get(map, key)
  defp field(_, _key), do: nil

  def resolve_escalation(%Actor{} = actor, escalation_id) do
    escalation = Context.get_escalation(actor.tenant_id, escalation_id)

    with :ok <-
           if(Access.can_edit_reviews?(actor),
             do: :ok,
             else:
               Feedback.error(
                 {"Du hast keine Berechtigung, Eskalationen abzuschließen.",
                  "You are not allowed to resolve escalations."},
                 status: 403
               )
           ),
         :ok <-
           if(escalation,
             do: :ok,
             else:
               Feedback.error({"Die Eskalation wurde nicht gefunden.", "The escalation was not found."}, status: 404)
           ),
         {:ok, review, _app} <- load(actor, escalation.review_id),
         :ok <- work(actor, review, {"Dieser Review ist dir nicht zugewiesen.", "This review is not assigned to you."}) do
      case Deps.escalations().resolve(actor.tenant_id, actor, escalation.id) do
        {:ok, _} -> Feedback.ok({"Eskalation wurde als erledigt markiert.", "Escalation was marked as resolved."})
        :ok -> Feedback.ok({"Eskalation wurde als erledigt markiert.", "Escalation was marked as resolved."})
        {:error, %UserError{} = error} -> Feedback.from_error(error)
        {:error, reason} -> upstream(reason, :generic)
      end
    end
  end

  # --------------------------------------------------------------------------------------------- labels

  def set_label(%Actor{} = actor, review_id, label_id, mode) do
    with {:ok, review, _app} <- load(actor, review_id) do
      label = Labels.get(actor.tenant_id, label_id)

      case Actions.set_label(actor.tenant_id, actor, review, label, mode) do
        {:ok, _} ->
          if mode == :remove,
            do: Feedback.ok({"Label „#{label.name}“ entfernt.", "Label \"#{label.name}\" removed."}),
            else: Feedback.ok({"Label „#{label.name}“ hinzugefügt.", "Label \"#{label.name}\" added."})

        {:error, :label_unavailable} ->
          Feedback.error({"Das ausgewählte Label ist nicht verfügbar.", "The selected label is not available."})

        {:error, _} ->
          Feedback.error(
            {"Nur der zugewiesene Bearbeiter oder ein Admin kann Labels ändern.",
             "Only the assigned editor or an admin can change labels."}
          )
      end
    end
  end

  def classify(%Actor{} = actor, review_id) do
    with {:ok, review, _app} <- load(actor, review_id),
         :ok <-
           work(
             actor,
             review,
             {"Nur der zugewiesene Bearbeiter oder ein Admin kann Labels per KI ändern.",
              "Only the assigned agent or an admin can change labels via AI."}
           ) do
      case Deps.ai_drafts().classify(actor.tenant_id, review) do
        {:ok, slugs} when is_list(slugs) ->
          labels = actor.tenant_id |> Labels.enabled() |> Enum.filter(&(&1.slug in slugs))
          Enum.each(labels, &assign_ai_label(actor, review, &1))
          audit(actor, "review.labels_ai_classified", review.id, %{slugs: slugs})

          if labels == [],
            do:
              Feedback.ok(
                {"KI-Kategorisierung abgeschlossen – kein passendes Label gefunden.",
                 "AI classification complete – no matching label found."}
              ),
            else:
              Feedback.ok(
                {"KI-Kategorisierung abgeschlossen: #{Enum.map_join(labels, ", ", & &1.name)}",
                 "AI classification complete: #{Enum.map_join(labels, ", ", & &1.name)}"}
              )

        {:error, %UserError{} = error} ->
          Feedback.from_error(error)

        {:error, reason} ->
          upstream(reason, :openai)
      end
    end
  end

  defp assign_ai_label(actor, review, label) do
    review_id = review.id
    label_id = label.id

    exists? =
      ReviewLabelAssignment
      |> Ash.Query.filter(review_id == ^review_id and label_id == ^label_id)
      |> Ash.exists?(Tenancy.system_opts(actor.tenant_id))

    unless exists? do
      Records.create!(actor.tenant_id, ReviewLabelAssignment, %{
        review_id: review.id,
        label_id: label.id,
        source: "ai",
        created_by_user_id: actor.user_id
      })
    end
  end

  # --------------------------------------------------------------------------------------------- integrations

  @doc "Actions of `/api/reviews/integrations`: translate_review, backtranslate_draft, support_ticket, spam_set."
  def integration(%Actor{} = actor, review_id, params) do
    with {:ok, review, _app} <- load(actor, review_id),
         :ok <-
           work(
             actor,
             review,
             {"Nur der zugewiesene Bearbeiter oder ein Admin darf diese Aktion ausführen.",
              "Only the assigned agent or an admin may perform this action."}
           ) do
      run_integration(actor, review, Map.get(params, "action"), params)
    end
  end

  defp target_language(params),
    do: params |> Map.get("targetLanguage", "German") |> to_string() |> then(&if(&1 == "", do: "German", else: &1))

  defp run_integration(actor, review, "translate_review", params) do
    case Deps.ai_drafts().translate_review(actor.tenant_id, review, target_language(params)) do
      {:ok, _} -> Feedback.ok({"Review-Übersetzung erstellt.", "Review translation created."})
      {:error, %UserError{} = error} -> Feedback.from_error(error)
      {:error, reason} -> upstream(reason, :openai)
    end
  end

  defp run_integration(actor, review, "backtranslate_draft", params) do
    draft = Ash.get!(ReviewDraft, Map.get(params, "draftId", ""), Tenancy.system_opts(actor.tenant_id, error?: false))
    mod = Deps.ai_drafts()

    cond do
      is_nil(draft) or draft.review_id != review.id ->
        Feedback.error({"Entwurf nicht gefunden.", "Draft not found."})

      not function_exported?(mod, :backtranslate_draft, 3) ->
        Feedback.error(
          {"Die Rückübersetzung ist derzeit nicht verfügbar.", "Back-translation is currently unavailable."}
        )

      true ->
        case mod.backtranslate_draft(actor.tenant_id, draft, target_language(params)) do
          {:ok, _} -> Feedback.ok({"Rückübersetzung des Entwurfs erstellt.", "Draft back-translation created."})
          {:error, %UserError{} = error} -> Feedback.from_error(error)
          {:error, reason} -> upstream(reason, :openai)
        end
    end
  rescue
    _ -> Feedback.error({"Entwurf nicht gefunden.", "Draft not found."})
  end

  defp run_integration(actor, review, "support_ticket", params) do
    case Deps.integrations().create_support_ticket(actor.tenant_id, actor, review, Map.get(params, "integrationId", "")) do
      {:ok, ticket} ->
        id = field(ticket, :external_id) || field(ticket, :id)
        Feedback.ok({"Support-Ticket #{id} angelegt.", "Support ticket #{id} created."})

      {:error, %UserError{} = error} ->
        Feedback.from_error(error)

      {:error, reason} ->
        upstream(reason, :generic)
    end
  end

  defp run_integration(actor, review, "spam_set", params) do
    state = Map.get(params, "state", "")

    if state in @spam_states do
      Records.update_review!(actor.tenant_id, review, %{
        spam_state: state,
        spam_score: if(state == "clean", do: 0.0, else: 1.0),
        spam_reason: "Manuell gesetzt von #{actor.user && actor.user.username}"
      })

      audit(actor, "review.spam_state_changed", review.id, %{state: state})
      Feedback.ok({"Review-Markierung auf #{state} gesetzt.", "Review flag set to #{state}."})
    else
      Feedback.error({"Ungültiger Spam-Status.", "Invalid spam state."})
    end
  end

  defp run_integration(_actor, _review, _action, _params), do: Feedback.error({"Unbekannte Aktion.", "Unknown action."})

  # --------------------------------------------------------------------------------------------- operations

  def operation(%Actor{} = actor, review_id, params) do
    with {:ok, review, _app} <- load(actor, review_id),
         :ok <-
           if(
             Access.can_edit_reviews?(actor) and Collaboration.user_can_work_on_review?(actor.tenant_id, actor, review),
             do: :ok,
             else:
               Feedback.error({"Du darfst diesen Review nicht bearbeiten.", "You are not allowed to edit this review."},
                 status: 403
               )
           ) do
      run_operation(actor, review, Map.get(params, "action"), params)
    end
  end

  defp run_operation(actor, review, "detail_request", _params) do
    result = DetailRequests.create(actor.tenant_id, review, actor.user_id)

    audit(actor, "review.detail_request_drafted", review.id, %{
      requestId: result.request_id,
      draftId: result.draft_id,
      missingField: result.missing_field
    })

    Feedback.ok(
      {"Rückfrage als Entwurf Version #{result.version_number} erstellt.",
       "Follow-up question created as draft version #{result.version_number}."}
    )
  end

  defp run_operation(actor, review, "issue_create", params) do
    case Map.get(params, "integrationId", "") do
      "" ->
        Feedback.error({"Bitte eine Issue-Integration auswählen.", "Please select an issue integration."})

      integration_id ->
        case Deps.integrations().create_issue(actor.tenant_id, actor, review, integration_id) do
          {:ok, link} ->
            key = field(link, :key) || field(link, :external_key) || field(link, :external_id)

            audit(actor, "review.external_issue_created", review.id, %{
              integrationId: integration_id,
              externalId: field(link, :external_id),
              key: key
            })

            Feedback.ok({"Externes Issue #{key} wurde erstellt.", "External issue #{key} was created."})

          {:error, %UserError{} = error} ->
            Feedback.from_error(error)

          {:error, reason} ->
            upstream(reason, :generic)
        end
    end
  end

  defp run_operation(_actor, _review, _action, _params), do: Feedback.error({"Unbekannte Aktion.", "Unknown action."})

  # --------------------------------------------------------------------------------------------- hand-off

  @doc "Creates a one-time support link. `{:ok, %{url, display_code}}` (shown once) or a Feedback error."
  def create_handoff(%Actor{} = actor, review_id, ttl_days) do
    with :ok <-
           if(Access.can_edit_reviews?(actor),
             do: :ok,
             else: Feedback.error({"Keine Berechtigung.", "Not allowed."}, status: 403)
           ),
         {:ok, review, _app} <- load(actor, review_id) do
      ttl = parse_ttl(ttl_days)

      case Deps.handoffs().create_link(actor.tenant_id, actor, review.id, ttl) do
        {:ok, %{url: url} = created} ->
          handoff = Map.get(created, :handoff)

          audit(actor, "review.support_handoff_created", review.id, %{
            handoffId: handoff && Map.get(handoff, :id),
            code: Map.get(created, :display_code),
            expiresAt: handoff && Map.get(handoff, :expires_at)
          })

          {:ok, %{url: url, display_code: Map.get(created, :display_code)}}

        {:error, %UserError{} = error} ->
          Feedback.from_error(error)

        {:error, reason} ->
          upstream(reason, :generic)
      end
    end
  end

  defp parse_ttl(value) do
    case Integer.parse(to_string(value || "14")) do
      {n, _} -> n |> max(1) |> min(90)
      :error -> 14
    end
  end

  defp blank(""), do: nil
  defp blank(value), do: value
end
