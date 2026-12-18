defmodule MetriOwlWeb.ReviewsLive.Tools do
  @moduledoc """
  "Einordnen & übergeben" tab (`src/app/reviews/[id]/tools/page.tsx`): escalations, labels + AI classification, spam
  state, support ticket, translation and draft back-translation.
  """
  use MetriOwlWeb, :live_view

  import MetriOwlWeb.ReviewComponents
  import MetriOwlWeb.ReviewsLive.Helpers

  require Ash.Query

  alias MetriOwl.Reviews.{Collaboration, Context, Labels, ReviewDraft, Tools}
  alias MetriOwl.Tenancy
  alias MetriOwlWeb.{Format, UILabels}

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    {review, app} = load_review!(socket, id)
    {:ok, socket |> assign(review_id: review.id, page_title: "Review") |> load(review, app)}
  end

  defp load(socket, review, app) do
    actor = actor(socket)
    tenant_id = actor.tenant_id
    sys = Tenancy.opts(actor)
    review = Ash.load!(review, [label_assignments: :label], sys)
    review_id = review.id

    drafts =
      ReviewDraft
      |> Ash.Query.filter(review_id == ^review_id and status in ["draft", "awaiting_approval"])
      |> Ash.Query.sort(created_at: :desc)
      |> Ash.Query.limit(10)
      |> Ash.read!(sys)

    assign(socket,
      review: review,
      app: app,
      now: DateTime.utc_now(),
      can_work: Collaboration.user_can_work_on_review?(tenant_id, actor, review),
      github_available: Context.github_available?(tenant_id, app),
      github_repositories: Context.github_repositories(tenant_id, app),
      labels: Labels.enabled(tenant_id),
      assigned_ids: MapSet.new(review.label_assignments, & &1.label_id),
      escalations: Context.escalations(tenant_id, review.id),
      names: MetriOwl.Accounts.User |> Ash.read!(sys) |> Map.new(&{&1.id, &1.display_name}),
      translations: Context.translations(tenant_id, review.id),
      tickets: Context.tickets(tenant_id, review.id),
      support: Context.support_integrations(tenant_id, app.id),
      drafts: drafts
    )
  end

  defp reload(socket) do
    {review, app} = load_review!(socket, socket.assigns.review_id)
    load(socket, review, app)
  end

  @impl true
  def handle_event("escalate", params, socket) do
    result = Tools.escalate(actor(socket), socket.assigns.review_id, params)
    # an empty escalation form after a success
    socket = if match?({:ok, _}, result), do: MetriOwlWeb.FormReset.reset(socket, "escalate-form"), else: socket
    {:noreply, socket |> feedback(result) |> reload()}
  end

  def handle_event("resolve_escalation", %{"escalation_id" => id}, socket) do
    {:noreply, socket |> feedback(Tools.resolve_escalation(actor(socket), id)) |> reload()}
  end

  def handle_event("classify", _params, socket) do
    {:noreply, socket |> feedback(Tools.classify(actor(socket), socket.assigns.review_id)) |> reload()}
  end

  def handle_event("set_label", %{"label_id" => label_id, "mode" => mode}, socket) do
    mode = if mode == "remove", do: :remove, else: :add
    {:noreply, socket |> feedback(Tools.set_label(actor(socket), socket.assigns.review_id, label_id, mode)) |> reload()}
  end

  def handle_event("integration", params, socket) do
    {:noreply, socket |> feedback(Tools.integration(actor(socket), socket.assigns.review_id, params)) |> reload()}
  end

  # "Server · acme/server" (the label instead of the role when one is set).
  defp repo_option(repo, locale) do
    {de, en} = MetriOwl.Reviews.Repositories.role_label(repo.role)
    "#{repo.label || MetriOwlWeb.I18n.tr(locale, de, en)} · #{repo.repo}"
  end

  defp language("German", locale), do: MetriOwlWeb.I18n.tr(locale, "Deutsch", "German")
  defp language("English", locale), do: MetriOwlWeb.I18n.tr(locale, "Englisch", "English")
  defp language(other, _locale), do: UILabels.humanize(other)

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_actor={@current_actor}
      nav_counts={@nav_counts}
      current_path={@current_path}
      locale={@locale}
      theme={@theme}
    >
      <.workspace_header review={@review} app_name={@app.name} locale={@locale} active="tools" now={@now} />

      <h2 class="rdGroupTitle">{tx("Übergeben", "Escalate")}</h2>
      <div class="grid cols2">
        <div class="card">
          <h3 class="rdCardTitle">{tx("An Support oder Entwicklung übergeben", "Escalate to support or development")}</h3>
          <%= if @can_work do %>
            <div id="escalate" style="display: contents">
              <form class="stack" phx-submit="escalate" id="escalate-form">
                <label>
                  {tx("Ziel", "Destination")}
                  <select name="kind"><option value="support" selected>Support</option><option value="development">
                    {tx("Entwicklung", "Development")}
                  </option></select>
                </label>
                <label>{tx("Interne Beschreibung", "Internal description")}<textarea name="note"></textarea></label>
                <label class="checkRow"><input
                  type="checkbox"
                  name="sendSupportEmail"
                  value="1"
                  disabled={!@app.support_email}
                /> {tx("Per E-Mail an den App-Support senden", "Send by email to app support")}{if @app.support_email,
                  do: " (#{@app.support_email})"}</label>
                <label class="checkRow"><input
                  type="checkbox"
                  name="createGithubIssue"
                  value="1"
                  disabled={!@github_available}
                /> {tx("GitHub-Issue erstellen", "Create GitHub issue")}</label>
                <label :if={@github_available and length(@github_repositories) > 1}>
                  {tx("GitHub-Repository", "GitHub repository")}
                  <select name="githubRepository">
                    <option :for={repo <- @github_repositories} value={repo.repo} selected={repo.is_default}>
                      {repo_option(repo, @locale)}
                    </option>
                  </select>
                </label>
                <button class="button">{tx("Übergabe anlegen", "Create escalation")}</button>
              </form>
            </div>
          <% else %>
            <div class="notice">
              {tx(
                "Nur der zugewiesene Bearbeiter oder ein Admin kann eine Übergabe anlegen.",
                "Only the assigned editor or an admin can create an escalation."
              )}
            </div>
          <% end %>
        </div>

        <div class="card">
          <h3 class="rdCardTitle">{tx("Übergabeverlauf", "Escalation history")}</h3>
          <div class="stack">
            <div :for={item <- @escalations} class="noteCard">
              <div class="header">
                <div>
                  <strong>{if item.kind == "support", do: "Support", else: tx("Entwicklung", "Development")}</strong>
                  ·
                  <span class={if item.status == "resolved", do: "badge good", else: "badge warn"}>{UILabels.workflow_state_label(
                    item.status,
                    @locale
                  )}</span><br />
                  <small>{Format.date_time(item.created_at, @locale)} · {Map.get(@names, item.created_by_user_id) ||
                    tx("Benutzer", "User")}</small>
                </div>
                <button
                  :if={@can_work and item.status != "resolved"}
                  class="button secondary"
                  phx-click="resolve_escalation"
                  phx-value-escalation_id={item.id}
                >{tx("Als erledigt markieren", "Mark resolved")}</button>
              </div>
              <p :if={item.note} class="reviewBody">{item.note}</p>
              <div class="inline">
                <span :if={item.support_email_sent_at} class="badge good">{tx("Support-Mail gesendet", "Support email sent")}</span>
                <a
                  :if={MetriOwlWeb.Format.external_href(item.github_issue_url)}
                  class="button secondary"
                  href={MetriOwlWeb.Format.external_href(item.github_issue_url)}
                  target="_blank"
                  rel="noreferrer"
                >GitHub {item.github_repo}#{item.github_issue_number}</a>
              </div>
            </div>
            <p :if={@escalations == []} class="muted">{tx("Noch keine Übergaben.", "No escalations yet.")}</p>
          </div>
        </div>
      </div>

      <h2 class="rdGroupTitle">{tx("Einordnen", "Classify")}</h2>
      <div class="grid cols2">
        <div class="card">
          <h3 class="rdCardTitle">{tx("Labels & KI-Kategorisierung", "Labels & AI classification")}</h3>
          <p class="muted">
            {tx(
              "Ordne Labels manuell zu oder lasse passende Kategorien vorschlagen.",
              "Assign labels manually or let AI suggest matching categories."
            )}
          </p>
          <div class="inline" style="margin-bottom: 16px">
            <span :for={label <- Enum.filter(@labels, &MapSet.member?(@assigned_ids, &1.id))} class="badge">{label.name}</span>
            <span :if={MapSet.size(@assigned_ids) == 0} class="muted">{tx("Noch keine Labels", "No labels yet")}</span>
          </div>
          <%= if @can_work do %>
            <button class="button" style="margin-bottom: 16px" phx-click="classify">{tx(
              "Mit KI klassifizieren",
              "Classify with AI"
            )}</button>
            <div class="rdChips" role="group" aria-label={tx("Labels umschalten", "Toggle labels")}>
              <button
                :for={label <- @labels}
                class={["rdLabelToggle", MapSet.member?(@assigned_ids, label.id) && "isOn"]}
                aria-pressed={to_string(MapSet.member?(@assigned_ids, label.id))}
                title={label.description}
                phx-click="set_label"
                phx-value-label_id={label.id}
                phx-value-mode={if MapSet.member?(@assigned_ids, label.id), do: "remove", else: "add"}
              >{if MapSet.member?(@assigned_ids, label.id), do: "✓ ", else: "+ "}{label.name}</button>
            </div>
          <% else %>
            <div class="notice">
              {tx(
                "Nur der zugewiesene Bearbeiter oder ein Admin kann Labels ändern.",
                "Only the assigned editor or an admin can change labels."
              )}
            </div>
          <% end %>
        </div>

        <div class="card">
          <h3 class="rdCardTitle">{tx("Inhaltsprüfung", "Content screening")}</h3>
          <div class="header">
            <div>
              <strong>{UILabels.spam_state_label(@review.spam_state, @locale)}</strong><br />
              <small>{if @review.spam_score != nil,
                do: "#{round(@review.spam_score * 100)}% #{tx("Sicherheit", "confidence")}",
                else: tx("Noch nicht automatisch bewertet", "Not automatically scored yet")}</small>
            </div>
            <span class={
              cond do
                @review.spam_state == "clean" -> "badge good"
                @review.spam_state in [nil, "unchecked"] -> "badge"
                true -> "badge warn"
              end
            }>{UILabels.spam_state_label(@review.spam_state, @locale)}</span>
          </div>
          <p :if={@review.spam_reason}>{@review.spam_reason}</p>
          <p class="muted">
            {tx(
              "Die Einstufung dient als Hinweis. Reviews werden dadurch nicht automatisch gelöscht oder ignoriert.",
              "The classification is advisory. Reviews are never automatically deleted or ignored because of it."
            )}
          </p>
          <form :if={@can_work} class="inline" phx-submit="integration" id="spam-form">
            <input type="hidden" name="action" value="spam_set" />
            <select name="state" required aria-label={tx("Einstufung", "Classification")}>
              <option value="" disabled selected={@review.spam_state in [nil, "unchecked"]}>
                {UILabels.spam_state_label("unchecked", @locale)} – {tx("bitte wählen", "please choose")}
              </option>
              <option :for={state <- Tools.spam_states()} value={state} selected={state == @review.spam_state}>
                {UILabels.spam_state_label(state, @locale)}
              </option>
            </select>
            <button class="button secondary">{tx("Einstufung speichern", "Save classification")}</button>
          </form>
        </div>
      </div>

      <h2 class="rdGroupTitle">{tx("Tickets & Sprache", "Tickets & language")}</h2>
      <div class="grid cols2">
        <div class="card">
          <h3 class="rdCardTitle">{tx("Support-Ticket", "Support ticket")}</h3>
          <%= if @can_work and @support != [] do %>
            <form class="inline" phx-submit="integration" id="ticket-form">
              <input type="hidden" name="action" value="support_ticket" />
              <select name="integrationId" aria-label={tx("Support-System", "Support system")}><option
                :for={s <- @support}
                value={s.id}
              >
                {s.name}
              </option></select>
              <button class="button">{tx("Ticket anlegen", "Create ticket")}</button>
            </form>
          <% else %>
            <p class="muted">
              {if @support != [],
                do:
                  tx(
                    "Nur der Bearbeiter oder Admin kann Tickets anlegen.",
                    "Only the assignee or admin can create tickets."
                  ),
                else:
                  tx("Für diese App ist kein Support-System konfiguriert.", "No support system is configured for this app.")}
            </p>
          <% end %>
          <div class="stack" style="margin-top: 12px">
            <div :for={ticket <- @tickets} class="noteCard">
              <div class="header">
                <div>
                  <strong>{ticket.integration && ticket.integration.name} · {ticket.external_id}</strong><br /><small>{if ticket.last_synced_at,
                    do: Format.date_time(ticket.last_synced_at, @locale)}</small>
                </div>
                <span class="badge">{UILabels.workflow_state_label(ticket.state, @locale)}</span>
              </div>
              <a
                :if={MetriOwlWeb.Format.external_href(ticket.external_url)}
                href={MetriOwlWeb.Format.external_href(ticket.external_url)}
                target="_blank"
                rel="noreferrer"
              >{tx(
                "Ticket öffnen",
                "Open ticket"
              )}</a>
            </div>
            <p :if={@tickets == []} class="muted">
              {tx("Noch kein Support-Ticket verknüpft.", "No support ticket linked yet.")}
            </p>
          </div>
        </div>

        <div class="card">
          <h3 class="rdCardTitle">{tx("Sprache & Rückübersetzung", "Language & backtranslation")}</h3>
          <p>
            {tx("Erkannte Sprache", "Detected language")}:
            <strong>{@review.detected_language || @review.source_locale || "—"}</strong>
          </p>
          <form :if={@can_work} class="inline" phx-submit="integration" id="translate-form">
            <input type="hidden" name="action" value="translate_review" />
            <select name="targetLanguage" aria-label={tx("Zielsprache", "Target language")}><option value="German" selected>
              Deutsch
            </option><option value="English">English</option></select>
            <button class="button secondary">{tx("Review übersetzen", "Translate review")}</button>
          </form>
          <div class="stack" style="margin-top: 12px">
            <div :for={x <- Enum.filter(@translations, &(&1.kind == "review_translation"))} class="noteCard">
              <strong>{language(x.target_language, @locale)}</strong><p class="reviewBody">{x.body}</p>
            </div>
          </div>
          <h4 style="margin-top: 16px">{tx("Entwürfe rückübersetzen", "Backtranslate drafts")}</h4>
          <div :if={@can_work} class="stack">
            <form :for={draft <- @drafts} class="noteCard" phx-submit="integration" id={"backtranslate-#{draft.id}"}>
              <input type="hidden" name="draftId" value={draft.id} />
              <input type="hidden" name="action" value="backtranslate_draft" />
              <strong>{tx("Version", "Version")} {draft.version_number}</strong>
              <p class="reviewBody">{draft.body}</p>
              <div class="inline">
                <select name="targetLanguage" aria-label={tx("Zielsprache", "Target language")}><option
                  value="German"
                  selected
                >
                  Deutsch
                </option><option value="English">English</option></select>
                <button class="button secondary">{tx("Rückübersetzen", "Backtranslate")}</button>
              </div>
              <div
                :for={x <- Enum.filter(@translations, &(&1.draft_id == draft.id and &1.kind == "draft_backtranslation"))}
                class="notice"
              >
                <strong>{tx("Rückübersetzung", "Backtranslation")}</strong><p>{x.body}</p>
              </div>
            </form>
          </div>
        </div>
      </div>
      <p class="muted rdFootnote">
        {tx(
          "Antwortvorlagen findest du jetzt direkt im Antwort-Editor; Release Notes und Antwortkontext der App unter Kontext → Tickets & Signale.",
          "Response templates now live in the response composer; release notes and the app's response context are under Context → Tickets & signals."
        )}
        <.link navigate={"/reviews/#{@review.id}"}>{tx("Zur Antwort", "Go to response")} →</.link>
      </p>
    </Layouts.app>
    """
  end
end
