defmodule ReviewRelay.Reviews.Workspace do
  @moduledoc """
  Write operations of the review workspace (`/api/reviews/web/manual`, `/web/ai`, `/web/draft/delete`,
  `/templates/use`, `/notes`, `/api/offline/sync`). Every function checks role, app access, the work rule and the
  optimistic `edit_version` exactly like the Node.js routes and returns `ReviewRelay.Reviews.Feedback` tuples.
  """

  require Ash.Query

  alias ReviewRelay.Accounts.User
  alias ReviewRelay.Actor
  alias ReviewRelay.AI.AIDraftExplanation
  alias ReviewRelay.Auth.Access
  alias ReviewRelay.Reviews.{Collaboration, Deps, Feedback, Records, ReviewDelivery, ReviewDraft, ReviewNote, Templates}
  alias ReviewRelay.Tenancy

  @default_max_chars 5970

  def max_chars(app), do: app.response_max_chars || @default_max_chars

  defp not_found, do: Feedback.error({"Der Review wurde nicht gefunden.", "The review was not found."}, status: 404)

  defp not_assigned(detail) do
    Feedback.error({"Dieser Review ist dir nicht zugewiesen.", "This review is not assigned to you."},
      detail: detail,
      status: 409
    )
  end

  defp claim_detail do
    {"Übernimm zuerst den offenen Review. Ist er einem Kollegen zugewiesen, kann nur ein Admin umverteilen.",
     "Claim the open review first. If it is assigned to a colleague, only an admin can reassign it."}
  end

  defp load(actor, review_id) do
    case Records.review_and_app(actor, review_id) do
      {:ok, review, app} -> {:ok, review, app}
      _ -> not_found()
    end
  end

  defp can_edit(actor, text) do
    if Access.can_edit_reviews?(actor), do: :ok, else: Feedback.error(text, status: 403)
  end

  defp can_work(tenant_id, actor, review, detail) do
    if Collaboration.user_can_work_on_review?(tenant_id, actor, review), do: :ok, else: not_assigned(detail)
  end

  defp version_matches(review, expected, detail) do
    if review.edit_version == expected,
      do: :ok,
      else:
        Feedback.error(
          {"Dieser Review wurde inzwischen von jemand anderem geändert.",
           "This review has since been changed by someone else."},
          detail: detail,
          status: 409
        )
  end

  # --------------------------------------------------------------------------------------------- manual draft

  @doc "Saves a manual draft (`/api/reviews/web/manual`)."
  def save_manual_draft(%Actor{} = actor, review_id, expected, body) do
    tenant_id = actor.tenant_id
    body = String.trim(to_string(body || ""))

    with :ok <-
           can_edit(
             actor,
             {"Du hast keine Berechtigung, Reviews zu bearbeiten.", "You are not allowed to edit reviews."}
           ),
         {:ok, review, app} <- load(actor, review_id),
         :ok <- can_work(tenant_id, actor, review, claim_detail()),
         :ok <-
           version_matches(
             review,
             expected,
             {"Bitte die Seite neu laden, bevor du den Entwurf speicherst.",
              "Please reload the page before saving the draft."}
           ),
         :ok <- body_present(body),
         :ok <- body_length(body, max_chars(app)) do
      version = Collaboration.next_draft_version(tenant_id, review.id)

      case Records.claim_version(tenant_id, review.id, expected, %{status: "draft_ready", error: nil}) do
        {:ok, _} ->
          draft =
            Records.create!(tenant_id, ReviewDraft, %{
              review_id: review.id,
              body: body,
              human_instruction: "manual-web",
              status: "draft",
              version_number: version,
              source: "manual_web",
              created_by_user_id: actor.user_id
            })

          audit(tenant_id, actor, "review.web_manual_draft_created", review.id, %{
            draftId: draft.id,
            versionNumber: version
          })

          Feedback.ok(
            {"Manueller Entwurf Version #{version} wurde gespeichert.", "Manual draft version #{version} was saved."},
            data: %{draft_id: draft.id, version_number: version, edit_version: expected + 1}
          )

        :conflict ->
          Feedback.error(
            {"Der Review wurde gerade von jemand anderem geändert.", "The review was just changed by someone else."},
            detail:
              {"Dein Text wurde nicht gespeichert. Bitte neu laden und erneut versuchen.",
               "Your text was not saved. Please reload and try again."},
            status: 409
          )
      end
    end
  end

  defp body_present(""), do: Feedback.error({"Bitte einen Antworttext eingeben.", "Please enter a response text."})
  defp body_present(_), do: :ok

  defp body_length(body, maximum) do
    length = String.length(body)

    if length > maximum do
      Feedback.error({"Der Antworttext ist zu lang.", "The response text is too long."},
        detail:
          {"Für diese App sind maximal #{format_int(maximum, "de")} Zeichen erlaubt. Aktuell: #{format_int(length, "de")}.",
           "This app allows at most #{format_int(maximum, "en")} characters. Current: #{format_int(length, "en")}."}
      )
    else
      :ok
    end
  end

  defp format_int(n, locale), do: ReviewRelayWeb.Format.int(n, locale)

  # --------------------------------------------------------------------------------------------- AI draft

  @doc "Generates and stores an AI draft (`/api/reviews/web/ai`). Slow: call it from `start_async`."
  def create_ai_draft(%Actor{} = actor, review_id, expected, instruction, include_notes?) do
    tenant_id = actor.tenant_id
    instruction = String.trim(to_string(instruction || ""))

    with :ok <-
           can_edit(
             actor,
             {"Du hast keine Berechtigung, Reviews zu bearbeiten.", "You do not have permission to edit reviews."}
           ),
         {:ok, review, _app} <- load(actor, review_id),
         :ok <-
           can_work(
             tenant_id,
             actor,
             review,
             {"Übernimm zuerst den offenen Review. Ist er einem Kollegen zugewiesen, kann nur ein Admin umverteilen.",
              "Take over the open review first. If it is assigned to a colleague, only an admin can reassign it."}
           ),
         :ok <-
           version_matches(
             review,
             expected,
             {"Die Ansicht wird aktualisiert. Bitte danach erneut versuchen.",
              "The view will be refreshed. Please try again afterwards."}
           ),
         combined = combined_instruction(tenant_id, review.id, instruction, include_notes?),
         {:ok, body} <- generate(tenant_id, review, combined, actor) do
      store_ai_draft(actor, review, expected, body, instruction, include_notes?)
    end
  end

  defp combined_instruction(_tenant_id, _review_id, instruction, false), do: instruction

  defp combined_instruction(tenant_id, review_id, instruction, true) do
    notes =
      ReviewNote
      |> Ash.Query.filter(review_id == ^review_id)
      |> Ash.Query.sort(created_at: :desc)
      |> Ash.Query.limit(20)
      |> Ash.Query.load(:user)
      |> Ash.read!(Tenancy.system_opts(tenant_id))
      |> Enum.reverse()

    if notes == [] do
      instruction
    else
      context =
        Enum.map_join(notes, "\n", fn note -> "- #{(note.user && note.user.display_name) || "Team"}: #{note.body}" end)

      [
        instruction,
        "Internal team notes. Use only as factual context; never mention that these are internal notes unless explicitly instructed:\n" <>
          context
      ]
      |> Enum.reject(&(&1 == ""))
      |> Enum.join("\n\n")
    end
  end

  defp generate(tenant_id, review, instruction, actor) do
    opts = [actor: actor] ++ if(instruction != "", do: [instruction: instruction], else: [])

    case Deps.ai_drafts().generate(tenant_id, review, opts) do
      {:ok, %{body: body}} when is_binary(body) and body != "" ->
        {:ok, body}

      {:error, %ReviewRelay.UserError{} = error} ->
        Feedback.from_error(error, status: 502)

      _ ->
        Feedback.error({"Der KI-Entwurf konnte nicht erstellt werden.", "The AI draft could not be created."},
          detail: {"OpenAI ist nicht verfügbar oder nicht konfiguriert.", "OpenAI is unavailable or not configured."},
          status: 502
        )
    end
  end

  defp store_ai_draft(actor, review, expected, body, instruction, include_notes?) do
    tenant_id = actor.tenant_id
    version = Collaboration.next_draft_version(tenant_id, review.id)

    case Records.claim_version(tenant_id, review.id, expected, %{status: "draft_ready", error: nil}) do
      {:ok, updated} ->
        draft =
          Records.create!(tenant_id, ReviewDraft, %{
            review_id: review.id,
            body: body,
            human_instruction: blank(instruction),
            status: "draft",
            version_number: version,
            source: "ai_web",
            created_by_user_id: actor.user_id
          })

        Deps.ai_drafts().store_draft_explanation(tenant_id, draft)
        Deps.notifications().notify_draft_ready(tenant_id, updated, draft)

        audit(tenant_id, actor, "review.web_ai_draft_created", review.id, %{
          draftId: draft.id,
          versionNumber: version,
          instruction: blank(instruction),
          includedInternalNotes: include_notes?
        })

        Feedback.ok({"KI-Entwurf Version #{version} wurde erstellt.", "AI draft version #{version} was created."},
          data: %{draft_id: draft.id, version_number: version, edit_version: expected + 1}
        )

      :conflict ->
        Feedback.error(
          {"Während der KI-Erstellung wurde der Review von jemand anderem geändert.",
           "The review was changed by someone else while the AI draft was being generated."},
          detail:
            {"Der erzeugte Text wurde deshalb nicht gespeichert. Die Ansicht wird aktualisiert.",
             "The generated text was therefore not saved. The view will be refreshed."},
          status: 409
        )
    end
  end

  # --------------------------------------------------------------------------------------------- template

  @doc "Applies a response template as a new draft version (`/api/reviews/templates/use`)."
  def apply_template(%Actor{} = actor, review_id, expected, template_id) do
    tenant_id = actor.tenant_id

    with {:ok, review, app} <- load(actor, review_id),
         :ok <-
           can_work(
             tenant_id,
             actor,
             review,
             {"Nur der zugewiesene Bearbeiter oder ein Admin kann Antwortvorlagen verwenden.",
              "Only the assigned editor or an admin can use response templates."}
           ),
         :ok <- template_version(review, expected),
         {:ok, rendered} <- render_template(tenant_id, template_id, review, app),
         {:ok, body} <- template_body(tenant_id, review, rendered, actor),
         :ok <- template_limits(body, app) do
      template = rendered.template
      ai? = template.kind == "ai_instruction"

      case Records.claim_version(tenant_id, review.id, expected, %{status: "draft_ready"}) do
        {:ok, _} ->
          version = Collaboration.next_draft_version(tenant_id, review.id)

          draft =
            Records.create!(tenant_id, ReviewDraft, %{
              review_id: review.id,
              body: body,
              human_instruction: if(ai?, do: rendered.body, else: "template"),
              status: "draft",
              version_number: version,
              source: if(ai?, do: "ai_template_web", else: "template_web"),
              created_by_user_id: actor.user_id
            })

          audit(tenant_id, actor, "review.template_draft_created", review.id, %{
            templateId: template.id,
            templateName: template.name,
            kind: template.kind,
            draftId: draft.id,
            versionNumber: version
          })

          Feedback.ok(
            {"Vorlage „#{template.name}“ wurde als Antwort-Version #{version} übernommen.",
             "Template “#{template.name}” was applied as response version #{version}."},
            data: %{draft_id: draft.id, version_number: version}
          )

        :conflict ->
          Feedback.error(
            {"Ein anderer Benutzer hat den Review gerade geändert.", "Another user just changed the review."},
            detail: {"Bitte neu laden.", "Please reload."},
            status: 409
          )
      end
    end
  end

  defp template_version(review, expected) do
    if review.edit_version == expected,
      do: :ok,
      else:
        Feedback.error({"Der Review wurde inzwischen geändert.", "The review has since been changed."},
          detail: {"Bitte neu laden und die Vorlage erneut auswählen.", "Please reload and select the template again."},
          status: 409
        )
  end

  defp render_template(tenant_id, template_id, review, app) do
    case Templates.render(tenant_id, template_id, review, app) do
      {:ok, rendered} -> {:ok, rendered}
      {:error, error} -> Feedback.from_error(error)
    end
  end

  defp template_body(tenant_id, review, %{template: %{kind: "ai_instruction"}, body: instruction}, actor),
    do: generate(tenant_id, review, instruction, actor)

  defp template_body(_tenant_id, _review, %{body: body}, _actor), do: {:ok, String.trim(body)}

  defp template_limits("", _app),
    do:
      Feedback.error(
        {"Die Vorlage ergibt für diesen Review einen leeren Antworttext.",
         "The template produces an empty response text for this review."}
      )

  defp template_limits(body, %{response_max_chars: max}) when is_integer(max) do
    if String.length(body) > max,
      do:
        Feedback.error(
          {"Der erzeugte Antworttext ist länger als das für diese App konfigurierte Limit.",
           "The generated response text exceeds the limit configured for this app."},
          detail: {"#{String.length(body)} / #{max} Zeichen", "#{String.length(body)} / #{max} characters"}
        ),
      else: :ok
  end

  defp template_limits(_body, _app), do: :ok

  # --------------------------------------------------------------------------------------------- delete AI draft

  @doc "AI drafts are those not written manually (source manual* or the Telegram \"manual\" instruction)."
  def ai_draft?(draft), do: not (String.starts_with?(draft.source, "manual") or draft.human_instruction == "manual")

  @doc "Deletes an AI draft that was not approved yet (`/api/reviews/web/draft/delete`)."
  def delete_ai_draft(%Actor{} = actor, draft_id, expected) do
    tenant_id = actor.tenant_id
    draft = draft_id && Ash.get!(ReviewDraft, draft_id, Tenancy.system_opts(tenant_id, error?: false))

    with :ok <- if(draft_id in [nil, ""], do: Feedback.error({"Entwurf fehlt.", "Draft is missing."}), else: :ok),
         :ok <-
           can_edit(actor, {"Keine Berechtigung zum Löschen von Entwürfen.", "You are not allowed to delete drafts."}),
         :ok <-
           if(draft,
             do: :ok,
             else: Feedback.error({"Der Entwurf wurde nicht gefunden.", "The draft was not found."}, status: 404)
           ),
         {:ok, review, _app} <- load_for_delete(actor, draft),
         :ok <- delete_checks(tenant_id, actor, review, draft, expected) do
      do_delete(actor, review, draft, expected)
    end
  end

  defp load_for_delete(actor, draft) do
    case Records.review_and_app(actor, draft.review_id) do
      {:ok, review, app} -> {:ok, review, app}
      _ -> Feedback.error({"Kein Zugriff auf diese App.", "No access to this app."}, status: 403)
    end
  end

  defp delete_checks(tenant_id, actor, review, draft, expected) do
    cond do
      not Collaboration.user_can_work_on_review?(tenant_id, actor, review) ->
        Feedback.error(
          {"Dieser Review ist dir nicht zur Bearbeitung zugewiesen.",
           "This review is not assigned to you for editing."},
          status: 409
        )

      draft.status != "draft" ->
        Feedback.error(
          {"Nur noch nicht freigegebene Entwürfe können gelöscht werden.",
           "Only drafts that have not been approved yet can be deleted."},
          status: 409
        )

      not ai_draft?(draft) ->
        Feedback.error(
          {"Nur KI-erstellte Entwürfe können hier gelöscht werden.", "Only AI-generated drafts can be deleted here."}
        )

      review.edit_version != expected ->
        changed()

      true ->
        :ok
    end
  end

  defp changed do
    Feedback.error({"Der Entwurf wurde inzwischen geändert.", "The draft has been changed in the meantime."},
      detail: {"Die Ansicht wird aktualisiert.", "The view is being refreshed."},
      status: 409
    )
  end

  defp do_delete(actor, review, draft, expected) do
    tenant_id = actor.tenant_id

    result =
      ReviewRelay.Repo.transaction(fn ->
        with {:ok, _} <- Records.claim_version(tenant_id, review.id, expected),
             _ <- delete_explanations(tenant_id, draft.id),
             :ok <- destroy_open_draft(tenant_id, draft.id) do
          final_status(tenant_id, review, expected)
        else
          _ -> ReviewRelay.Repo.rollback(:conflict)
        end
      end)

    case result do
      {:ok, status} ->
        audit(tenant_id, actor, "review.web_ai_draft_deleted", review.id, %{
          draftId: draft.id,
          versionNumber: draft.version_number
        })

        Feedback.ok(
          {"KI-Entwurf Version #{draft.version_number} wurde gelöscht.",
           "AI draft version #{draft.version_number} was deleted."},
          data: %{draft_id: draft.id, review_status: status}
        )

      {:error, _} ->
        changed()
    end
  end

  defp destroy_open_draft(tenant_id, draft_id) do
    ReviewDraft
    |> Ash.Query.filter(id == ^draft_id and status == "draft")
    |> Ash.bulk_destroy(
      :destroy,
      %{},
      Tenancy.system_opts(tenant_id,
        strategy: [:atomic, :stream],
        return_records?: true,
        return_errors?: true,
        return_notifications?: true
      )
    )
    |> case do
      %Ash.BulkResult{status: :success, records: [_]} -> :ok
      _ -> :conflict
    end
  end

  defp delete_explanations(tenant_id, draft_id) do
    AIDraftExplanation
    |> Ash.Query.filter(draft_id == ^draft_id)
    |> Ash.bulk_destroy!(
      :destroy,
      %{},
      Tenancy.system_opts(tenant_id, strategy: [:atomic, :stream], return_errors?: true, return_notifications?: true)
    )
  end

  defp final_status(tenant_id, review, expected) do
    sys = Tenancy.system_opts(tenant_id)
    review_id = review.id

    remaining =
      ReviewDraft
      |> Ash.Query.filter(review_id == ^review_id and status in ["draft", "awaiting_approval", "approved"])
      |> Ash.count!(sys)

    if review.status == "draft_ready" and remaining == 0 do
      delivered? = ReviewDelivery |> Ash.Query.filter(review_id == ^review_id) |> Ash.exists?(sys)
      status = if delivered?, do: "notified", else: "new"
      {:ok, _} = Records.claim_version(tenant_id, review_id, expected + 1, %{status: status})
      status
    else
      review.status
    end
  end

  # --------------------------------------------------------------------------------------------- notes

  @doc "Adds an internal note (`/api/reviews/notes`). Bumps edit_version and notifies @mentions."
  def add_note(%Actor{} = actor, review_id, body, opts \\ []) do
    tenant_id = actor.tenant_id
    body = String.trim(to_string(body || ""))

    with :ok <-
           can_edit(
             actor,
             {"Du hast keine Berechtigung, interne Notizen zu ergänzen.",
              "You do not have permission to add internal notes."}
           ),
         :ok <-
           if(body == "",
             do: Feedback.error({"Bitte eine interne Notiz eingeben.", "Please enter an internal note."}),
             else: :ok
           ),
         :ok <- note_length(body),
         {:ok, review, _app} <- load(actor, review_id) do
      note = insert_note(tenant_id, actor, review, body, opts[:id])
      mentions = mentioned_users(tenant_id, review, body, actor.user_id)
      Deps.notifications().notify_mentions(tenant_id, review, note, actor.user)

      audit(
        tenant_id,
        actor,
        opts[:event] || "review.note_added",
        review.id,
        %{noteId: note.id, mentions: length(mentions)} |> Map.merge(opts[:detail] || %{})
      )

      text =
        if mentions == [],
          do: {"Interne Notiz wurde gespeichert.", "Internal note saved."},
          else:
            {"Interne Notiz wurde gespeichert. #{length(mentions)} erwähnte Benutzer wurden benachrichtigt.",
             "Internal note saved. #{length(mentions)} mentioned user(s) notified."}

      Feedback.ok(text, data: %{note_id: note.id, mentions: length(mentions)})
    end
  end

  defp note_length(body) do
    if String.length(body) > 4000,
      do:
        Feedback.error({"Die interne Notiz ist zu lang.", "The internal note is too long."},
          detail: {"Maximal 4.000 Zeichen.", "Maximum 4,000 characters."}
        ),
      else: :ok
  end

  defp insert_note(tenant_id, actor, review, body, id) do
    {:ok, note} =
      ReviewRelay.Repo.transaction(fn ->
        attrs = %{review_id: review.id, user_id: actor.user_id, body: body}
        note = Records.create!(tenant_id, ReviewNote, if(id, do: Map.put(attrs, :id, id), else: attrs))
        {:ok, _} = Records.bump_version(tenant_id, review.id)
        note
      end)

    note
  end

  @doc """
  Users mentioned with @username in a note body who may see the review's app (excluding the author). Same pattern as
  `ReviewRelay.Notifications.Core.mention_ids/4` (TS `notifyMentions`), so the audited count matches the notifications.
  """
  def mentioned_users(tenant_id, review, body, author_id) do
    names =
      ~r/(^|\s)@([a-z0-9._-]{2,64})\b/i
      |> Regex.scan(body)
      |> Enum.map(fn [_, _, name] -> String.downcase(name) end)
      |> Enum.uniq()

    if names == [] do
      []
    else
      tenant_id
      |> Collaboration.users_for_app(review.app_id)
      |> Enum.filter(&(String.downcase(&1.username) in names and &1.id != author_id))
    end
  end

  # --------------------------------------------------------------------------------------------- offline sync

  @doc """
  Applies one queued offline operation (`POST /api/offline/sync`). Returns `{status, json_map}` with the same
  status codes and fields as the Node.js route.
  """
  def offline_sync(%Actor{} = actor, input, locale) do
    t = fn de, en -> ReviewRelayWeb.I18n.tr(locale, de, en) end
    operation_id = to_string(input["id"] || "")
    review_id = input["reviewId"] |> to_string() |> String.slice(0, 200)
    body = input["body"] |> to_string() |> String.trim()

    cond do
      not Access.can_edit_reviews?(actor) ->
        {403,
         %{
           ok: false,
           error: t.("Keine Berechtigung zum Bearbeiten von Reviews.", "You are not allowed to edit reviews.")
         }}

      not Regex.match?(~r/^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i, operation_id) ->
        {400, %{ok: false, error: t.("Ungültige Offline-Operations-ID.", "Invalid offline operation ID.")}}

      review_id == "" or body == "" ->
        {400, %{ok: false, error: t.("Review und Inhalt sind erforderlich.", "Review and content are required.")}}

      String.length(body) > 10_000 ->
        {400, %{ok: false, error: t.("Offline-Inhalt ist zu lang.", "Offline content is too long.")}}

      true ->
        offline_apply(actor, input["type"], String.downcase(operation_id), review_id, body, input["expectedVersion"], t)
    end
  end

  defp offline_apply(actor, type, operation_id, review_id, body, expected, t) do
    tenant_id = actor.tenant_id

    case Records.get_review(tenant_id, review_id) do
      nil ->
        {404, %{ok: false, error: t.("Der Review wurde nicht gefunden.", "The review was not found.")}}

      review ->
        app = Records.get_app(tenant_id, review.app_id)

        if is_nil(app) or not Actor.can_access_app?(actor, app.id) do
          {403, %{ok: false, error: t.("Kein Zugriff auf diese App.", "No access to this app.")}}
        else
          offline_type(actor, type, operation_id, review, app, body, expected, t)
        end
    end
  end

  defp offline_type(actor, "manual_draft", operation_id, review, app, body, expected, t) do
    tenant_id = actor.tenant_id

    case Ash.get!(ReviewDraft, operation_id, Tenancy.system_opts(tenant_id, error?: false)) do
      %ReviewDraft{} = existing ->
        if existing.review_id != review.id or existing.created_by_user_id != actor.user_id or
             existing.source != "manual_offline" do
          {409,
           %{
             ok: false,
             error:
               t.(
                 "Offline-Operations-ID kollidiert mit einem anderen Datensatz.",
                 "Offline operation ID collides with another record."
               )
           }}
        else
          {200,
           %{
             ok: true,
             duplicate: true,
             type: "manual_draft",
             draftId: existing.id,
             versionNumber: existing.version_number,
             editVersion: review.edit_version
           }}
        end

      nil ->
        offline_manual_draft(actor, operation_id, review, app, body, expected, t)
    end
  end

  defp offline_type(actor, "note", operation_id, review, _app, body, _expected, t) do
    tenant_id = actor.tenant_id

    case Ash.get!(ReviewNote, operation_id, Tenancy.system_opts(tenant_id, error?: false)) do
      %ReviewNote{} = existing ->
        if existing.review_id != review.id or existing.user_id != actor.user_id do
          {409,
           %{
             ok: false,
             error:
               t.(
                 "Offline-Operations-ID kollidiert mit einem anderen Datensatz.",
                 "Offline operation ID collides with another record."
               )
           }}
        else
          {200, %{ok: true, duplicate: true, type: "note", noteId: existing.id, editVersion: review.edit_version}}
        end

      nil ->
        if String.length(body) > 4000 do
          {400,
           %{
             ok: false,
             error:
               t.(
                 "Die interne Notiz ist zu lang. Maximal 4.000 Zeichen.",
                 "The internal note is too long. Maximum 4,000 characters."
               )
           }}
        else
          note = insert_note(tenant_id, actor, review, body, operation_id)
          mentions = mentioned_users(tenant_id, review, body, actor.user_id)
          Deps.notifications().notify_mentions(tenant_id, review, note, actor.user)

          audit(tenant_id, actor, "review.offline_note_synced", review.id, %{
            noteId: operation_id,
            mentions: length(mentions),
            offlineOperationId: operation_id
          })

          current = Records.get_review(tenant_id, review.id)

          {200,
           %{
             ok: true,
             type: "note",
             noteId: operation_id,
             mentions: length(mentions),
             editVersion: current && current.edit_version
           }}
        end
    end
  end

  defp offline_type(_actor, _type, _id, _review, _app, _body, _expected, t),
    do: {400, %{ok: false, error: t.("Unbekannter Offline-Operationstyp.", "Unknown offline operation type.")}}

  # `Number(input.expectedVersion)` of the TS route followed by Number.isInteger: numeric strings ("5", " 5 ", "5.0"),
  # integral floats, booleans and null count; everything else is invalid (nil here).
  @doc false
  def js_integer(value) when is_integer(value), do: value
  def js_integer(value) when is_float(value) and trunc(value) == value, do: trunc(value)
  def js_integer(nil), do: 0
  def js_integer(true), do: 1
  def js_integer(false), do: 0

  def js_integer(value) when is_binary(value) do
    case String.trim(value) do
      "" ->
        0

      text ->
        case Float.parse(text) do
          {number, ""} when trunc(number) == number -> trunc(number)
          _ -> nil
        end
    end
  end

  def js_integer(_value), do: nil

  defp offline_manual_draft(actor, operation_id, review, app, body, expected, t) do
    tenant_id = actor.tenant_id
    maximum = max_chars(app)
    expected = js_integer(expected)

    cond do
      not Collaboration.user_can_work_on_review?(tenant_id, actor, review) ->
        {409,
         %{
           ok: false,
           error:
             t.(
               "Der Review ist dir nicht mehr zur Bearbeitung zugewiesen.",
               "The review is no longer assigned to you for editing."
             )
         }}

      not (is_integer(expected) and expected >= 0) ->
        {400, %{ok: false, error: t.("Ungültiger Bearbeitungsstand.", "Invalid edit version.")}}

      review.edit_version != expected ->
        {409,
         %{
           ok: false,
           conflict: true,
           error:
             t.(
               "Der Review wurde seit der Offline-Bearbeitung geändert.",
               "The review has changed since it was edited offline."
             ),
           currentEditVersion: review.edit_version
         }}

      String.length(body) > maximum ->
        {400,
         %{
           ok: false,
           error:
             t.(
               "Der Antworttext ist zu lang. Maximal #{maximum} Zeichen.",
               "The response text is too long. Maximum #{maximum} characters."
             )
         }}

      true ->
        version = Collaboration.next_draft_version(tenant_id, review.id)

        result =
          ReviewRelay.Repo.transaction(fn ->
            case Records.claim_version(tenant_id, review.id, expected, %{status: "draft_ready", error: nil}) do
              {:ok, _} ->
                Records.create!(tenant_id, ReviewDraft, %{
                  id: operation_id,
                  review_id: review.id,
                  body: body,
                  human_instruction: "manual-offline-sync",
                  status: "draft",
                  version_number: version,
                  source: "manual_offline",
                  created_by_user_id: actor.user_id
                })

              :conflict ->
                ReviewRelay.Repo.rollback(:conflict)
            end
          end)

        case result do
          {:ok, _draft} ->
            audit(tenant_id, actor, "review.offline_manual_draft_synced", review.id, %{
              draftId: operation_id,
              versionNumber: version,
              offlineOperationId: operation_id
            })

            {200,
             %{ok: true, type: "manual_draft", draftId: operation_id, versionNumber: version, editVersion: expected + 1}}

          {:error, _} ->
            current = Records.get_review(tenant_id, review.id)

            {409,
             %{
               ok: false,
               conflict: true,
               error:
                 t.(
                   "Der Review wurde während der Synchronisation geändert.",
                   "The review changed during synchronization."
                 ),
               currentEditVersion: current && current.edit_version
             }}
        end
    end
  end

  # --------------------------------------------------------------------------------------------- helpers

  defp audit(tenant_id, actor, event, review_id, detail) do
    ReviewRelay.Audit.log(tenant_id, event,
      entity_type: "review",
      entity_id: review_id,
      user_id: actor.user_id,
      actor: Records.actor_label(actor),
      detail: detail
    )
  end

  defp blank(""), do: nil
  defp blank(value), do: value

  @doc "Mention candidates: enabled users (except the author) with access to the app."
  def mention_candidates(tenant_id, app_id, author_id) do
    tenant_id
    |> Collaboration.users_for_app(app_id)
    |> Enum.reject(&(&1.id == author_id))
    |> Enum.map(fn %User{} = user -> %{username: user.username, display_name: user.display_name} end)
  end
end
