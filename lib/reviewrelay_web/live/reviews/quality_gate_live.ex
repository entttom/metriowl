defmodule ReviewRelayWeb.ReviewsLive.QualityGate do
  @moduledoc """
  Response check `/reviews/:id/quality-gate?draftId=…` (`src/app/reviews/[id]/quality-gate/page.tsx`): issues and
  style scores of the latest gate result, acknowledging warnings and the admin override of a block (reason ≥ 8).
  """
  use ReviewRelayWeb, :live_view

  import ReviewRelayWeb.ReviewComponents
  import ReviewRelayWeb.ReviewsLive.Helpers

  require Ash.Query

  alias ReviewRelay.Auth.Access
  alias ReviewRelay.Reviews.{Display, Publishing, QualityGate, ReviewDraft}
  alias ReviewRelay.Tenancy
  alias ReviewRelayWeb.{Format, UILabels}

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    {review, app} = load_review!(socket, id)
    {:ok, assign(socket, review: review, app: app, now: DateTime.utc_now(), page_title: "Review")}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    draft_id = if is_binary(params["draftId"]), do: params["draftId"]
    tenant_id = tenant_id(socket)
    draft = draft_id && Ash.get!(ReviewDraft, draft_id, Tenancy.system_opts(tenant_id, error?: false))
    if is_nil(draft) or draft.review_id != socket.assigns.review.id, do: raise(ReviewRelayWeb.ReviewsLive.NotFoundError)

    {:noreply,
     assign(socket,
       draft: draft,
       gate: QualityGate.latest_for_draft(tenant_id, draft.id),
       quality: quality(tenant_id, draft.id)
     )}
  end

  defp quality(tenant_id, draft_id) do
    ReviewRelay.Insights.DraftQualityScore
    |> Ash.Query.filter(draft_id == ^draft_id)
    |> Ash.read_one!(Tenancy.system_opts(tenant_id))
  rescue
    _ -> nil
  end

  defp warnings(nil), do: []

  defp warnings(quality) do
    case Jason.decode(Map.get(quality, :warnings_json) || "[]") do
      {:ok, list} when is_list(list) -> Enum.map(list, &to_string/1)
      _ -> []
    end
  end

  @impl true
  def handle_event("publish", params, socket) do
    review = socket.assigns.review

    result =
      Publishing.publish(tenant_id(socket), actor(socket), review.id, socket.assigns.draft.id,
        edit_version: parse_int(params["editVersion"], -1),
        acknowledge_warning: params["qualityAcknowledged"] == "1",
        override: params["qualityOverride"] == "1",
        override_reason: params["overrideReason"],
        source: "web"
      )

    case result do
      {:quality_gate, _} ->
        {:noreply,
         push_patch(socket,
           to: "/reviews/#{review.id}/quality-gate?draftId=#{URI.encode_www_form(socket.assigns.draft.id)}"
         )}

      {:ok, _} = ok ->
        {:noreply, socket |> feedback(ok) |> push_navigate(to: "/reviews/#{review.id}")}

      # Like the TS route (actionFeedback to `/reviews/:id`): back to the review, so a retry starts from the current
      # edit version instead of the stale one of this page.
      error ->
        {:noreply, socket |> feedback(error) |> push_navigate(to: "/reviews/#{review.id}")}
    end
  end

  defp gate_tone("block"), do: "bad"
  defp gate_tone("warning"), do: "warn"
  defp gate_tone(_), do: "good"

  @impl true
  def render(assigns) do
    assigns =
      assign(assigns,
        admin: assigns.current_actor.role == "admin",
        can_publish: Access.can_publish_reviews?(assigns.current_actor),
        store: Display.review_store_name(assigns.review),
        status: assigns.gate && assigns.gate.status,
        warnings: warnings(assigns.quality)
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
      <.workspace_header
        review={@review}
        app_name={@app.name}
        locale={@locale}
        active="quality"
        now={@now}
        subtitle={"#{tx("Antwortprüfung", "Response check")} · #{tx("Version", "Version")} #{@draft.version_number}"}
      />

      <div class="grid cols2">
        <div class="card">
          <h2>Review</h2><strong :if={@review.title}>{@review.title}</strong><p class="reviewBody" phx-no-format>{String.trim(@review.body || tx("Kein Bewertungstext", "No review text"))}</p>
        </div>
        <div class="card">
          <h2>{tx("Geprüfte Antwort", "Checked response")}</h2><p class="reviewBody">{@draft.body}</p>
        </div>
      </div>

      <div :if={@quality} class="card" style="margin-top: 16px">
        <div class="header">
          <div>
            <h2>{tx("Stilprüfung", "Style review")}</h2><p class="muted">
              {tx(
                "Die Werte helfen bei der Prüfung von Tonalität und Wiederholungen.",
                "These scores help review tone and repetition."
              )}
            </p>
          </div>
          <div class="inline">
            <span class={if @quality.brand_voice_score < 60, do: "badge warn", else: "badge good"}>{tx(
              "Markenstil",
              "Brand voice"
            )} {@quality.brand_voice_score}/100</span>
            <span class={if @quality.diversity_score < 30, do: "badge warn", else: "badge good"}>{tx(
              "Abwechslung",
              "Variety"
            )} {@quality.diversity_score}/100</span>
          </div>
        </div>
        <%= if @warnings != [] do %>
          <ul>
            <li :for={warning <- @warnings}>{warning}</li>
          </ul>
        <% else %>
          <p class="muted">{tx("Keine zusätzlichen Stilhinweise.", "No additional style warnings.")}</p>
        <% end %>
      </div>

      <div class="card" style="margin-top: 16px">
        <div class="header">
          <div>
            <h2>{tx("Prüfergebnis", "Review result")}</h2><p class="muted">
              {if @gate, do: Format.date_time(@gate.checked_at, @locale), else: tx("Noch nicht geprüft", "Not checked yet")}
            </p>
          </div>
          <span class={"badge #{gate_tone(@status)}"}>{UILabels.quality_status_label(@status, @locale)}</span>
        </div>
        <%= if @gate && @gate.issues != [] do %>
          <div class="stack">
            <div :for={issue <- @gate.issues} class="notice">
              <strong>{UILabels.severity_label(issue.severity, @locale)}</strong><p>
                {ReviewRelayWeb.IntelI18n.text(issue.message, @locale)}
              </p>
            </div>
          </div>
        <% else %>
          <p class="muted">{tx("Keine Probleme erkannt.", "No issues detected.")}</p>
        <% end %>
        <div :if={@gate && @gate.overridden_at} class="notice good" style="margin-top: 12px">
          <strong>{tx("Ausnahme durch Admin freigegeben", "Admin exception approved")}</strong><p>
            {@gate.override_reason}
          </p>
        </div>
        <details :if={@admin && @gate && @gate.model} class="helpDisclosure" style="margin-top: 12px">
          <summary>{tx("Technische Prüfinformationen", "Technical review details")}</summary>
          <div class="helpDisclosureBody">
            <p>{tx("Prüfmodell", "Review model")}: <code>{@gate.model}</code></p>
            <p>{tx("Prüfzeitpunkt", "Checked at")}: {Format.date_time(@gate.checked_at, @locale)}</p>
          </div>
        </details>
      </div>

      <div :if={@status == "warning" and @can_publish} class="card" style="margin-top: 16px">
        <h2>{tx("Hinweise prüfen", "Review warnings")}</h2>
        <p class="muted">
          {tx(
            "Prüfe die Hinweise bewusst, bevor du die Antwort sendest.",
            "Review the warnings before sending the response."
          )}
        </p>
        <form class="inline" phx-submit="publish">
          <input type="hidden" name="editVersion" value={@review.edit_version} />
          <input type="hidden" name="qualityAcknowledged" value="1" />
          <button class="button">{send_reviewed(@store)}</button>
        </form>
      </div>

      <%= cond do %>
        <% @status == "block" and @admin -> %>
          <div class="card" style="margin-top: 16px">
            <h2>{tx("Ausnahmefreigabe", "Exception approval")}</h2>
            <p class="muted">
              {tx(
                "Nur verwenden, wenn die beanstandete Aussage nach menschlicher Prüfung korrekt und zulässig ist. Die Begründung wird protokolliert.",
                "Use only when the flagged statement has been manually verified as correct and acceptable. The reason is recorded."
              )}
            </p>
            <form class="stack" phx-submit="publish" id="override-form">
              <input type="hidden" name="editVersion" value={@review.edit_version} />
              <input type="hidden" name="qualityOverride" value="1" />
              <label>{tx("Begründung", "Reason")}<textarea
                name="overrideReason"
                required
                minlength="8"
                placeholder={
                  tx(
                    "Warum kann diese Antwort trotzdem veröffentlicht werden?",
                    "Why can this response still be published?"
                  )
                }
              ></textarea></label>
              <button class="button">{send_exception(@store)}</button>
            </form>
          </div>
        <% @status == "block" -> %>
          <div class="notice" style="margin-top: 16px">
            <strong>{tx("Veröffentlichung blockiert", "Publishing blocked")}</strong>
            <p>
              {tx(
                "Überarbeite den Entwurf. Falls die Antwort nach menschlicher Prüfung dennoch korrekt ist, kann ein Admin eine begründete Ausnahme freigeben.",
                "Revise the draft. If it is still correct after human review, an admin can approve a documented exception."
              )}
            </p>
          </div>
        <% true -> %>
      <% end %>

      <div :if={!@can_publish and @status == "warning"} class="notice" style="margin-top: 16px">
        <strong>{tx("Nur zur Ansicht", "View only")}</strong>
        <p>
          {tx(
            "Du kannst die Hinweise sehen, aber mit deiner Rolle keine Antworten veröffentlichen.",
            "You can view the warnings, but your role cannot publish responses."
          )}
        </p>
      </div>
    </Layouts.app>
    """
  end

  defp send_reviewed(store), do: tx("Geprüft und an %{store} senden", "Reviewed and send to %{store}", store: store)

  defp send_exception(store),
    do: tx("Ausnahme freigeben und an %{store} senden", "Approve exception and send to %{store}", store: store)
end
