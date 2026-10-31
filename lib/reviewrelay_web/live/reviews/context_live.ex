defmodule ReviewRelayWeb.ReviewsLive.Similar do
  @moduledoc "Similar reviews and published response examples (`src/app/reviews/[id]/similar/page.tsx`)."
  use ReviewRelayWeb, :live_view

  import ReviewRelayWeb.ReviewComponents
  import ReviewRelayWeb.ReviewsLive.Helpers

  alias ReviewRelay.Reviews.Display
  alias ReviewRelay.Tenancy

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    {review, app} = load_review!(socket, id)
    actor = actor(socket)

    app_names =
      ReviewRelay.Reviews.App |> Ash.read!(Tenancy.opts(actor)) |> Map.new(&{&1.id, &1.name})

    {:ok,
     assign(socket,
       review: review,
       app: app,
       now: DateTime.utc_now(),
       app_names: app_names,
       # Owners: `similarReviews` → Intelligence (access filter before ranking/LIMIT), `similarPublishedResponses` → AI.
       matches:
         ReviewRelay.Intelligence.Analytics.similar_reviews(
           actor.tenant_id,
           review.id,
           15,
           if(actor.app_ids == :all, do: nil, else: actor.app_ids)
         ),
       memory: ReviewRelay.AI.ResponseMemory.similar_published_responses(actor.tenant_id, review.id, 8),
       page_title: "Review"
     )}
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
      <.workspace_header review={@review} app_name={@app.name} locale={@locale} active="similar" now={@now} />

      <section class="card" style="margin-bottom: 16px" aria-labelledby="examples-title">
        <h2 id="examples-title" class="rdCardTitle">
          {tx("Veröffentlichte Antwortbeispiele", "Published response examples")}
        </h2>
        <p class="muted">
          {tx(
            "Orientierung für Stil und Ton. Inhaltliche Fakten müssen immer zum aktuellen Review passen.",
            "References for style and tone. Factual claims must always fit the current review."
          )}
        </p>
        <div class="stack">
          <div :for={item <- @memory} class="noteCard">
            <div class="rdDraftHead">
              <.stars rating={item.rating} locale={@locale} />
              <strong :if={Display.headline(item.title)}>{Display.headline(item.title)}</strong>
              <span class="badge">{round(item.similarity * 100)}% {tx("ähnlich", "similar")}</span>
              <.link navigate={"/reviews/#{item.id}"} style="margin-left: auto">{tx("Öffnen", "Open")} →</.link>
            </div>
            <p class="reviewBody">{item.body || "—"}</p>
            <div class="rdSection rdGood">
              <strong>{tx("Veröffentlichte Antwort", "Published response")}</strong><p>
                {item.published_response_body}
              </p>
            </div>
          </div>
          <div :if={@memory == []} class="emptyState">
            <h3>{tx("Noch keine passenden Antwortbeispiele", "No matching response examples yet")}</h3>
            <p>
              {tx(
                "Sobald ähnliche Reviews beantwortet wurden, erscheinen sie hier.",
                "Once similar reviews have been answered, they will appear here."
              )}
            </p>
          </div>
        </div>
      </section>

      <section class="card" aria-labelledby="similar-title">
        <h2 id="similar-title" class="rdCardTitle">{tx("Weitere ähnliche Reviews", "Other similar reviews")}</h2>
        <div class="stack">
          <div :for={%{review: review, score: score} <- @matches} class="noteCard">
            <div class="rdDraftHead">
              <.stars rating={review.rating} locale={@locale} />
              <strong :if={Display.headline(review.title)}>{Display.headline(review.title)}</strong>
              <.review_status status={review.status} locale={@locale} />
              <span class="badge">{round(score * 100)}% {tx("ähnlich", "similar")}</span>
              <.link navigate={"/reviews/#{review.id}"} style="margin-left: auto">{tx("Öffnen", "Open")} →</.link>
            </div>
            <p class="reviewBody">{review.body || tx("Kein Text", "No text")}</p>
            <small class="muted">{Map.get(@app_names, review.app_id, "App")}{if review.territory,
              do: " · #{review.territory}"} ·
            <.rel_time value={review.apple_created_at || review.created_at} locale={@locale} now={@now} /></small>
            <div :if={review.published_response_body} class="rdSection rdGood">
              <strong>{tx("Öffentliche Antwort", "Public response")}</strong><p>{review.published_response_body}</p>
            </div>
          </div>
          <div :if={@matches == []} class="emptyState">
            <h3>{tx("Keine ähnlichen Reviews gefunden", "No similar reviews found")}</h3>
            <p>
              {tx(
                "Für diesen Review gibt es derzeit keine ausreichend ähnlichen Treffer.",
                "There are currently no sufficiently similar matches for this review."
              )}
            </p>
          </div>
        </div>
      </section>
    </Layouts.app>
    """
  end
end

defmodule ReviewRelayWeb.ReviewsLive.Journey do
  @moduledoc "Reviewer history (`src/app/reviews/[id]/journey/page.tsx`): same pseudonymous reviewer's reviews + revisions."
  use ReviewRelayWeb, :live_view

  import ReviewRelayWeb.ReviewComponents
  import ReviewRelayWeb.ReviewsLive.Helpers

  alias ReviewRelay.Reviews.Display
  alias ReviewRelayWeb.Format

  @review_keys ~w(id rating title body status published_response_body source app_version apple_created_at created_at
                  resolution_score)a
  @revision_keys ~w(id previous_rating new_rating previous_body new_body detected_at)a

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    {review, app} = load_review!(socket, id)

    {:ok,
     assign(socket,
       review: review,
       app: app,
       now: DateTime.utc_now(),
       journey: journey!(tenant_id(socket), review.id),
       page_title: "Review"
     )}
  end

  # `reviewerJourney` belongs to Insights (`ReviewRelay.Insights.Advanced.reviewer_journey/2`, stored reviewer key and
  # resolution score of `review_insights`); its rows are SQL maps with string keys.
  defp journey!(tenant_id, review_id) do
    case ReviewRelay.Insights.Advanced.reviewer_journey(tenant_id, review_id) do
      nil ->
        raise ReviewRelayWeb.ReviewsLive.NotFoundError

      journey ->
        %{
          reviewer_key: journey.reviewer_key,
          reviews:
            Enum.map(journey.reviews, &(&1 |> pick(@review_keys) |> Map.update!(:resolution_score, fn s -> s || 0 end))),
          revisions: Enum.map(journey.revisions, &pick(&1, @revision_keys))
        }
    end
  end

  defp pick(row, keys), do: Map.new(keys, &{&1, Map.get(row, Atom.to_string(&1))})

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
      <.workspace_header review={@review} app_name={@app.name} locale={@locale} active="journey" now={@now} />
      <p class="muted" style="margin-top: 0">
        {tx(
          "Weitere Bewertungen desselben pseudonymisierten Reviewers innerhalb dieser App.",
          "Other reviews from the same pseudonymous reviewer within this app."
        )}
      </p>

      <details :if={@journey.reviewer_key} class="helpDisclosure" style="margin-bottom: 16px">
        <summary>{tx("Technische Zuordnung anzeigen", "Show technical matching details")}</summary>
        <div class="helpDisclosureBody">
          <p>
            {tx(
              "Die Zuordnung gilt nur innerhalb dieser App und verwendet eine lokale pseudonymisierte Kennung.",
              "The match applies only within this app and uses a local pseudonymous identifier."
            )}
          </p>
          <code style="display: block; word-break: break-all">{@journey.reviewer_key}</code>
        </div>
      </details>

      <h2>{tx("Bewertungen dieses Reviewers", "Reviews from this reviewer")}</h2>
      <div class="stack">
        <div :for={row <- @journey.reviews} class="card">
          <div class="header">
            <div>
              <div class="inline">
                <.stars rating={row.rating} locale={@locale} /><strong :if={Display.headline(row.title)}>{Display.headline(
                  row.title
                )}</strong>
              </div>
              <small>{Display.store_name(row.source)}{if row.app_version, do: " · v#{row.app_version}"} · {Format.date_time(
                row.apple_created_at || row.created_at,
                @locale
              )}</small>
            </div>
            <span class="badge">{tx("Klärung", "Resolution")} {row.resolution_score}/100</span>
          </div>
          <p class="reviewBody">{row.body || "—"}</p>
          <div :if={row.published_response_body} class="notice">
            <strong>{tx("Öffentliche Antwort", "Public response")}</strong><p>{row.published_response_body}</p>
          </div>
          <%= if row.id != @review.id do %>
            <.link class="button secondary" navigate={"/reviews/#{row.id}"}>{tx("Review öffnen", "Open review")}</.link>
          <% else %>
            <span class="badge good">{tx("Aktueller Review", "Current review")}</span>
          <% end %>
        </div>
      </div>

      <h2 style="margin-top: 20px">{tx("Änderungen an diesem Review", "Changes to this review")}</h2>
      <div class="stack">
        <div :for={r <- @journey.revisions} class="card">
          <div class="header">
            <strong>{r.previous_rating}★ → {r.new_rating}★</strong><span class="badge">{Format.date_time(
              r.detected_at,
              @locale
            )}</span>
          </div>
          <div class="grid cols2">
            <div>
              <h3>{tx("Vorher", "Before")}</h3><p class="reviewBody">{r.previous_body || "—"}</p>
            </div>
            <div>
              <h3>{tx("Nachher", "After")}</h3><p class="reviewBody">{r.new_body || "—"}</p>
            </div>
          </div>
        </div>
        <div :if={@journey.revisions == []} class="card emptyState">
          <h3>{tx("Keine nachträgliche Änderung", "No subsequent change")}</h3>
          <p>
            {tx(
              "Für diesen Review wurde bisher keine spätere Änderung erkannt.",
              "No later edit has been detected for this review."
            )}
          </p>
        </div>
      </div>
    </Layouts.app>
    """
  end
end
