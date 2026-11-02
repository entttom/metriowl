defmodule ReviewRelayWeb.ReviewsLive.InboxZero do
  @moduledoc "Focus mode `/reviews/inbox-zero` (`src/app/reviews/inbox-zero/page.tsx`, `InboxZeroKeys.tsx`)."
  use ReviewRelayWeb, :live_view

  import ReviewRelayWeb.ReviewComponents
  import ReviewRelayWeb.ReviewsLive.Helpers

  alias ReviewRelay.Auth.Access
  alias ReviewRelay.Reviews.{Display, InboxZero, Review}
  alias ReviewRelay.Tenancy

  @max_skips 40
  @key_labels %{
    "o" => {"Öffnen & antworten", "Open & respond"},
    "c" => {"Übernehmen", "Claim"},
    "s" => {"24 Std. zurückstellen", "Snooze 24 h"},
    "n" => {"Keine Antwort nötig", "No response needed"},
    "h" => {"An Support übergeben", "Hand off to support"},
    "j" => {"Überspringen", "Skip"}
  }

  @impl true
  def mount(_params, _session, socket) do
    {:ok, assign(socket, page_title: ReviewRelayWeb.I18n.tr(socket.assigns.locale, "Fokusmodus", "Focus mode"))}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    skipped =
      params
      |> Map.get("skip", "")
      |> List.wrap()
      |> List.first()
      |> to_string()
      |> String.split(",")
      |> Enum.map(&String.trim/1)
      |> Enum.filter(&Regex.match?(~r/^[\w-]{1,80}$/, &1))
      |> Enum.uniq()
      |> Enum.take(@max_skips)

    {:noreply, socket |> assign(skipped: skipped) |> load()}
  end

  defp load(socket) do
    actor = actor(socket)
    skipped = socket.assigns.skipped
    queue = actor |> InboxZero.queue(4 + length(skipped)) |> Enum.reject(&(&1.id in skipped))
    review = List.first(queue)
    review = review && Ash.load!(review, [:triage_state], Tenancy.system_opts(actor.tenant_id))
    stats = InboxZero.stats(actor)
    start = DateTime.utc_now() |> DateTime.to_date() |> DateTime.new!(~T[00:00:00], "Etc/UTC")
    done = InboxZero.done_today(actor.tenant_id, actor.user_id, start)
    can_edit = Access.can_edit_reviews?(actor)
    may_decide = review != nil and InboxZero.decision_permitted?(actor, review)

    claimable =
      review != nil and can_edit and review.assigned_user_id != actor.user_id and
        (is_nil(review.assigned_user_id) or actor.role == "admin")

    can_snooze = may_decide and is_nil(InboxZero.blocker(review, "snooze"))
    can_no_reply = may_decide and is_nil(InboxZero.blocker(review, "no_reply"))

    keys =
      if review,
        do:
          ["o"] ++
            if(claimable, do: ["c"], else: []) ++
            if(can_snooze, do: ["s"], else: []) ++
            if(can_no_reply, do: ["n"], else: []) ++ if(can_edit, do: ["h"], else: []) ++ ["j"],
        else: []

    assign(socket,
      key_labels: @key_labels,
      review: review,
      up_next: Enum.slice(queue, 1, 3),
      stats: stats,
      done: done,
      progress: if(done + stats.open > 0, do: round(done / (done + stats.open) * 100), else: 100),
      can_edit: can_edit,
      may_decide: may_decide,
      claimable: claimable,
      can_snooze: can_snooze,
      can_no_reply: can_no_reply,
      keys: keys,
      now: DateTime.utc_now(),
      no_reviews_yet: is_nil(review) and skipped == [] and not Ash.exists?(Review, Tenancy.opts(actor))
    )
  end

  defp skip_href(skipped, review) do
    "/reviews/inbox-zero?skip=" <>
      URI.encode_www_form((skipped ++ [review.id]) |> Enum.take(-@max_skips) |> Enum.join(","))
  end

  @impl true
  def handle_event("decide", %{"reviewId" => review_id, "action" => action} = params, socket) do
    result = InboxZero.apply(tenant_id(socket), actor(socket), review_id, action, snooze_hours: params["snoozeHours"])

    socket =
      case result do
        :ok ->
          text =
            case action do
              "no_reply" -> {"Review als „keine Antwort nötig“ erledigt.", "Review marked done as “no reply needed”."}
              "ignore" -> {"Review wird ignoriert.", "Review ignored."}
              "snooze" -> {"Review wurde zurückgestellt.", "Review snoozed."}
              "claim" -> {"Review wurde übernommen.", "Review claimed."}
              _ -> {"Snooze aufgehoben.", "Snooze removed."}
            end

          flash(socket, :info, text)

        {:error, %ReviewRelay.UserError{de: de, en: en}} ->
          flash(socket, :error, {de, en})

        {:error, :already_assigned} ->
          flash(
            socket,
            :error,
            {"Dieser Review ist bereits einem anderen Bearbeiter zugewiesen.",
             "This review is already assigned to another editor."}
          )

        {:error, _} ->
          flash(socket, :error, {"Die Aktion konnte nicht abgeschlossen werden.", "The action could not be completed."})
      end

    {:noreply, load(socket)}
  end

  @impl true
  def render(assigns) do
    assigns =
      assign(assigns, triage: assigns.review && is_struct(assigns.review.triage_state) && assigns.review.triage_state)

    ~H"""
    <Layouts.app
      flash={@flash}
      current_actor={@current_actor}
      nav_counts={@nav_counts}
      current_path={@current_path}
      locale={@locale}
      theme={@theme}
      main_class="izPage"
    >
      <.page_header
        back={%{href: "/reviews", label: tx("Zurück zur Liste", "Back to list")}}
        title={tx("Fokusmodus", "Focus mode")}
        description={
          tx(
            "Ein Review nach dem anderen – entscheiden, weiter. Die dringendsten zuerst.",
            "One review at a time – decide, move on. Most urgent first."
          )
        }
      />

      <section class="card izProgressCard" aria-label={tx("Fortschritt heute", "Progress today")}>
        <div class="izProgressHead">
          <p class="izDone">
            <strong>{@done}</strong> {tx("heute erledigt", "done today")}<span class="muted"> · {still_open(@stats.open)}</span>
          </p>
          <div class="izCounts">
            <.link class={@stats.overdue > 0 && "izBad"} navigate="/reviews?scope=overdue"><strong>{@stats.overdue}</strong> {tx(
              "überfällig",
              "overdue"
            )}</.link>
            <.link navigate="/reviews?scope=unassigned"><strong>{@stats.unassigned}</strong> {tx(
              "nicht zugewiesen",
              "unassigned"
            )}</.link>
            <.link :if={@can_edit} navigate="/reviews?scope=mine"><strong>{@stats.mine}</strong> {tx(
              "mir zugewiesen",
              "assigned to me"
            )}</.link>
            <.link :if={@skipped != []} patch="/reviews/inbox-zero">{skipped_reset(length(@skipped))}</.link>
          </div>
        </div>
        <div
          class="progress izProgress"
          role="progressbar"
          aria-label={tx("Anteil heute erledigt", "Share done today")}
          aria-valuemin="0"
          aria-valuemax="100"
          aria-valuenow={@progress}
        >
          <span style={"width: #{@progress}%"}></span>
        </div>
      </section>

      <%= cond do %>
        <% @no_reviews_yet -> %>
          <div class="card izCard">
            <.empty_state
              icon="reviews"
              title={tx("Noch keine Reviews", "No reviews yet")}
              text={
                if @current_actor.role == "admin",
                  do:
                    tx(
                      "Sobald ein Store verbunden ist und die ersten Reviews abgerufen wurden, arbeitest du sie hier eine nach der anderen ab.",
                      "Once a store is connected and the first reviews have been fetched, you work through them here one by one."
                    ),
                  else:
                    tx(
                      "Ein Administrator muss zuerst einen Store verbinden. Danach erscheinen hier neue Reviews zur Bearbeitung.",
                      "An administrator first needs to connect a store. New reviews to work on will then appear here."
                    )
              }
            >
              <:action :if={@current_actor.role == "admin"}>
                <.link class="button" navigate="/onboarding">{tx("Einrichtung öffnen", "Open setup")}</.link>
              </:action>
            </.empty_state>
          </div>
        <% is_nil(@review) -> %>
          <div class="card izCard">
            <.empty_state
              icon="check"
              title={
                if @skipped != [],
                  do: tx("Keine weiteren Reviews", "No more reviews"),
                  else: tx("Alles erledigt", "All caught up")
              }
              text={
                if @skipped != [],
                  do: tx("Du hast die übrigen offenen Reviews übersprungen.", "You skipped the remaining open reviews."),
                  else:
                    tx(
                      "Gerade braucht kein zugänglicher Review eine Entscheidung.",
                      "No accessible review needs a decision right now."
                    )
              }
            >
              <:action>
                <.link :if={@skipped != []} class="button" patch="/reviews/inbox-zero">{tx(
                  "Übersprungene erneut zeigen",
                  "Show skipped again"
                )}</.link>
                <.link class="button secondary" navigate="/reviews">{tx("Zur Liste", "Go to list")}</.link>
              </:action>
            </.empty_state>
          </div>
        <% true -> %>
          <article class="card izCard" aria-labelledby="iz-current">
            <div class="izCardHead">
              <h2 id="iz-current" class="inline">
                <.stars rating={@review.rating} locale={@locale} /><span>{@review.app && @review.app.name} · {Display.review_store_name(
                  @review
                )}</span>
              </h2>
              <div class="inline">
                <.review_status status={@review.status} locale={@locale} />
                <.priority_tag priority={@triage && @triage.priority} route={@triage && @triage.route} locale={@locale} />
                <.sla_tag status={@review.status} sla_due_at={@review.sla_due_at} locale={@locale} now={@now} />
              </div>
            </div>
            <h3 :if={Display.headline(@review.title)} class="izTitle">{Display.headline(@review.title)}</h3>
            <%!-- .reviewBody keeps whitespace (pre-wrap): the text must touch the tags, so no formatter line breaks --%>
            <p :if={@review.body} class="reviewBody" phx-no-format>{String.trim(@review.body)}</p>
            <p :if={!@review.body} class="reviewBody" phx-no-format><span class="muted">{tx("Kein Bewertungstext", "No review text")}</span></p>
            <p class="izMeta">
              {[@review.reviewer_nickname, @review.territory, @review.app_version && "v#{@review.app_version}"]
              |> Enum.reject(&(&1 in [nil, ""]))
              |> Enum.join(" · ")} ·
              <.rel_time value={@review.apple_created_at || @review.created_at} locale={@locale} now={@now} />{cond do
                @review.assigned_user_id == @current_actor.user_id -> " · " <> tx("Dir zugewiesen", "Assigned to you")
                @review.assigned_user_id -> " · " <> tx("Bereits zugewiesen", "Already assigned")
                true -> ""
              end}
            </p>
            <div :if={@can_edit and not @may_decide} class="notice izNotice">
              {tx(
                "Dieser Review ist einer anderen Person zugewiesen. Du kannst ihn ansehen oder überspringen – entscheiden kann nur die zuständige Person oder ein Admin.",
                "This review is assigned to someone else. You can view or skip it – only the assignee or an admin can decide on it."
              )}
            </div>
            <div :if={(@may_decide or not @can_edit) and @review.status == "awaiting_approval"} class="notice izNotice">
              {tx(
                "Für diesen Review wartet eine Antwort auf Admin-Freigabe.",
                "A response for this review is awaiting admin approval."
              )}
            </div>
            <div class="izActions">
              <.link data-inbox-key="o" class="button" navigate={"/reviews/#{@review.id}"}>{if @can_edit,
                do: tx("Öffnen & antworten", "Open & respond"),
                else: tx("Öffnen", "Open")}<kbd>O</kbd></.link>
              <form :if={@claimable} phx-submit="decide" id="iz-claim">
                <input type="hidden" name="reviewId" value={@review.id} /><input type="hidden" name="action" value="claim" /><button
                  data-inbox-key="c"
                  class="button secondary"
                >{tx("Übernehmen", "Claim")}<kbd>C</kbd></button>
              </form>
              <form :if={@can_snooze} phx-submit="decide" id="iz-snooze">
                <input type="hidden" name="reviewId" value={@review.id} /><input type="hidden" name="action" value="snooze" /><input
                  type="hidden"
                  name="snoozeHours"
                  value="24"
                /><button data-inbox-key="s" class="button secondary">{tx("24 Std. zurückstellen", "Snooze 24 h")}<kbd>S</kbd></button>
              </form>
              <form :if={@can_no_reply} phx-submit="decide" id="iz-no-reply">
                <input type="hidden" name="reviewId" value={@review.id} /><input
                  type="hidden"
                  name="action"
                  value="no_reply"
                /><button data-inbox-key="n" class="button secondary">{tx("Keine Antwort nötig", "No response needed")}<kbd>N</kbd></button>
              </form>
              <.link :if={@can_edit} data-inbox-key="h" class="button secondary" navigate={"/reviews/#{@review.id}/handoff"}>{tx(
                "An Support übergeben",
                "Hand off to support"
              )}<kbd>H</kbd></.link>
              <.link data-inbox-key="j" class="button ghost" patch={skip_href(@skipped, @review)}>{tx(
                "Überspringen",
                "Skip"
              )}<kbd>J</kbd></.link>
            </div>
            <p :if={!@can_edit} class="izMeta">
              {tx(
                "Mit Leserechten kannst du Reviews ansehen, aber keine Entscheidungen treffen.",
                "With read access you can view reviews but not make decisions."
              )}
            </p>
          </article>
          <section :if={@keys != []} class="izKeys" aria-labelledby="iz-keys-title" id="iz-keys" phx-hook="InboxZeroKeys">
            <h3 id="iz-keys-title">{tx("Tastenkürzel", "Keyboard shortcuts")}</h3>
            <ul>
              <li :for={key <- @keys}>
                <kbd>{String.upcase(key)}</kbd><span>{pair(Map.get(@key_labels, key), @locale)}</span>
              </li>
            </ul>
          </section>
          <section :if={@up_next != []} class="izNext" aria-labelledby="iz-next">
            <h3 id="iz-next">{tx("Danach", "Then")}</h3>
            <ol>
              <li :for={next <- @up_next}>
                <.link navigate={"/reviews/#{next.id}"}><.stars rating={next.rating} locale={@locale} /><span>{next.app &&
                  next.app.name} — {case Display.excerpt(next, 90) do
                  "" -> tx("Review ohne Text", "Review without text")
                  text -> text
                end}</span></.link>
              </li>
            </ol>
          </section>
      <% end %>
    </Layouts.app>
    """
  end

  defp still_open(count), do: tx("noch %{count} offen", "%{count} still open", count: count)
  defp skipped_reset(count), do: tx("%{count} übersprungen – zurücksetzen", "%{count} skipped – reset", count: count)
end
