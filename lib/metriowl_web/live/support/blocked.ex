defmodule MetriOwlWeb.SupportLive.Blocked do
  @moduledoc """
  `/support/blocked` – the view of blocked installations (tenant admins only; everybody else is sent back to the
  inbox). Shows every blocked installation and the hidden content of shadow-banned installations (conversations and
  messages, read only) and lets admins unblock. Unblocking shows the installation's conversations again.
  Blocking and unblocking are audited as `support.installation_blocked` and `support.installation_unblocked`.
  """
  use MetriOwlWeb, :live_view

  import MetriOwlWeb.SupportComponents

  alias MetriOwl.Actor
  alias MetriOwl.Support.{Inbox, Team}
  alias MetriOwlWeb.Format

  @impl true
  def mount(_params, _session, socket) do
    if Actor.admin?(socket.assigns.current_actor) do
      {:ok, socket |> assign(page_title: dgettext("support", "Blocked installations")) |> load()}
    else
      {:ok, push_navigate(socket, to: "/support")}
    end
  end

  defp load(socket), do: assign(socket, rows: Inbox.blocked(socket.assigns.current_actor))

  @impl true
  def handle_event("unblock", %{"id" => id}, socket) do
    case Team.unblock(socket.assigns.current_actor, id) do
      {:ok, _} ->
        {:noreply,
         socket
         |> put_flash(:info, dgettext("support", "Installation unblocked. Its conversations are visible again."))
         |> load()}

      {:error, error} ->
        {:noreply, put_flash(socket, :error, MetriOwlWeb.I18n.error_message(error, socket.assigns.locale))}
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
      <div class="spPage">
        <.page_header
          title={dgettext("support", "Blocked installations")}
          description={
            dgettext(
              "support",
              "A blocked installation can keep writing, but nobody on the team is notified and its messages stay out of the inbox. It does not see any difference."
            )
          }
          back={%{href: "/support", label: dgettext("support", "Support")}}
        />

        <.empty_state
          :if={@rows == []}
          icon="check"
          title={dgettext("support", "No blocked installations")}
          text={dgettext("support", "You can block an installation from one of its conversations.")}
        />

        <section :for={row <- @rows} class="card spBlocked" id={"installation-#{row.installation.id}"}>
          <div class="spBlockedHead">
            <div>
              <h2 class="spSideTitle">
                {row.app_name} · {platform_option(row.installation.platform)} ·
                <code>{short_id(row.installation.installation_id)}</code>
              </h2>
              <p class="muted">
                <%= if row.installation.blocked_at do %>
                  {dgettext("support", "Blocked %{date}", date: Format.date_time(row.installation.blocked_at, @locale))}
                  <span :if={row.blocked_by}>{dgettext("support", "by %{name}", name: row.blocked_by)}</span>
                <% else %>
                  {dgettext("support", "Not blocked any more.")}
                <% end %>
              </p>
            </div>
            <button
              :if={row.installation.blocked_at}
              type="button"
              class="button secondary"
              phx-click="unblock"
              phx-value-id={row.installation.id}
              data-confirm={
                dgettext("support", "Unblock this installation? Its conversations will be visible to the team again.")
              }
            >
              {dgettext("support", "Unblock")}
            </button>
          </div>

          <details :for={entry <- row.conversations} class="spHiddenConversation" id={"hidden-#{entry.conversation.id}"}>
            <summary>
              {entry.conversation.subject || dgettext("support", "Conversation without subject")}
              <span class="muted">
                · {category_label(entry.conversation.category)} · {Format.relative(
                  entry.conversation.last_message_at,
                  @locale
                )}
              </span>
            </summary>
            <ol class="spThread">
              <li :for={m <- entry.messages} class={["spMsg", "sp-#{if m.author_kind == "user", do: "user", else: "team"}"]}>
                <div class="spMsgHead">
                  <strong>{if m.author_kind == "user", do: dgettext("support", "User"), else: dgettext("support", "Team")}</strong>
                  <time datetime={DateTime.to_iso8601(m.created_at)}>{Format.date_time(m.created_at, @locale)}</time>
                </div>
                <p class="spBody">{m.body}</p>
              </li>
            </ol>
          </details>
        </section>
      </div>
    </Layouts.app>
    """
  end
end
