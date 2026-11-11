defmodule ReviewRelayWeb.ReviewsLive.SavedViews do
  @moduledoc "Saved review views `/reviews/views` (`src/app/reviews/views/page.tsx`); `?query=` prefills the form."
  use ReviewRelayWeb, :live_view

  import ReviewRelayWeb.ReviewComponents
  import ReviewRelayWeb.ReviewsLive.Helpers

  alias ReviewRelay.Reviews.SavedViews

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     assign(socket, page_title: ReviewRelayWeb.I18n.tr(socket.assigns.locale, "Gespeicherte Ansichten", "Saved views"))}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    query = if is_binary(params["query"]), do: String.slice(params["query"], 0, 1500), else: ""
    {:noreply, assign(socket, suggested_query: query, views: SavedViews.for_user(actor(socket)))}
  end

  @impl true
  def handle_event("save", %{"name" => name} = params, socket) do
    saved = SavedViews.save(actor(socket), name, params["queryString"])
    socket = result(socket, saved)

    # A rejected name keeps the form with its filters; only a saved view leads back to the plain list.
    case saved do
      {:error, _} -> {:noreply, socket}
      _ -> {:noreply, push_patch(socket, to: "/reviews/views")}
    end
  end

  def handle_event("delete", %{"view_id" => id}, socket) do
    socket = result(socket, SavedViews.delete(actor(socket), id))
    {:noreply, assign(socket, views: SavedViews.for_user(actor(socket)))}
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
      <.page_header
        back={%{href: "/reviews", label: tx("Zurück zur Liste", "Back to list")}}
        title={tx("Gespeicherte Ansichten", "Saved views")}
        description={
          tx(
            "Häufig verwendete Review-Filter speichern und mit einem Klick wieder öffnen – auch über „Ansicht & Export“ in der Review-Liste.",
            "Save frequently used review filters and reopen them with one click – also from “View & export” in the review list."
          )
        }
      />

      <%= if @suggested_query != "" do %>
        <div class="card" style="margin-bottom: 16px">
          <h2>{tx("Aktuelle Filter speichern", "Save current filters")}</h2>
          <p class="muted">
            {tx(
              "Die Filter aus der Review-Übersicht wurden übernommen. Gib der Ansicht nur noch einen Namen.",
              "The filters from the review list have been carried over. Just give this view a name."
            )}
          </p>
          <form class="stack" phx-submit="save" id="saved-view-form">
            <input type="hidden" name="queryString" value={@suggested_query} />
            <label>{tx("Name", "Name")}<input
              name="name"
              required
              maxlength="80"
              placeholder={tx("z. B. Meine offenen 1–2-Sterne-Reviews", "e.g. My open 1–2 star reviews")}
            /></label>
            <button class="button">{tx("Ansicht speichern", "Save view")}</button>
          </form>
        </div>
      <% else %>
        <div class="card" style="margin-bottom: 16px">
          <.empty_state
            compact
            icon="search"
            title={tx("Neue Ansicht anlegen", "Create a new view")}
            text={
              tx(
                "Setze in der Review-Liste die gewünschten Filter und wähle unter „Ansicht & Export“ den Eintrag „Aktuelle Filter speichern“.",
                "Set the filters you want in the review list, then choose “Save current filters” under “View & export”."
              )
            }
          >
            <:action>
              <.link class="button" navigate="/reviews">{tx("Zur Review-Liste", "Go to review list")}</.link>
            </:action>
          </.empty_state>
        </div>
      <% end %>

      <div class="stack">
        <div :for={view <- @views} class="card">
          <div class="header">
            <div>
              <h2>{view.name}</h2><small>{tx("Gespeicherter Review-Filter", "Saved review filter")}</small>
            </div>
            <div class="inline">
              <.link
                class="button"
                navigate={if view.query_string == "", do: "/reviews?scope=open", else: "/reviews?" <> view.query_string}
              >{tx("Öffnen", "Open")}</.link>
              <button
                type="button"
                class="button danger"
                phx-click="delete"
                phx-value-view_id={view.id}
                data-confirm={tx("Ansicht „%{name}“ wirklich löschen?", "Delete view “%{name}”?", name: view.name)}
              >{tx("Löschen", "Delete")}</button>
            </div>
          </div>
        </div>
        <p :if={@views == [] and @suggested_query != ""} class="muted">
          {tx("Noch keine gespeicherten Ansichten.", "No saved views yet.")}
        </p>
      </div>
    </Layouts.app>
    """
  end
end
