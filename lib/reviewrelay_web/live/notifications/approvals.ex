defmodule ReviewRelayWeb.ApprovalsLive.Index do
  @moduledoc """
  Admin approval queue (port of src/app/approvals/page.tsx): drafts awaiting approval next to the original review,
  with the draft's latest quality-gate result. Approving publishes exactly this draft version through
  `ReviewRelay.Reviews.Publishing.publish_draft/5`.
  """
  use ReviewRelayWeb, :live_view

  import Ecto.Query, only: [from: 2]
  require Ash.Query
  import ReviewRelayWeb.NotificationsComponents

  alias ReviewRelay.Accounts.User
  alias ReviewRelay.Notifications.Ext
  alias ReviewRelay.Reviews.{App, Review, ReviewDraft}
  alias ReviewRelay.Tenancy
  alias ReviewRelayWeb.{Format, I18n}

  @impl true
  def mount(_params, _session, socket) do
    {:ok, socket |> assign(page_title: dgettext("notifications", "Approvals")) |> load()}
  end

  defp load(socket) do
    actor = socket.assigns.current_actor
    opts = Tenancy.opts(actor)

    drafts =
      ReviewDraft
      |> Ash.Query.filter(status == "awaiting_approval")
      |> Ash.Query.sort(approval_requested_at: :desc)
      |> Ash.read!(opts)

    review_ids = drafts |> Enum.map(& &1.review_id) |> Enum.uniq()
    reviews = Review |> Ash.Query.filter(id in ^review_ids) |> Ash.read!(opts) |> Map.new(&{&1.id, &1})
    app_ids = reviews |> Map.values() |> Enum.map(& &1.app_id) |> Enum.uniq()
    apps = App |> Ash.Query.filter(id in ^app_ids) |> Ash.read!(opts) |> Map.new(&{&1.id, &1})
    users = User |> Ash.read!(opts) |> Map.new(&{&1.id, &1.display_name})
    gates = latest_gates(actor.tenant_id, Enum.map(drafts, & &1.id))

    # Only drafts whose review and app still exist are actionable; the count must match what is rendered.
    items =
      Enum.flat_map(drafts, fn draft ->
        review = reviews[draft.review_id]
        app = review && apps[review.app_id]
        if review && app, do: [%{draft: draft, review: review, app: app, gate: gates[draft.id]}], else: []
      end)

    assign(socket, items: items, users: users, now: DateTime.utc_now())
  end

  defp latest_gates(_tenant_id, []), do: %{}

  defp latest_gates(tenant_id, draft_ids) do
    ReviewRelay.Repo.all(
      from(q in "quality_gate_results",
        where: q.draft_id in ^draft_ids,
        order_by: [asc: q.checked_at],
        select: {q.draft_id, %{status: q.status, issues_json: q.issues_json}}
      ),
      prefix: Tenancy.prefix(tenant_id)
    )
    |> Map.new(fn {id, gate} -> {id, Map.put(gate, :issues, decode_issues(gate.issues_json))} end)
  end

  defp decode_issues(nil), do: []

  defp decode_issues(json) do
    case Jason.decode(json) do
      {:ok, list} when is_list(list) -> list
      _ -> []
    end
  end

  @impl true
  def handle_event("approve", %{"draft_id" => draft_id}, socket) do
    actor = socket.assigns.current_actor
    locale = socket.assigns.locale

    case Enum.find(socket.assigns.items, &(&1.draft.id == draft_id)) do
      nil ->
        {:noreply,
         socket
         |> put_flash(:error, I18n.tr(locale, "Der Entwurf wurde nicht gefunden.", "The draft was not found."))
         |> load()}

      %{review: review} ->
        case Ext.call(ReviewRelay.Reviews.Publishing, :publish_draft, [
               actor.tenant_id,
               actor,
               review.id,
               draft_id,
               [source: "web"]
             ]) do
          {:ok, %{} = result} ->
            message =
              if result[:state] == "PUBLISHED",
                do: I18n.tr(locale, "Antwort wurde veröffentlicht.", "The response was published."),
                else: I18n.tr(locale, "Antwort wurde an den Store übergeben.", "The response was sent to the store.")

            {:noreply, socket |> put_flash(:info, message) |> load()}

          {:error, %ReviewRelay.UserError{} = error} ->
            {:noreply, socket |> put_flash(:error, I18n.error_message(error, locale)) |> load()}

          _ ->
            {:noreply,
             socket
             |> put_flash(
               :error,
               I18n.tr(
                 locale,
                 "Die Antwort konnte nicht veröffentlicht werden.",
                 "The response could not be published."
               )
             )
             |> load()}
        end
    end
  end

  defp t(assigns, de, en), do: I18n.tr(assigns.locale, de, en)

  defp store(review) do
    cond do
      review.source == "google_play" -> "Google Play"
      review.source == "app_store" -> "App Store"
      String.upcase(to_string(review.platform)) == "ANDROID" -> "Google Play"
      true -> "App Store"
    end
  end

  defp gate_class("block"), do: "badge bad"
  defp gate_class("warning"), do: "badge warn"
  defp gate_class(_), do: "badge good"

  defp issue_message(%{"message" => message}) when is_binary(message), do: message
  defp issue_message(other), do: to_string(other["code"] || "")

  defp headline(title), do: title |> to_string() |> String.trim() |> then(&if(&1 == "", do: nil, else: &1))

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
      <.page_header
        class="approvalPageHeader"
        title={t(assigns, "Freigaben", "Approvals")}
        description={
          t(
            assigns,
            "Eingereichte Antworten im direkten Vergleich mit dem Originalreview prüfen und veröffentlichen.",
            "Check submitted responses side by side with the original review, then publish."
          )
        }
      >
        <:actions>
          <.status_pill tone={if @items != [], do: "warn", else: "good"}>
            {if @items != [],
              do: t(assigns, "#{length(@items)} warten auf dich", "#{length(@items)} waiting for you"),
              else: t(assigns, "Nichts offen", "Nothing pending")}
          </.status_pill>
        </:actions>
      </.page_header>

      <section class="stack approvalQueue" aria-label={t(assigns, "Offene Freigaben", "Pending approvals")}>
        <article
          :for={%{draft: draft, review: review, app: app, gate: gate} <- @items}
          class="card approvalCard"
          id={"approval-card-#{draft.id}"}
          aria-labelledby={"approval-#{draft.id}"}
        >
          <% store = store(review) %>
          <header class="approvalCardHeader">
            <div class="approvalIdentity">
              <h2 id={"approval-#{draft.id}"}>{app.name} <span class="muted">· {store}</span></h2>
              <div class="apMeta">
                <span>{t(assigns, "Version", "Version")} {draft.version_number}</span>
                <span>
                  {t(assigns, "eingereicht von", "submitted by")} {if draft.approval_requested_by_user_id,
                    do: @users[draft.approval_requested_by_user_id] || t(assigns, "Benutzer", "User"),
                    else: "—"}
                </span>
                <span :if={draft.approval_requested_at} title={Format.date_time(draft.approval_requested_at, @locale)}>
                  <time
                    datetime={DateTime.to_iso8601(draft.approval_requested_at)}
                    title={Format.date_time(draft.approval_requested_at, @locale)}
                  >
                    {Format.relative(draft.approval_requested_at, @locale, @now)}
                  </time>
                </span>
                <.sla_tag status={review.status} due={review.sla_due_at} locale={@locale} now={@now} />
                <.link
                  :if={gate}
                  class={gate_class(gate.status)}
                  navigate={"/reviews/#{review.id}/quality-gate?draftId=#{URI.encode_www_form(draft.id)}"}
                >
                  {t(assigns, "Prüfung", "Check")}: {ReviewRelayWeb.UILabels.quality_status_label(gate.status, @locale)}
                </.link>
              </div>
            </div>
          </header>

          <div class="approvalCompareGrid">
            <section class="approvalPane approvalSource" aria-label={t(assigns, "Originalreview", "Original review")}>
              <span class="approvalPaneLabel">{t(assigns, "Originalreview", "Original review")}</span>
              <div class="inline">
                <.stars rating={review.rating} locale={@locale} />
                <h3 :if={headline(review.title)} style="margin: 0">{headline(review.title)}</h3>
              </div>
              <p class="reviewBody">{review.body || t(assigns, "Kein Reviewtext", "No review text")}</p>
              <small>
                {review.reviewer_nickname || t(assigns, "Unbekannter Autor", "Unknown reviewer")}{if review.territory,
                  do: " · #{review.territory}"}{if review.app_version, do: " · v#{review.app_version}"}
              </small>
            </section>

            <section
              class="approvalPane approvalResponse"
              aria-label={t(assigns, "Vorgeschlagene Antwort", "Proposed response")}
            >
              <span class="approvalPaneLabel">{t(assigns, "Vorgeschlagene Antwort", "Proposed response")}</span>
              <p class="reviewBody">{draft.body}</p>
              <ul :if={gate && gate.issues != []} class="muted" style="margin: 8px 0 0; padding-left: 18px">
                <li :for={issue <- Enum.take(gate.issues, 3)}>{issue_message(issue)}</li>
              </ul>
            </section>
          </div>

          <footer class="approvalActions">
            <small>
              {t(
                assigns,
                "Mit der Freigabe wird genau diese Antwortversion in #{store} veröffentlicht.",
                "Approving publishes exactly this response version to #{store}."
              )}
            </small>
            <div class="inline">
              <.link class="button secondary" navigate={"/reviews/#{review.id}#composer-title"}>
                {t(assigns, "Im Review überarbeiten", "Revise in review")}
              </.link>
              <button type="button" class="button" phx-click="approve" phx-value-draft_id={draft.id} phx-disable-with="…">
                {t(assigns, "Freigeben & veröffentlichen", "Approve & publish")}
              </button>
            </div>
          </footer>
        </article>

        <div :if={@items == []} class="card approvalEmpty">
          <div class="emptyState">
            <span class="emptyIcon" aria-hidden="true"><.icon name="approvals" /></span>
            <h2>{t(assigns, "Keine offenen Freigaben", "No pending approvals")}</h2>
            <p>
              {t(
                assigns,
                "Wenn Bearbeiter eine Antwort für eine App mit Admin-Freigabe einreichen, erscheint sie hier zur Prüfung.",
                "When editors submit a response for an app that requires admin approval, it appears here for review."
              )}
            </p>
            <div class="inline">
              <.link class="button secondary" navigate="/reviews">{t(assigns, "Zu den Reviews", "Go to reviews")}</.link>
            </div>
          </div>
        </div>
      </section>
    </Layouts.app>
    """
  end
end
