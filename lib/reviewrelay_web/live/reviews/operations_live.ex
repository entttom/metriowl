defmodule ReviewRelayWeb.ReviewsLive.Operations do
  @moduledoc """
  "Tickets & Signale" tab (`src/app/reviews/[id]/operations/page.tsx`): follow-up draft, external issue, telemetry,
  service status, draft explanations, release notes, hand-off summary and the app's response context.
  """
  use ReviewRelayWeb, :live_view

  import ReviewRelayWeb.ReviewComponents
  import ReviewRelayWeb.ReviewsLive.Helpers

  require Ash.Query

  alias ReviewRelay.Auth.Access
  alias ReviewRelay.Reviews.{Collaboration, Context, DetailRequests, ReleaseNotes, ReviewDraft, Tools}
  alias ReviewRelay.Tenancy
  alias ReviewRelayWeb.{Format, UILabels}

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    {review, app} = load_review!(socket, id)
    {:ok, socket |> assign(review_id: review.id, page_title: "Review") |> load(review, app)}
  end

  defp load(socket, review, app) do
    actor = actor(socket)
    tenant_id = actor.tenant_id
    review_id = review.id

    drafts =
      ReviewDraft
      |> Ash.Query.filter(review_id == ^review_id)
      |> Ash.Query.sort(created_at: :desc)
      |> Ash.Query.limit(12)
      |> Ash.read!(Tenancy.system_opts(tenant_id))

    explanations = Context.explanations(tenant_id, Enum.map(drafts, & &1.id))

    assign(socket,
      review: review,
      app: app,
      now: DateTime.utc_now(),
      can_work: Access.can_edit_reviews?(actor) and Collaboration.user_can_work_on_review?(tenant_id, actor, review),
      telemetry: Context.telemetry(tenant_id, review.id),
      statuses: Context.service_events(tenant_id, app.id),
      integrations: Context.issue_integrations(tenant_id, app.id),
      issues: Context.issue_links(tenant_id, review.id),
      detail_requests: DetailRequests.for_review(tenant_id, review.id),
      explanations: drafts |> Enum.map(&{&1, Map.get(explanations, &1.id)}) |> Enum.filter(&elem(&1, 1)),
      handoff_count: length(Context.handoffs(tenant_id, review.id)),
      release_notes: if(review.app_version, do: ReleaseNotes.for_app(tenant_id, app.id, review.app_version), else: [])
    )
  end

  @impl true
  def handle_event("operation", params, socket) do
    socket = feedback(socket, Tools.operation(actor(socket), socket.assigns.review_id, params))
    {review, app} = load_review!(socket, socket.assigns.review_id)
    {:noreply, load(socket, review, app)}
  end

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
      <.workspace_header review={@review} app_name={@app.name} locale={@locale} active="operations" now={@now} />

      <div class="grid cols2">
        <section class="card">
          <h2>{tx("Gezielte Rückfrage", "Ask for details")}</h2>
          <p class="muted">
            {tx(
              "Erstellt einen bearbeitbaren Antwortentwurf mit einer gezielten Frage nach der wichtigsten fehlenden Information.",
              "Creates an editable response draft asking for the most useful missing detail."
            )}
          </p>
          <%= if @can_work do %>
            <form phx-submit="operation" id="detail-request-form">
              <input type="hidden" name="action" value="detail_request" /><button class="button">{tx(
                "Rückfrage-Entwurf erstellen",
                "Create follow-up draft"
              )}</button>
            </form>
          <% else %>
            <div class="notice">
              {tx(
                "Nur der zugewiesene Bearbeiter oder ein Admin kann eine Rückfrage erstellen.",
                "Only the assignee or an admin can create a follow-up draft."
              )}
            </div>
          <% end %>
          <div class="stack" style="margin-top: 12px">
            <div :for={row <- Enum.take(@detail_requests, 5)} class="noteCard">
              <div class="header">
                <strong>{UILabels.humanize(row.missing_field)}</strong><span class="badge">{UILabels.workflow_state_label(
                  row.state,
                  @locale
                )}</span>
              </div>
              <p>{row.question}</p>
              <small>{Format.date_time(row.created_at, @locale)}</small>
            </div>
            <p :if={@detail_requests == []} class="muted">
              {tx("Noch keine Rückfragen erstellt.", "No follow-up questions yet.")}
            </p>
          </div>
        </section>

        <section class="card">
          <h2>{tx("Entwicklungs-Ticket", "Development issue")}</h2>
          <%= if @can_work and @integrations != [] do %>
            <form class="stack" phx-submit="operation" id="issue-form">
              <input type="hidden" name="action" value="issue_create" />
              <label>
                {tx("Zielsystem", "Target system")}
                <select name="integrationId"><option :for={row <- @integrations} value={row.id}>
                  {row.name} · {UILabels.humanize(row.provider)}
                </option></select>
              </label>
              <button class="button">{tx("Ticket aus Review erstellen", "Create issue from review")}</button>
            </form>
          <% else %>
            <p class="muted">
              {if @integrations != [],
                do:
                  tx(
                    "Du hast für diesen Review keine Bearbeitungsberechtigung.",
                    "You do not have edit permission for this review."
                  ),
                else:
                  tx(
                    "Für diese App ist noch keine GitHub-, Jira- oder Linear-Integration eingerichtet.",
                    "No GitHub, Jira, or Linear integration is configured for this app yet."
                  )}
            </p>
          <% end %>
          <div class="stack" style="margin-top: 12px">
            <div :for={row <- @issues} class="noteCard">
              <div class="header">
                <div>
                  <strong>{row.integration && row.integration.name} · {row.external_key || row.external_id}</strong><br /><small>{UILabels.humanize(
                    row.integration && row.integration.provider
                  )}</small>
                </div>
                <span class="badge">{UILabels.workflow_state_label(row.state, @locale)}</span>
              </div>
              <a
                :if={ReviewRelayWeb.Format.external_href(row.external_url)}
                href={ReviewRelayWeb.Format.external_href(row.external_url)}
                target="_blank"
                rel="noreferrer"
              >{tx(
                "Im Zielsystem öffnen",
                "Open in target system"
              )}</a>
            </div>
            <p :if={@issues == []} class="muted">
              {tx("Noch kein Entwicklungs-Ticket verknüpft.", "No development issue linked yet.")}
            </p>
          </div>
        </section>
      </div>

      <div class="grid cols2" style="margin-top: 16px">
        <section class="card">
          <h2>{tx("Passende Telemetrie", "Related telemetry")}</h2>
          <%= if @telemetry != [] do %>
            <div :for={row <- @telemetry} class="noteCard">
              <div class="header">
                <div>
                  <strong>{row.telemetry_signal.title}</strong><br />
                  <small>{UILabels.humanize(row.telemetry_signal.kind)}{if row.telemetry_signal.app_version,
                    do: " · v#{row.telemetry_signal.app_version}"}{if row.telemetry_signal.severity,
                    do: " · #{UILabels.severity_label(row.telemetry_signal.severity, @locale)}"}</small>
                </div>
                <span class="badge">{round(row.score * 100)}% {tx("Übereinstimmung", "match")}</span>
              </div>
              <p class="muted">{row.reason}</p>
              <small>{row.telemetry_signal.event_count || 0} {tx("Ereignisse", "events")}{if row.telemetry_signal.affected_users !=
                                                                                               nil,
                                                                                             do:
                                                                                               " · #{row.telemetry_signal.affected_users} #{tx("betroffene Nutzer", "affected users")}"}</small>
              <%= if row.telemetry_signal.raw_url do %>
                <br /><a
                  href={ReviewRelayWeb.Format.external_href(row.telemetry_signal.raw_url)}
                  target="_blank"
                  rel="noreferrer"
                >{tx(
                  "Telemetrie öffnen",
                  "Open telemetry"
                )}</a>
              <% end %>
            </div>
          <% else %>
            <div class="emptyState">
              <h3>{tx("Keine passende Telemetrie", "No matching telemetry")}</h3><p>
                {tx(
                  "Für diesen Review wurde kein passendes technisches Signal gefunden.",
                  "No matching technical signal was found for this review."
                )}
              </p>
            </div>
          <% end %>
        </section>

        <section class="card">
          <h2>{tx("Aktueller Service-Status", "Current service status")}</h2>
          <%= if @statuses != [] do %>
            <div :for={row <- @statuses} class="noteCard">
              <div class="header">
                <div><strong>{row.integration && row.integration.name}</strong><br /><small>{row.title}</small></div>
                <span class="badge warn">{UILabels.workflow_state_label(row.state, @locale)}</span>
              </div>
              <p :if={row.detail}>{row.detail}</p>
              <a
                :if={ReviewRelayWeb.Format.external_href(row.source_url)}
                href={ReviewRelayWeb.Format.external_href(row.source_url)}
                target="_blank"
                rel="noreferrer"
              >{tx(
                "Statusquelle öffnen",
                "Open status source"
              )}</a>
            </div>
          <% else %>
            <div class="notice good">
              {tx(
                "Keine aktive Störung aus den konfigurierten Statusquellen bekannt.",
                "No active incident is known from configured status sources."
              )}
            </div>
          <% end %>
        </section>
      </div>

      <section class="card" style="margin-top: 16px">
        <h2>{tx("Grundlagen des KI-Entwurfs", "AI draft context")}</h2>
        <p class="muted">
          {tx(
            "Hier siehst du die strukturierten Fakten und Regeln, die dem Entwurf zugeordnet wurden.",
            "This shows the structured facts and rules associated with the draft."
          )}
        </p>
        <div class="stack">
          <div :for={{draft, facts} <- @explanations} class="noteCard">
            <div class="header">
              <div>
                <strong>{tx("Entwurf", "Draft")} {draft.version_number}</strong><br /><small>{UILabels.humanize(
                  draft.source
                )} · {Format.date_time(draft.created_at, @locale)}</small>
              </div>
              <span class="badge">{length(facts)} {tx("Fakten", "facts")}</span>
            </div>
            <p class="reviewBody">{draft.body}</p>
            <table>
              <tbody>
                <tr :for={fact <- facts}>
                  <th style="vertical-align: top">{fact.label}</th>
                  <td>
                    {fact.value}
                    <%= if fact.source do %>
                      <br /><small class="muted">{fact.source}</small>
                    <% end %>
                  </td>
                </tr>
              </tbody>
            </table>
          </div>
          <p :if={@explanations == []} class="muted">
            {tx(
              "Für die vorhandenen Entwürfe liegt noch keine strukturierte Erklärung vor.",
              "No structured explanation exists for the current drafts yet."
            )}
          </p>
        </div>
      </section>

      <div class="grid cols2" style="margin-top: 16px">
        <div class="card">
          <h2>{tx("Offizielle Release Notes", "Official release notes")}</h2>
          <div :for={note <- @release_notes} class="noteCard">
            <strong>{UILabels.humanize(note.source)} · {note.locale}</strong><p class="reviewBody">{note.notes}</p>
          </div>
          <p :if={@release_notes == []} class="muted">
            {if @review.app_version,
              do:
                tx(
                  "Für diese Version wurden noch keine Release Notes synchronisiert.",
                  "No release notes have been synced for this version yet."
                ),
              else: tx("Der Review ist noch keiner Version zugeordnet.", "The review has not been mapped to a version yet.")}
          </p>
        </div>
        <section class="card">
          <h2>{tx("Support-Übergaben", "Support handoffs")}</h2>
          <p class="muted">
            {if @handoff_count > 0,
              do:
                tx(
                  "%{count} Support-Link(s) für diesen Review – Nachreichungen des Reviewers siehst du dort.",
                  "%{count} support link(s) for this review – the reviewer's submissions are shown there.",
                  count: @handoff_count
                ),
              else:
                tx(
                  "Noch kein Support-Link erstellt. Damit kann der Reviewer freiwillig Details nachreichen.",
                  "No support link yet. It lets the reviewer voluntarily send more details."
                )}
          </p>
          <.link class="button secondary" navigate={"/reviews/#{@review.id}/handoff"}>{tx(
            "Support-Link öffnen",
            "Open support link"
          )}</.link>
        </section>
      </div>

      <section class="card" style="margin-top: 16px">
        <h2>{tx("Antwortkontext dieser App", "Response context for this app")}</h2>
        <div class="grid cols2">
          <div>
            <strong>Support</strong>
            <p>{@app.support_email || "—"}<br />{@app.support_url || "—"}</p>
            <strong>{tx("Tonalität / Ansprache", "Tone / address")}</strong>
            <p>{UILabels.humanize(@app.tone)} · {UILabels.humanize(@app.addressing)}</p>
          </div>
          <div>
            <strong>{tx("Freigabe", "Approval")}</strong>
            <p>
              {if @app.requires_admin_approval,
                do: tx("Admin-Freigabe erforderlich", "Admin approval required"),
                else: tx("Direkte Veröffentlichung erlaubt", "Direct publishing allowed")}
            </p>
            <strong>{tx("App-Version", "App version")}</strong>
            <p>
              {if @review.app_version,
                do: "#{@review.app_version}#{if @review.platform, do: " · #{@review.platform}"}",
                else: tx("noch nicht zugeordnet", "not mapped yet")}
            </p>
          </div>
        </div>
        <div :if={@app.known_issues} class="notice">
          <strong>{tx("Bekannte Probleme / Fakten", "Known issues / facts")}</strong><p class="reviewBody">
            {@app.known_issues}
          </p>
        </div>
        <div :if={@app.allowed_claims} class="notice" style="margin-top: 8px">
          <strong>{tx("Erlaubte Aussagen", "Allowed claims")}</strong><p class="reviewBody">{@app.allowed_claims}</p>
        </div>
        <div :if={@app.forbidden_claims} class="notice" style="margin-top: 8px">
          <strong>{tx("Nicht erlaubte Aussagen", "Disallowed claims")}</strong><p class="reviewBody">
            {@app.forbidden_claims}
          </p>
        </div>
      </section>
    </Layouts.app>
    """
  end
end

defmodule ReviewRelayWeb.ReviewsLive.Handoff do
  @moduledoc """
  Support hand-off tab (`src/app/reviews/[id]/handoff/page.tsx`). A created link is shown once in the page (never in
  the URL, so it does not end up in history, logs or Referer headers).
  """
  use ReviewRelayWeb, :live_view

  import ReviewRelayWeb.ReviewComponents
  import ReviewRelayWeb.ReviewsLive.Helpers

  alias ReviewRelay.Auth.Access
  alias ReviewRelay.Reviews.{Context, Tools}
  alias ReviewRelayWeb.{Format, UILabels}

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    {review, app} = load_review!(socket, id)

    {:ok,
     assign(socket,
       review: review,
       app: app,
       now: DateTime.utc_now(),
       created: nil,
       can_edit: Access.can_edit_reviews?(actor(socket)),
       handoffs: Context.handoffs(tenant_id(socket), review.id),
       page_title: "Review"
     )}
  end

  @impl true
  def handle_event("create_link", params, socket) do
    case Tools.create_handoff(actor(socket), socket.assigns.review.id, params["ttlDays"]) do
      {:ok, created} ->
        {:noreply,
         assign(socket, created: created, handoffs: Context.handoffs(tenant_id(socket), socket.assigns.review.id))}

      error ->
        {:noreply, feedback(socket, error)}
    end
  end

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
      <.workspace_header review={@review} app_name={@app.name} locale={@locale} active="handoff" now={@now} />

      <div :if={@created} class="card" style="margin-bottom: 16px" role="status">
        <h2>{tx("Support-Link erstellt", "Support link created")}</h2>
        <p>
          {tx(
            "Kopiere den Link jetzt. Er wird nur einmal vollständig angezeigt und läuft automatisch ab.",
            "Copy the link now. It is shown in full only once and expires automatically."
          )}
        </p>
        <p :if={@created.display_code}><strong>{tx("Referenz:", "Reference:")}</strong> {@created.display_code}</p>
        <code style="display: block; padding: 16px; word-break: break-all">{@created.url}</code>
      </div>

      <div class="grid cols2">
        <section class="card">
          <h2>{tx("Support-Link erstellen", "Create support link")}</h2>
          <p class="muted">
            {tx(
              "Der Reviewer kann über den Link freiwillig zusätzliche Angaben wie Kontaktdaten, Gerätedetails oder einen Anhang übermitteln. Der Link wird nach dem Erstellen einmalig vollständig angezeigt.",
              "Through the link the reviewer can voluntarily provide additional details such as contact information, device details or an attachment. The link is shown in full once after creation."
            )}
          </p>
          <%= if @can_edit do %>
            <form class="stack" phx-submit="create_link" id="handoff-form">
              <label>{tx("Gültigkeit in Tagen", "Valid for days")}<input
                type="number"
                name="ttlDays"
                min="1"
                max="90"
                value="14"
              /></label>
              <button class="button">{tx("Support-Link erstellen", "Create support link")}</button>
            </form>
          <% else %>
            <div class="notice">
              {tx(
                "Nur Admins und Bearbeiter können Support-Links erstellen.",
                "Only admins and editors can create support links."
              )}
            </div>
          <% end %>
        </section>

        <section class="card">
          <h2>{tx("Bisherige Übergaben", "Previous handoffs")}</h2>
          <div class="stack">
            <div :for={h <- @handoffs} class="noteCard">
              <div class="rdDraftHead">
                <strong>{h.display_code}</strong>
                <span class="badge">{UILabels.workflow_state_label(h.state, @locale)}</span>
                <small title={Format.date_time(h.expires_at, @locale)}>{tx("gültig bis", "valid until")} {Format.date_time(
                  h.expires_at,
                  @locale
                )}</small>
              </div>
              <div :for={s <- h.submissions} class="rdSection rdGood">
                <strong>{tx("Nachgereichte Angaben", "Submitted details")} ·
                <.rel_time value={s.submitted_at} locale={@locale} now={@now} /></strong>
                <p>{s.details}</p>
                <small>{[s.device, s.app_version] |> Enum.reject(&(&1 in [nil, ""])) |> Enum.join(" · ")}</small>
                <%= if s.attachment_name do %>
                  <br /><a href={"/api/reviews/handoff/attachment/#{URI.encode_www_form(s.id)}"}>{tx(
                    "Anhang öffnen",
                    "Open attachment"
                  )} · {s.attachment_name}</a>
                <% end %>
              </div>
            </div>
            <div :if={@handoffs == []} class="emptyState">
              <h3>{tx("Noch keine Support-Übergabe", "No support handoff yet")}</h3>
              <p>
                {tx(
                  "Erstelle einen Link, wenn du zusätzliche Angaben vom Reviewer benötigst.",
                  "Create a link if you need additional information from the reviewer."
                )}
              </p>
            </div>
          </div>
        </section>
      </div>
    </Layouts.app>
    """
  end
end
