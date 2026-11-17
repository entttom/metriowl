defmodule ReviewRelayWeb.ReviewsLive.Show do
  @moduledoc """
  Review workspace `/reviews/:id` (`src/app/reviews/[id]/page.tsx`, `ReviewComposer.tsx`, `ReviewAiDrafts.tsx`,
  `OfflineReviewComposer.tsx`): assign/claim/release with the optimistic edit version, composer (manual, AI via
  `start_async`, template), drafts with gate badges and publish/delete, notes with @mentions and the audit timeline.
  Other sessions on the same review refresh through PubSub.
  """
  use ReviewRelayWeb, :live_view

  import ReviewRelayWeb.ReviewComponents
  import ReviewRelayWeb.ReviewsLive.Helpers

  require Ash.Query

  alias ReviewRelay.Auth.Access
  alias ReviewRelay.Reviews.{Actions, Collaboration, Deps, Display, Publishing, QualityGate, ReviewDraft, ReviewNote}
  alias ReviewRelay.Reviews.{Templates, WorkQueue, Workspace}
  alias ReviewRelay.Tenancy
  alias ReviewRelayWeb.{Format, UILabels}

  @events %{
    "review.web_ai_draft_created" => {"KI-Entwurf im Web erstellt", "AI draft created on web"},
    "review.web_manual_draft_created" => {"Manueller Entwurf im Web erstellt", "Manual draft created on web"},
    "review.offline_manual_draft_synced" => {"Offline-Entwurf synchronisiert", "Offline draft synchronized"},
    "review.offline_note_synced" => {"Offline-Notiz synchronisiert", "Offline note synchronized"},
    "review.draft_created" => {"KI-Entwurf über Telegram erstellt", "AI draft created via Telegram"},
    "review.manual_draft_created" => {"Manueller Entwurf über Telegram erstellt", "Manual draft created via Telegram"},
    "review.notified" => {"Review an Telegram gesendet", "Review sent to Telegram"},
    "review.snoozed" => {"Review zurückgestellt", "Review snoozed"},
    "review.snooze_expired" => {"Zurückstellung abgelaufen", "Snooze expired"},
    "review.assigned" => {"Review zugewiesen", "Review assigned"},
    "review.unassigned" => {"Zuweisung aufgehoben", "Assignment removed"},
    "review.note_added" => {"Interne Notiz hinzugefügt", "Internal note added"},
    "review.publish_failed" => {"Veröffentlichung fehlgeschlagen", "Publishing failed"},
    "review.inbox_zero_action" => {"Entscheidung im Fokusmodus", "Focus mode decision"},
    "review.priority_set" => {"Priorität gesetzt", "Priority set"},
    "review.label_added" => {"Label hinzugefügt", "Label added"},
    "review.label_removed" => {"Label entfernt", "Label removed"},
    "review.triaged" => {"Automatisch eingeordnet", "Automatically triaged"},
    "review.sla_breached" => {"SLA überschritten – eskaliert", "SLA breached – escalated"},
    "review.sla_warning" => {"SLA-Warnung", "SLA warning"},
    "review.severity_escalated" => {"Schweregrad eskaliert", "Severity escalated"},
    "review.approval_requested" => {"Zur Freigabe eingereicht", "Submitted for approval"},
    "review.quality_gate_checked" => {"Antwortprüfung durchgeführt", "Response check run"},
    "review.quality_gate_overridden" => {"Antwortprüfung übersteuert", "Response check overridden"},
    "review.web_ai_draft_deleted" => {"KI-Entwurf gelöscht", "AI draft deleted"},
    "review.template_draft_created" => {"Entwurf aus Vorlage erstellt", "Draft created from template"},
    "review.detail_request_drafted" => {"Rückfrage-Entwurf erstellt", "Follow-up draft created"},
    "review.escalated" => {"An Support/Entwicklung übergeben", "Escalated to support/development"},
    "review.escalation_resolved" => {"Übergabe erledigt", "Escalation resolved"},
    "review.support_handoff_created" => {"Support-Link erstellt", "Support link created"},
    "review.support_ticket_created" => {"Support-Ticket angelegt", "Support ticket created"},
    "review.external_issue_created" => {"Entwicklungs-Ticket angelegt", "Development issue created"},
    "review.spam_state_changed" => {"Inhaltsprüfung geändert", "Content screening changed"},
    "review.labels_ai_classified" => {"Labels per KI zugeordnet", "Labels classified by AI"},
    "review.labels_auto_classified" => {"Labels automatisch zugeordnet", "Labels auto-classified"},
    "review.updated_by_reviewer" => {"Vom Reviewer geändert", "Updated by reviewer"},
    "review.publish_reconciled" => {"Store-Status abgeglichen", "Store status reconciled"},
    "review.api_publish_failed" => {"Veröffentlichung per API fehlgeschlagen", "API publishing failed"},
    "review.google_play_imported" => {"Aus Google Play importiert", "Imported from Google Play"},
    "review.ai_enriched" => {"KI-Analyse ergänzt", "AI analysis added"},
    "review.ai_enrichment_failed" => {"KI-Analyse fehlgeschlagen", "AI analysis failed"}
  }

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    {review, app} = load_review!(socket, id)

    if connected?(socket),
      do: Phoenix.PubSub.subscribe(ReviewRelay.PubSub, topic(tenant_id(socket), review.id))

    {:ok,
     socket |> assign(review_id: review.id, ai_busy: false, page_title: review.title || "Review") |> load(review, app)}
  end

  defp topic(tenant_id, review_id), do: "reviews:#{tenant_id}:#{review_id}"

  defp broadcast(socket) do
    Phoenix.PubSub.broadcast_from(
      ReviewRelay.PubSub,
      self(),
      topic(tenant_id(socket), socket.assigns.review_id),
      :review_changed
    )
  end

  defp reload(socket) do
    {review, app} = load_review!(socket, socket.assigns.review_id)
    load(socket, review, app)
  end

  defp load(socket, review, app) do
    actor = actor(socket)
    tenant_id = actor.tenant_id
    opts = Tenancy.opts(actor)
    review = Ash.load!(review, [:triage_state, label_assignments: :label], opts)
    review_id = review.id

    drafts =
      ReviewDraft
      |> Ash.Query.filter(review_id == ^review_id and status not in ["manual_input", "consumed"])
      |> Ash.Query.sort(version_number: :desc)
      |> Ash.read!(opts)

    notes =
      ReviewNote |> Ash.Query.filter(review_id == ^review_id) |> Ash.Query.sort(created_at: :desc) |> Ash.read!(opts)

    # The audit log as a whole is admin-only; the history of this one review belongs to the review and is shown to
    # everyone who may open it (access to the review was checked above), hence the system read.
    history =
      ReviewRelay.Accounts.AuditLog
      |> Ash.Query.filter(entity_id == ^review_id)
      |> Ash.Query.sort(created_at: :desc)
      |> Ash.read!(Tenancy.system_opts(tenant_id))

    users = Ash.read!(ReviewRelay.Accounts.User, opts)
    can_respond = Collaboration.user_can_work_on_review?(tenant_id, actor, review)

    needs_approval =
      actor.role != "admin" and can_respond and
        match?(%{required: true}, Deps.approval_policies().decide(tenant_id, review, nil, actor.role))

    assign(socket,
      review: review,
      app: app,
      now: DateTime.utc_now(),
      role_can_edit: Access.can_edit_reviews?(actor),
      can_respond: can_respond,
      needs_approval: needs_approval,
      drafts: drafts,
      gates: QualityGate.latest_for_drafts(tenant_id, Enum.map(drafts, & &1.id)),
      notes: notes,
      history: history,
      names: Map.new(users, &{&1.id, &1.display_name}),
      telegram_names:
        users |> Enum.filter(& &1.telegram_user_id) |> Map.new(&{to_string(&1.telegram_user_id), &1.display_name}),
      assignees: Collaboration.assignable_users(tenant_id, app.id),
      mention_candidates: Workspace.mention_candidates(tenant_id, app.id, actor.user_id),
      labels: WorkQueue.label_names(review),
      translation:
        tenant_id
        |> ReviewRelay.Reviews.Context.translations(review.id)
        |> Enum.find(&(&1.kind == "review_translation")),
      templates: if(can_respond, do: Templates.for_app(tenant_id, app.id), else: []),
      store: Display.review_store_name(review),
      max_chars: Workspace.max_chars(app)
    )
  end

  @impl true
  def handle_info(:review_changed, socket), do: {:noreply, reload(socket)}
  def handle_info(_message, socket), do: {:noreply, socket}

  # --------------------------------------------------------------------------------------------- events

  @impl true
  def handle_event("assign", params, socket) do
    actor = actor(socket)
    review = socket.assigns.review
    action = Map.get(params, "action", "assign")
    action = if action in ["claim", "release"], do: String.to_existing_atom(action), else: :assign

    socket =
      if Access.can_edit_reviews?(actor) do
        result =
          Actions.assign(tenant_id(socket), actor, review, socket.assigns.app, action,
            assigned_user_id: params["assignedUserId"],
            expected_version: parse_int(params["editVersion"], -1)
          )

        assign_feedback(socket, result)
      else
        flash(
          socket,
          :error,
          {"Du hast keine Berechtigung, Reviews zuzuweisen.", "You do not have permission to assign reviews."}
        )
      end

    {:noreply, socket |> reload() |> tap(&broadcast/1)}
  end

  def handle_event("compose", %{"intent" => "ai"} = params, socket) do
    actor = actor(socket)
    review_id = socket.assigns.review.id
    version = parse_int(params["editVersion"], -1)
    instruction = params["instruction"]
    include_notes = params["includeNotes"] == "1"

    socket =
      socket
      |> assign(ai_busy: true)
      |> start_async(:ai_draft, fn ->
        Workspace.create_ai_draft(actor, review_id, version, instruction, include_notes)
      end)

    {:noreply, socket}
  end

  def handle_event("compose", %{"intent" => "template"} = params, socket) do
    socket =
      if params["templateId"] in [nil, ""] do
        flash(socket, :error, {"Bitte zuerst eine Vorlage auswählen.", "Please choose a template first."})
      else
        result =
          Workspace.apply_template(
            actor(socket),
            socket.assigns.review.id,
            parse_int(params["editVersion"], -1),
            params["templateId"]
          )

        feedback(socket, result)
      end

    {:noreply, socket |> reload() |> tap(&broadcast/1)}
  end

  def handle_event("compose", params, socket) do
    result =
      Workspace.save_manual_draft(
        actor(socket),
        socket.assigns.review.id,
        parse_int(params["editVersion"], -1),
        params["body"]
      )

    socket = feedback(socket, result)
    socket = if match?({:ok, _}, result), do: push_event(socket, "composer:clear", %{}), else: socket
    {:noreply, socket |> reload() |> tap(&broadcast/1)}
  end

  def handle_event("publish", %{"draftId" => draft_id} = params, socket) do
    result =
      Publishing.publish(tenant_id(socket), actor(socket), socket.assigns.review.id, draft_id,
        edit_version: parse_int(params["editVersion"], -1),
        source: "web"
      )

    case result do
      {:quality_gate, _gate} ->
        {:noreply,
         push_navigate(socket,
           to: "/reviews/#{socket.assigns.review.id}/quality-gate?draftId=#{URI.encode_www_form(draft_id)}"
         )}

      other ->
        {:noreply, socket |> feedback(other) |> reload() |> tap(&broadcast/1)}
    end
  end

  def handle_event("delete_draft", %{"draft_id" => draft_id} = params, socket) do
    result = Workspace.delete_ai_draft(actor(socket), draft_id, parse_int(params["edit_version"], -1))
    {:noreply, socket |> feedback(result) |> reload() |> tap(&broadcast/1)}
  end

  def handle_event("add_note", %{"body" => body}, socket) do
    result = Workspace.add_note(actor(socket), socket.assigns.review.id, body)
    socket = feedback(socket, result)
    socket = if match?({:ok, _}, result), do: push_event(socket, "note:clear", %{}), else: socket
    {:noreply, socket |> reload() |> tap(&broadcast/1)}
  end

  # Sent by the OfflineComposer hook after queued offline operations were synchronized.
  def handle_event("offline_synced", params, socket) do
    socket =
      if (params["synced"] || 0) > 0,
        do: flash(socket, :info, {"Offline-Änderungen wurden synchronisiert.", "Offline changes were synchronized."}),
        else: socket

    {:noreply, socket |> reload() |> tap(&broadcast/1)}
  end

  @impl true
  def handle_async(:ai_draft, {:ok, result}, socket) do
    # TS ReviewComposer: after a created AI draft the instruction and the notes checkbox are reset (the text stays)
    socket = if match?({:ok, _}, result), do: push_event(socket, "composer:ai-done", %{}), else: socket
    {:noreply, socket |> assign(ai_busy: false) |> feedback(result) |> reload() |> tap(&broadcast/1)}
  end

  def handle_async(:ai_draft, {:exit, _reason}, socket) do
    {:noreply,
     socket
     |> assign(ai_busy: false)
     |> flash(:error, {"Der KI-Entwurf konnte nicht erstellt werden.", "The AI draft could not be created."})}
  end

  defp assign_feedback(socket, {:ok, %{assigned_user_id: id}}) do
    text =
      cond do
        id == actor(socket).user_id -> {"Review wurde dir zugewiesen.", "The review was assigned to you."}
        id -> {"Review wurde zugewiesen.", "The review was assigned."}
        true -> {"Zuweisung wurde aufgehoben.", "The assignment was removed."}
      end

    flash(socket, :info, text)
  end

  defp assign_feedback(socket, {:error, reason}) do
    case reason do
      :already_assigned ->
        flash(
          socket,
          :error,
          {"Dieser Review ist bereits einem anderen Bearbeiter zugewiesen.",
           "This review is already assigned to another editor."},
          {"Bitte einen Admin um Umverteilung bitten.", "Please ask an admin to reassign it."}
        )

      :not_own ->
        flash(
          socket,
          :error,
          {"Du kannst nur deine eigene Zuweisung lösen.", "You can only release your own assignment."}
        )

      :admin_only ->
        flash(
          socket,
          :error,
          {"Nur Admins können Reviews anderen Benutzern zuweisen.", "Only admins can assign reviews to other users."}
        )

      :invalid_assignee ->
        flash(
          socket,
          :error,
          {"Dieser Benutzer kann der App nicht als Bearbeiter zugewiesen werden.",
           "This user cannot be assigned as an editor for this app."}
        )

      :conflict ->
        flash(
          socket,
          :error,
          {"Der Review wurde zwischenzeitlich von jemand anderem geändert.",
           "The review was changed by someone else in the meantime."},
          {"Die Ansicht wird aktualisiert. Bitte die Zuweisung danach erneut durchführen.",
           "The view is being refreshed. Please repeat the assignment afterwards."}
        )

      _ ->
        flash(
          socket,
          :error,
          {"Du hast keine Berechtigung, Reviews zuzuweisen.", "You do not have permission to assign reviews."}
        )
    end
  end

  # --------------------------------------------------------------------------------------------- view helpers

  defp event_label(event, locale, store) do
    case event do
      "review.web_published" ->
        ReviewRelayWeb.I18n.tr(locale, "Antwort im Web an #{store} gesendet", "Response sent to #{store} from web")

      "review.api_published" ->
        ReviewRelayWeb.I18n.tr(locale, "Antwort per API an #{store} gesendet", "Response sent to #{store} via API")

      "review.submitted" ->
        ReviewRelayWeb.I18n.tr(
          locale,
          "Antwort über Telegram an #{store} gesendet",
          "Response sent to #{store} via Telegram"
        )

      _ ->
        case Map.get(@events, event) do
          {de, en} -> ReviewRelayWeb.I18n.tr(locale, de, en)
          nil -> UILabels.humanize(String.replace_prefix(event, "review.", ""))
        end
    end
  end

  defp history_actor(entry, names, telegram_names) do
    telegram_id = if is_binary(entry.actor), do: String.replace_prefix(entry.actor, "telegram:", "")

    cond do
      entry.user_id ->
        Map.get(names, entry.user_id) || entry.actor || "—"

      is_binary(entry.actor) and String.starts_with?(entry.actor, "telegram:") and
          Map.has_key?(telegram_names, telegram_id) ->
        "#{telegram_names[telegram_id]} · Telegram"

      true ->
        entry.actor || "System"
    end
  end

  defp language_name(nil, _locale), do: nil

  defp language_name(code, locale) do
    base = code |> String.split(~r/[-_]/) |> hd() |> String.downcase()

    names = %{
      "de" => {"Deutsch", "German"},
      "en" => {"Englisch", "English"},
      "fr" => {"Französisch", "French"},
      "es" => {"Spanisch", "Spanish"},
      "it" => {"Italienisch", "Italian"},
      "nl" => {"Niederländisch", "Dutch"},
      "pt" => {"Portugiesisch", "Portuguese"},
      "pl" => {"Polnisch", "Polish"},
      "tr" => {"Türkisch", "Turkish"},
      "ru" => {"Russisch", "Russian"},
      "ja" => {"Japanisch", "Japanese"},
      "zh" => {"Chinesisch", "Chinese"},
      # further App Store / Google Play languages (CLDR names as returned by Intl.DisplayNames in the TS page);
      # codes outside this list are shown as the code itself (PORTING decision 10)
      "ar" => {"Arabisch", "Arabic"},
      "bg" => {"Bulgarisch", "Bulgarian"},
      "bn" => {"Bengalisch", "Bangla"},
      "ca" => {"Katalanisch", "Catalan"},
      "cs" => {"Tschechisch", "Czech"},
      "da" => {"Dänisch", "Danish"},
      "el" => {"Griechisch", "Greek"},
      "et" => {"Estnisch", "Estonian"},
      "fa" => {"Persisch", "Persian"},
      "fi" => {"Finnisch", "Finnish"},
      "fil" => {"Filipino", "Filipino"},
      "he" => {"Hebräisch", "Hebrew"},
      "hi" => {"Hindi", "Hindi"},
      "hr" => {"Kroatisch", "Croatian"},
      "hu" => {"Ungarisch", "Hungarian"},
      "id" => {"Indonesisch", "Indonesian"},
      "ko" => {"Koreanisch", "Korean"},
      "lt" => {"Litauisch", "Lithuanian"},
      "lv" => {"Lettisch", "Latvian"},
      "ms" => {"Malaiisch", "Malay"},
      "nb" => {"Norwegisch (Bokmål)", "Norwegian Bokmål"},
      "no" => {"Norwegisch", "Norwegian"},
      "ro" => {"Rumänisch", "Romanian"},
      "sk" => {"Slowakisch", "Slovak"},
      "sl" => {"Slowenisch", "Slovenian"},
      "sr" => {"Serbisch", "Serbian"},
      "sv" => {"Schwedisch", "Swedish"},
      "ta" => {"Tamil", "Tamil"},
      "th" => {"Thailändisch", "Thai"},
      "uk" => {"Ukrainisch", "Ukrainian"},
      "ur" => {"Urdu", "Urdu"},
      "vi" => {"Vietnamesisch", "Vietnamese"}
    }

    case Map.get(names, base) do
      {de, en} -> ReviewRelayWeb.I18n.tr(locale, de, en)
      nil -> code
    end
  end

  defp facts(assigns) do
    review = assigns.review
    l = assigns.locale
    t = fn de, en -> ReviewRelayWeb.I18n.tr(l, de, en) end
    triage = if is_struct(review.triage_state), do: review.triage_state

    [
      {t.("Autor", "Reviewer"), review.reviewer_nickname || t.("Unbekannt", "Unknown")},
      {t.("Datum", "Date"), Format.date_time(review.apple_created_at || review.created_at, l)},
      {"Store", assigns.store},
      {t.("Version", "Version"),
       if(review.app_version,
         do: review.app_version <> if(review.platform, do: " · " <> Display.platform_name(review.platform), else: ""),
         else: t.("Nicht zugeordnet", "Not mapped")
       )},
      {t.("Land", "Country"), review.territory},
      {t.("Sprache", "Language"), language_name(review.detected_language || review.source_locale, l)},
      {t.("Priorität", "Priority"), triage && UILabels.priority_label(triage.priority, l)},
      {t.("Route", "Route"), triage && UILabels.route_label(triage.route, l)}
    ]
    |> Enum.filter(fn {_, v} -> v not in [nil, ""] end)
  end

  defp manual?(draft), do: not Workspace.ai_draft?(draft)

  defp draft_badge("awaiting_approval"), do: "badge warn"
  defp draft_badge(status) when status in ["published", "submitted"], do: "badge good"
  defp draft_badge("rejected"), do: "badge bad"
  defp draft_badge(_), do: "badge"

  defp gate_badge("block"), do: "badge bad"
  defp gate_badge("warning"), do: "badge warn"
  defp gate_badge(_), do: "badge good"

  defp translation_language("German", locale), do: ReviewRelayWeb.I18n.tr(locale, "Deutsch", "German")
  defp translation_language("English", locale), do: ReviewRelayWeb.I18n.tr(locale, "Englisch", "English")
  defp translation_language(lang, _), do: lang

  @impl true
  def render(assigns) do
    assigns =
      assign(assigns,
        assigned_name:
          assigns.review.assigned_user_id &&
            (Map.get(assigns.names, assigns.review.assigned_user_id) ||
               ReviewRelayWeb.I18n.tr(assigns.locale, "Unbekannter Benutzer", "Unknown user")),
        closed: Display.closed_status?(assigns.review.status),
        store_state: Display.response_state_label(assigns.review.published_response_state, assigns.locale),
        open_drafts: Enum.count(assigns.drafts, &(&1.status in ["draft", "awaiting_approval"])),
        facts: facts(assigns),
        admin: assigns.current_actor.role == "admin",
        user_id: assigns.current_actor.user_id,
        triage: if(is_struct(assigns.review.triage_state), do: assigns.review.triage_state)
      )

    ~H"""
    <Layouts.app
      flash={@flash}
      current_actor={@current_actor}
      nav_counts={@nav_counts}
      current_path={@current_path}
      locale={@locale}
      theme={@theme}
    >
      <.workspace_header review={@review} app_name={@app.name} locale={@locale} active="overview" now={@now}>
        <:side>
          <.review_status status={@review.status} locale={@locale} />
          <.priority_tag priority={@triage && @triage.priority} route={@triage && @triage.route} locale={@locale} />
        </:side>
      </.workspace_header>

      <div class="rdStatusBar">
        <div class="rdField">
          <span class="rdFieldLabel">{txc("owner", "Zuständig", "Assignee")}</span>
          <%= if @assigned_name do %>
            <strong title={@review.assigned_at && Format.date_time(@review.assigned_at, @locale)}>{if @review.assigned_user_id ==
                                                                                                        @user_id,
                                                                                                      do:
                                                                                                        "#{@assigned_name} (#{tx("ich", "me")})",
                                                                                                      else: @assigned_name}</strong>
          <% else %>
            <span class="muted">{tx("Nicht zugewiesen", "Unassigned")}</span>
          <% end %>
        </div>
        <div :if={@review.sla_due_at && !@closed} class="rdField">
          <span class="rdFieldLabel">SLA</span>
          <.sla_tag status={@review.status} sla_due_at={@review.sla_due_at} locale={@locale} now={@now} />
          <small :if={@review.sla_breached_at} class="muted" title={Format.date_time(@review.sla_breached_at, @locale)}>{tx(
            "eskaliert",
            "escalated"
          )}</small>
        </div>
        <div :if={@role_can_edit} class="rdAssign">
          <form :if={!@review.assigned_user_id} phx-submit="assign">
            <input type="hidden" name="editVersion" value={@review.edit_version} />
            <input type="hidden" name="action" value="claim" />
            <button class="button">{tx("Mir zuweisen", "Assign to me")}</button>
          </form>
          <form :if={@review.assigned_user_id == @user_id and !@admin} phx-submit="assign">
            <input type="hidden" name="editVersion" value={@review.edit_version} />
            <input type="hidden" name="action" value="release" />
            <button class="button secondary">{tx("Zuweisung lösen", "Release")}</button>
          </form>
          <form :if={@admin} class="inline" phx-submit="assign" id="rd-assign-form">
            <input type="hidden" name="editVersion" value={@review.edit_version} />
            <input type="hidden" name="action" value="assign" />
            <select name="assignedUserId" aria-label={tx("Zuständig", "Assignee")}>
              <option value="">{tx("Nicht zugewiesen", "Unassigned")}</option>
              <option :for={user <- @assignees} value={user.id} selected={user.id == @review.assigned_user_id}>
                {user.display_name}
              </option>
            </select>
            <button class="button secondary">{tx("Zuweisen", "Assign")}</button>
          </form>
        </div>
      </div>

      <div class="rdWorkspace">
        <div class="rdColumn">
          <section class="card rdReview" aria-labelledby="review-text-title">
            <h2 id="review-text-title" class="srOnly">{tx("Review", "Review")}</h2>
            <div class="rdRating">
              <.stars rating={@review.rating} size="lg" locale={@locale} /><strong>{@review.rating}/5</strong>
            </div>
            <h3 :if={Display.headline(@review.title)} class="rdTitle">{Display.headline(@review.title)}</h3>
            <%!-- .reviewBody keeps whitespace (pre-wrap): the text must touch the tags, so no formatter line breaks --%>
            <p :if={@review.body} class="reviewBody" phx-no-format>{String.trim(@review.body)}</p>
            <p :if={!@review.body} class="reviewBody" phx-no-format><span class="muted">{tx("Kein Bewertungstext", "No review text")}</span></p>
            <div :if={@translation} class="rdSection">
              <strong>{tx("Übersetzung", "Translation")} · {translation_language(@translation.target_language, @locale)}</strong>
              <p phx-no-format>{String.trim(@translation.body)}</p>
            </div>
            <dl class="rdFacts">
              <div :for={{label, value} <- @facts}>
                <dt>{label}</dt><dd>{value}</dd>
              </div>
            </dl>
            <div :if={@labels != []} class="rdChips" aria-label="Labels">
              <span :for={name <- @labels} class="rqLabel">{name}</span>
            </div>
            <ReviewRelayWeb.DemoComponents.store_preview
              :if={
                @review.published_response_body && ReviewRelay.DemoMode.simulated_response?(@review.published_response_id)
              }
              review={@review}
              store={@store}
              locale={@locale}
            />
            <div
              :if={
                @review.published_response_body && !ReviewRelay.DemoMode.simulated_response?(@review.published_response_id)
              }
              class="rdSection rdGood"
            >
              <strong>{tx("Öffentliche Antwort", "Public response")}{if @store_state, do: " · #{@store}: #{@store_state}"}</strong>
              <p phx-no-format>{String.trim(@review.published_response_body)}</p>
            </div>
            <div :if={@review.error} class="rdSection rdBad">
              <strong>{tx("Verarbeitung fehlgeschlagen", "Processing failed")}</strong>
              <p phx-no-format>{tx(
                "Die letzte Verarbeitung konnte nicht abgeschlossen werden. Versuche die Aktion erneut oder wende dich an die Administration.",
                "The last processing attempt could not be completed. Try the action again or contact an administrator."
              )}</p>
              <details :if={@admin} class="helpDisclosure">
                <summary>{tx("Technische Details", "Technical details")}</summary>
                <div class="helpDisclosureBody"><pre class="error">{@review.error}</pre></div>
              </details>
            </div>
            <div class="rdLinks">
              <.link navigate={"/reviews/#{@review.id}/similar"}>{tx(
                "Ähnliche Reviews & Antwortbeispiele",
                "Similar reviews & examples"
              )} →</.link>
              <.link navigate={"/reviews/#{@review.id}/tools"}>
                {if @labels != [],
                  do: tx("Labels bearbeiten", "Edit labels"),
                  else: tx("Labels, Übersetzung & Übergabe", "Labels, translation & escalation")} →
              </.link>
            </div>
          </section>
        </div>

        <div class="rdColumn">
          <section class="card rdComposer" aria-labelledby="composer-title">
            <div class="rdComposerHead">
              <h2 id="composer-title">{tx("Antwort", "Response")}</h2>
              <span class="rdLiveStatus" aria-live="polite">
                <.review_status status={@review.status} locale={@locale} />
                <span :if={@store_state} class="badge" title={"#{@store}: #{@store_state}"}>{@store}: {@store_state}</span>
              </span>
            </div>
            <%= if @can_respond do %>
              <div class="stack rcRoot">
                <form
                  class="rcForm"
                  id={"composer-form-#{@review.id}"}
                  phx-submit="compose"
                  phx-hook="OfflineComposer"
                  data-offline-type="manual_draft"
                  data-review-id={@review.id}
                  data-user-id={@user_id}
                  data-edit-version={@review.edit_version}
                  data-locale={@locale}
                >
                  <input type="hidden" name="editVersion" value={@review.edit_version} />
                  <label class="rcLabel" for={"composer-#{@review.id}"}>{tx("Antworttext", "Response text")}</label>
                  <textarea
                    id={"composer-#{@review.id}"}
                    class="rcText"
                    name="body"
                    phx-hook="ComposerText"
                    required
                    phx-update="ignore"
                    maxlength={@max_chars}
                    data-max={@max_chars}
                    aria-describedby={"composer-help-#{@review.id}"}
                    placeholder={
                      tx(
                        "Öffentliche Antwort schreiben – oder mit KI entwerfen lassen …",
                        "Write the public response – or let AI draft it …"
                      )
                    }
                  ></textarea>
                  <div class="rcMeta" id={"composer-help-#{@review.id}"}>
                    <span>{tx("Öffentlich sichtbar, sobald veröffentlicht.", "Publicly visible once published.")}</span>
                    <span class="rcCount" data-composer-count>0 / {Format.int(@max_chars, @locale)}</span>
                  </div>
                  <div class="rcToolbar">
                    <button
                      type="submit"
                      name="intent"
                      value="ai"
                      class="button secondary rcAi"
                      disabled={@ai_busy}
                      aria-describedby={"composer-ai-#{@review.id}"}
                      formnovalidate
                    >
                      <span aria-hidden="true">✦</span>{if @ai_busy,
                        do: tx("KI schreibt …", "AI is writing …"),
                        else: tx("Mit KI entwerfen", "Draft with AI")}
                    </button>
                    <button type="submit" name="intent" value="save" class="button rcSave">{tx(
                      "Als Entwurf speichern",
                      "Save as draft"
                    )}</button>
                  </div>
                  <details class="rcHint">
                    <summary>{tx("Hinweis an die KI (optional)", "Instruction for AI (optional)")}</summary>
                    <div class="rcHintBody" id={"composer-ai-#{@review.id}"}>
                      <label>
                        {tx("Was soll die KI beachten?", "What should the AI keep in mind?")}
                        <textarea
                          name="instruction"
                          placeholder={
                            tx(
                              "z. B. Bedanke dich und erwähne, dass wir das Problem prüfen.",
                              "e.g. Thank them and mention that we are investigating the issue."
                            )
                          }
                        ></textarea>
                      </label>
                      <label :if={@notes != []} class="checkRow"><input type="checkbox" name="includeNotes" value="1" /> {tx(
                        "Interne Notizen als zusätzlichen KI-Kontext verwenden",
                        "Use internal notes as additional AI context"
                      )}</label>
                      <small class="muted">{tx(
                        "Der KI-Entwurf wird als neue Version gespeichert; dein Text im Editor bleibt unverändert.",
                        "The AI draft is saved as a new version; your text in the composer stays as it is."
                      )}</small>
                    </div>
                  </details>
                  <div :if={@templates != []} class="rcTemplates">
                    <label>
                      {tx("Vorlage", "Template")}
                      <select name="templateId">
                        <option value="" disabled selected>{tx("Vorlage auswählen …", "Choose a template …")}</option>
                        <option :for={template <- @templates} value={template.id}>
                          {template.name} · {if template.kind == "ai_instruction",
                            do: tx("KI-Anweisung", "AI instruction"),
                            else: tx("Antworttext", "Response text")}{if template.app_id,
                            do: tx(" · nur diese App", " · this app only")}
                        </option>
                      </select>
                    </label>
                    <button
                      type="submit"
                      name="intent"
                      value="template"
                      class="button secondary"
                      formnovalidate
                      data-confirm-unsaved={
                        tx(
                          "Dein ungespeicherter Text im Editor geht dabei verloren. Vorlage trotzdem übernehmen?",
                          "Your unsaved text in the composer will be lost. Apply the template anyway?"
                        )
                      }
                    >{tx("Als Version übernehmen", "Apply as version")}</button>
                  </div>
                  <small class="muted rcApproval">
                    {if @needs_approval,
                      do:
                        tx(
                          "Für diese App ist eine Admin-Freigabe nötig: Entwürfe werden zur Freigabe eingereicht, nicht direkt veröffentlicht.",
                          "This app requires admin approval: drafts are submitted for approval, not published directly."
                        ),
                      else:
                        tx(
                          "Gespeicherte Entwürfe erscheinen unten als Version. Erst „In %{store} veröffentlichen“ sendet die Antwort. Ohne Verbindung wird dein Entwurf lokal vorgemerkt.",
                          "Saved drafts appear below as a version. Only “Publish to %{store}” sends the response. Without a connection your draft is queued locally.",
                          store: @store
                        )}
                  </small>
                </form>
                <div
                  class="notice"
                  id={"offline-notice-draft-#{@review.id}"}
                  phx-update="ignore"
                  data-offline-notice
                  hidden
                >
                </div>
              </div>
            <% else %>
              <%= cond do %>
                <% @review.status == "awaiting_approval" -> %>
                  <div class="notice">
                    <strong>{tx("Wartet auf Admin-Freigabe", "Waiting for admin approval")}</strong>
                    <p>
                      {if @admin,
                        do:
                          tx(
                            "Prüfe die eingereichte Version unten oder in den Freigaben.",
                            "Review the submitted version below or in Approvals."
                          ),
                        else:
                          tx(
                            "Die eingereichte Antwort wird von einem Admin geprüft. Bis zur Entscheidung sind keine Änderungen möglich.",
                            "An admin is reviewing the submitted response. No changes are possible until a decision is made."
                          )}
                    </p>
                    <.link :if={@admin} navigate="/approvals">{tx("Zu den Freigaben", "Open approvals")} →</.link>
                  </div>
                <% @current_actor.role == "viewer" -> %>
                  <div class="notice">
                    {tx(
                      "Du hast Leserechte für diese App. Antworten können nur Admins und Bearbeiter erstellen oder veröffentlichen.",
                      "You have read access to this app. Only admins and editors can create or publish responses."
                    )}
                  </div>
                <% !@review.assigned_user_id -> %>
                  <div class="notice">
                    {tx(
                      "Übernimm den Review zuerst mit „Mir zuweisen“, bevor du eine Antwort erstellst.",
                      "Assign the review to yourself before creating a response."
                    )}
                  </div>
                <% true -> %>
                  <div class="notice">
                    {tx("Dieser Review wird von %{name} bearbeitet.", "This review is being handled by %{name}.",
                      name: @assigned_name || tx("einem anderen Bearbeiter", "another editor")
                    )}
                  </div>
              <% end %>
            <% end %>
          </section>

          <section class="card" aria-labelledby="versions-title">
            <h2 id="versions-title" class="rdCardTitle">
              {tx("Entwürfe & Versionen", "Drafts & versions")}<span :if={@open_drafts > 0} class="muted"> · {open_count(
                @open_drafts
              )}</span>
            </h2>
            <div class="stack rdDrafts">
              <div
                :for={{draft, gate} <- Enum.map(@drafts, &{&1, @gates[&1.id]})}
                class="draftCard"
                data-draft-source={if manual?(draft), do: "manual", else: "ai"}
                id={"draft-#{draft.id}"}
              >
                <div class="rdDraftHead">
                  <strong>{tx("Version", "Version")} {draft.version_number}</strong>
                  <span class="badge">{if manual?(draft), do: tx("Manuell", "Manual"), else: tx("KI", "AI")}</span>
                  <span class={draft_badge(draft.status)}>{UILabels.draft_status_label(draft.status, @locale)}</span>
                  <.link
                    :if={gate}
                    class={gate_badge(gate.status)}
                    navigate={"/reviews/#{@review.id}/quality-gate?draftId=#{URI.encode_www_form(draft.id)}"}
                    title={tx("Antwortprüfung öffnen", "Open response check")}
                  >{tx("Prüfung", "Check")}: {UILabels.quality_status_label(gate.status, @locale)}</.link>
                  <small>
                    <.rel_time value={draft.created_at} locale={@locale} now={@now} />{cond do
                      draft.created_by_user_id ->
                        " · " <> (Map.get(@names, draft.created_by_user_id) || tx("Benutzer", "User"))

                      String.ends_with?(draft.source, "telegram") ->
                        " · Telegram"

                      true ->
                        ""
                    end}
                  </small>
                </div>
                <p class="reviewBody">{draft.body}</p>
                <div
                  :if={
                    @can_respond and
                      (draft.status == "draft" or (draft.status == "awaiting_approval" and @admin) or
                         draft.status == "rejected")
                  }
                  class="rdDraftActions"
                  data-draft-actions="1"
                >
                  <form
                    :if={draft.status == "draft" or (draft.status == "awaiting_approval" and @admin)}
                    phx-submit="publish"
                  >
                    <input type="hidden" name="draftId" value={draft.id} />
                    <input type="hidden" name="editVersion" value={@review.edit_version} />
                    <button class="button">
                      <%= cond do %>
                        <% draft.status == "awaiting_approval" -> %>
                          {tx("Freigeben & veröffentlichen", "Approve & publish")}
                        <% @needs_approval -> %>
                          {tx("Zur Freigabe einreichen", "Submit for approval")}
                        <% true -> %>
                          {tx("In %{store} veröffentlichen", "Publish to %{store}", store: @store)}
                      <% end %>
                    </button>
                  </form>
                  <button
                    :if={draft.status in ["draft", "rejected"]}
                    type="button"
                    class="button secondary"
                    phx-click={JS.dispatch("composer:load", to: "#composer-#{@review.id}", detail: %{body: draft.body})}
                  >{tx("Im Editor bearbeiten", "Edit in composer")}</button>
                  <button
                    :if={draft.status == "draft" and not manual?(draft)}
                    type="button"
                    class="button secondary"
                    phx-click="delete_draft"
                    phx-value-draft_id={draft.id}
                    phx-value-edit_version={@review.edit_version}
                    data-confirm={tx("Diesen KI-Entwurf wirklich löschen?", "Delete this AI draft?")}
                  >{tx("Löschen", "Delete")}</button>
                </div>
              </div>
              <p :if={@drafts == []} class="muted">
                {tx(
                  "Noch keine Entwürfe. Schreib oben eine Antwort oder lass sie mit KI entwerfen.",
                  "No drafts yet. Write a response above or let AI draft one."
                )}
              </p>
            </div>
          </section>
        </div>
      </div>

      <div class="rdBelow">
        <section class="card" aria-labelledby="notes-title">
          <h2 id="notes-title" class="rdCardTitle">
            {tx("Interne Notizen", "Internal notes")}<span :if={@notes != []} class="muted"> · {length(@notes)}</span>
          </h2>
          <div :if={@role_can_edit} class="stack">
            <form
              class="stack"
              id={"note-form-#{@review.id}"}
              phx-submit="add_note"
              phx-hook="OfflineComposer"
              data-offline-type="note"
              data-review-id={@review.id}
              data-user-id={@user_id}
              data-edit-version={@review.edit_version}
              data-locale={@locale}
            >
              <label>
                {tx("Neue interne Notiz", "New internal note")}
                <textarea
                  name="body"
                  id={"note-#{@review.id}"}
                  required
                  maxlength="4000"
                  phx-hook="MentionTextarea"
                  phx-update="ignore"
                  data-candidates={Jason.encode!(@mention_candidates)}
                  placeholder={
                    tx("Nur intern sichtbar – z. B. @max bitte prüfen", "Internal only – e.g. @max please check")
                  }
                ></textarea>
                <small>{tx(
                  "Tippe @ und einen Namen für Vorschläge. Erwähnte Benutzer werden über ihre gewählten Kanäle benachrichtigt. Die Notiz wird niemals im Store veröffentlicht.",
                  "Type @ and a name for suggestions. Mentioned users are notified through their selected channels. The note is never published to the store."
                )}</small>
              </label>
              <button class="button secondary" type="submit">{tx("Notiz speichern", "Save note")}</button>
            </form>
            <div class="notice" id={"offline-notice-note-#{@review.id}"} phx-update="ignore" data-offline-notice hidden>
            </div>
          </div>
          <div class="stack" style="margin-top: 16px">
            <div :for={note <- @notes} class="noteCard">
              <div class="rdDraftHead">
                <strong>{Map.get(@names, note.user_id) || tx("Benutzer", "User")}</strong><small><.rel_time
                  value={note.created_at}
                  locale={@locale}
                  now={@now}
                /></small>
              </div>
              <p class="reviewBody">{note.body}</p>
            </div>
            <p :if={@notes == []} class="muted">{tx("Noch keine internen Notizen.", "No internal notes yet.")}</p>
          </div>
        </section>

        <section class="card" aria-labelledby="history-title">
          <h2 id="history-title" class="rdCardTitle">{tx("Aktivität", "Activity")}</h2>
          <%= if @history != [] do %>
            <ol class="rdTimeline">
              <li :for={entry <- @history}>
                <span>{event_label(entry.event, @locale, @store)}<br /><small>{history_actor(entry, @names, @telegram_names)}</small></span>
                <.rel_time value={entry.created_at} locale={@locale} now={@now} />
              </li>
            </ol>
          <% else %>
            <p class="muted">{tx("Noch keine Bearbeitung protokolliert.", "No activity recorded yet.")}</p>
          <% end %>
        </section>
      </div>
    </Layouts.app>
    """
  end

  defp open_count(count), do: tx("%{count} offen", "%{count} open", count: count)
end
