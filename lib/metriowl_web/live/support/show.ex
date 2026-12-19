defmodule MetriOwlWeb.SupportLive.Show do
  @moduledoc """
  `/support/:id` – one conversation: the thread (internal notes marked), the composer for replies and internal notes
  with images, the reply helpers (templates, AI draft, translation), status, assignment, the link with a known issue,
  the diagnostics panel with links into the product analytics, and – for admins – blocking the installation and
  deleting the conversation. Viewers read but cannot change anything; the buttons are not shown and the domain
  functions (`MetriOwl.Support.Team`) refuse them anyway. New messages arrive live (PubSub of the app). Opening the
  page (and every update while it is open, and a reply) marks the conversation as read for the member
  (`MetriOwl.Support.Inbox.mark_read/2`).

  GitHub conversations (change `add-github-issues-inbox`): the head links the issue and shows its labels; the
  composer says "Public on GitHub", takes no images and is locked for replies (notes still work) without a connected
  GitHub account (with a link to connect it) or when the repository is no longer switched on. No diagnostics panel,
  no blocking.
  """
  use MetriOwlWeb, :live_view

  import MetriOwlWeb.SupportComponents

  alias MetriOwl.Actor
  alias MetriOwl.Intelligence.ProductIntelligence
  alias MetriOwl.Settings.GithubUserAuth
  alias MetriOwl.Support.{Events, GitHubIssues, Inbox, KnownIssues, ReplyHelpers, Team}
  alias MetriOwlWeb.Format

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    actor = socket.assigns.current_actor

    case Inbox.get(actor, id) do
      {:ok, data} ->
        if connected?(socket) do
          Events.subscribe(actor.tenant_id, [data.conversation.app_id])
          Inbox.mark_read(actor, id)
        end

        {:ok,
         socket
         |> assign(
           page_title: data.conversation.subject || dgettext("support", "Conversation"),
           id: id,
           can_write: Actor.editor?(actor),
           is_admin: Actor.admin?(actor),
           body: "",
           internal: false,
           close: false,
           template_id: "",
           instruction: "",
           translations: %{},
           busy: nil
         )
         |> allow_upload(:images,
           accept: ~w(.jpg .jpeg .png),
           max_entries: 5,
           max_file_size: 8_000_000
         )
         |> load(data)}

      {:error, :not_found} ->
        raise MetriOwlWeb.ReviewsLive.NotFoundError
    end
  end

  defp load(socket, data \\ nil) do
    actor = socket.assigns.current_actor

    case data || reload(actor, socket.assigns.id) do
      nil ->
        socket
        |> put_flash(:error, dgettext("support", "This conversation was deleted."))
        |> push_navigate(to: "/support")

      data ->
        conversation = data.conversation

        assign(socket,
          data: data,
          templates: if(socket.assigns.can_write, do: ReplyHelpers.templates(actor, conversation.app_id), else: []),
          assignable: assignable(socket.assigns.can_write, actor, conversation.app_id),
          issues: known_issues(actor, conversation.app_id),
          ai: ReplyHelpers.ai_status(actor.tenant_id),
          diagnostic_message: diagnostic_message(data.messages),
          github?: conversation.channel == "github",
          github_lock: github_lock(socket.assigns.can_write, actor, conversation)
        )
    end
  end

  defp reload(actor, id) do
    case Inbox.get(actor, id) do
      {:ok, data} -> data
      _ -> nil
    end
  end

  # Why a GitHub conversation cannot be answered right now: nil, :repo_off or :not_connected.
  defp github_lock(true, actor, %{channel: "github"} = conversation) do
    cond do
      GitHubIssues.writable(actor.tenant_id, conversation) != :ok -> :repo_off
      is_nil(GithubUserAuth.connection(actor.tenant_id, actor.user_id)) -> :not_connected
      true -> nil
    end
  end

  defp github_lock(_can_write, _actor, _conversation), do: nil

  defp assignable(false, _actor, _app_id), do: []

  defp assignable(true, actor, app_id),
    do: MetriOwl.Reviews.Collaboration.assignable_users(actor.tenant_id, app_id)

  defp known_issues(actor, app_id) do
    actor.tenant_id
    |> ProductIntelligence.list_known_issues(actor)
    |> Enum.filter(&(&1.app_id == app_id))
  rescue
    _ -> []
  end

  # The newest user message with a full diagnostic snapshot, else the newest user message.
  defp diagnostic_message(entries) do
    users = for %{message: %{author_kind: "user"} = message} <- entries, do: message
    Enum.find(Enum.reverse(users), &full?/1) || List.last(users)
  end

  defp full?(message),
    do: Map.has_key?(message.diagnostics, "app_build") or Map.has_key?(message.diagnostics, "recent_events")

  # ------------------------------------------------------------------------------------------------ events

  @impl true
  def handle_event("validate", params, socket) do
    {:noreply,
     assign(socket,
       body: params["body"] || "",
       internal: params["internal"] == "true",
       close: params["status"] == "resolved",
       template_id: params["template_id"] || "",
       instruction: params["instruction"] || ""
     )}
  end

  def handle_event("send", params, socket) do
    socket = assign(socket, body: params["body"] || "", internal: params["internal"] == "true")

    uploads =
      consume_uploaded_entries(socket, :images, fn %{path: path}, _entry ->
        {:ok, %{data: read_upload(path)}}
      end)

    params = Map.put(params, "status", if(params["status"] == "resolved", do: "resolved", else: "waiting_for_user"))

    case Team.reply(socket.assigns.current_actor, socket.assigns.id, params, uploads) do
      {:ok, _} ->
        message =
          cond do
            socket.assigns.internal -> dgettext("support", "Note saved.")
            socket.assigns.github? -> dgettext("support", "Reply posted on GitHub.")
            true -> dgettext("support", "Reply sent. The app shows it at its next check.")
          end

        {:noreply,
         socket
         |> put_flash(:info, message)
         |> assign(body: "", internal: false, close: false, template_id: "")
         |> load()}

      {:error, error} ->
        {:noreply, put_flash(socket, :error, MetriOwlWeb.I18n.error_message(error, socket.assigns.locale))}
    end
  end

  def handle_event("cancel_upload", %{"ref" => ref}, socket), do: {:noreply, cancel_upload(socket, :images, ref)}

  def handle_event("set_status", %{"status" => status}, socket) do
    case Team.set_status(socket.assigns.current_actor, socket.assigns.id, status) do
      {:ok, _} -> {:noreply, socket |> put_flash(:info, dgettext("support", "Status changed.")) |> load()}
      {:error, error} -> {:noreply, flash_error(socket, error)}
    end
  end

  def handle_event("assign", %{"assignee" => user_id}, socket) do
    case Team.assign(socket.assigns.current_actor, socket.assigns.id, user_id) do
      {:ok, _} -> {:noreply, socket |> put_flash(:info, dgettext("support", "Assignment saved.")) |> load()}
      {:error, error} -> {:noreply, flash_error(socket, error)}
    end
  end

  def handle_event("link_issue", %{"known_issue_id" => ""}, socket), do: {:noreply, socket}

  def handle_event("link_issue", params, socket) do
    opts = [auto_reply: params["auto_reply"] == "true", close_message: params["close_message"] == "true"]

    case KnownIssues.link(socket.assigns.current_actor, socket.assigns.id, params["known_issue_id"], opts) do
      {:ok, _} -> {:noreply, socket |> put_flash(:info, dgettext("support", "Known issue linked.")) |> load()}
      {:error, error} -> {:noreply, flash_error(socket, error)}
    end
  end

  def handle_event("unlink_issue", _params, socket) do
    case KnownIssues.unlink(socket.assigns.current_actor, socket.assigns.id) do
      {:ok, _} -> {:noreply, socket |> put_flash(:info, dgettext("support", "Link removed.")) |> load()}
      {:error, error} -> {:noreply, flash_error(socket, error)}
    end
  end

  def handle_event("insert_template", _params, socket) do
    case Enum.find(socket.assigns.templates, &(&1.id == socket.assigns.template_id)) do
      nil ->
        {:noreply, put_flash(socket, :error, dgettext("support", "Please choose a template first."))}

      template ->
        body = if socket.assigns.body == "", do: template.body, else: socket.assigns.body <> "\n\n" <> template.body
        {:noreply, assign(socket, body: body, internal: false)}
    end
  end

  def handle_event("ai_draft", _params, %{assigns: %{busy: nil}} = socket) do
    actor = socket.assigns.current_actor
    id = socket.assigns.id
    instruction = socket.assigns.instruction

    {:noreply,
     socket
     |> assign(busy: :draft)
     |> start_async(:ai_draft, fn -> ReplyHelpers.draft(actor, id, instruction: instruction) end)}
  end

  def handle_event("translate_draft", _params, %{assigns: %{busy: nil}} = socket) do
    actor = socket.assigns.current_actor
    id = socket.assigns.id
    text = socket.assigns.body
    target = user_language(socket.assigns.data.installation)

    {:noreply,
     socket
     |> assign(busy: :translate_draft)
     |> start_async(:translate_draft, fn -> ReplyHelpers.translate(actor, id, text, target) end)}
  end

  def handle_event("translate_message", %{"id" => message_id}, %{assigns: %{busy: nil}} = socket) do
    actor = socket.assigns.current_actor
    id = socket.assigns.id
    target = socket.assigns.locale

    text =
      Enum.find_value(socket.assigns.data.messages, "", fn %{message: m} -> m.id == message_id && m.body end)

    {:noreply,
     socket
     |> assign(busy: {:translate_message, message_id})
     |> start_async(:translate_message, fn -> {message_id, ReplyHelpers.translate(actor, id, text, target)} end)}
  end

  def handle_event(event, _params, socket) when event in ["ai_draft", "translate_draft", "translate_message"],
    do: {:noreply, socket}

  def handle_event("block", _params, socket) do
    data = socket.assigns.data

    case Team.block(socket.assigns.current_actor, data.conversation.installation_ref) do
      {:ok, _} ->
        {:noreply,
         socket
         |> put_flash(:info, dgettext("support", "Installation blocked. Its conversations moved to the blocked view."))
         |> push_navigate(to: "/support/blocked")}

      {:error, error} ->
        {:noreply, flash_error(socket, error)}
    end
  end

  def handle_event("delete", _params, socket) do
    case Team.delete_conversation(socket.assigns.current_actor, socket.assigns.id) do
      :ok ->
        {:noreply,
         socket |> put_flash(:info, dgettext("support", "Conversation deleted.")) |> push_navigate(to: "/support")}

      {:error, error} ->
        {:noreply, flash_error(socket, error)}
    end
  end

  # The temporary file of an upload is written by LiveView itself; an unreadable file counts as invalid (empty) data.
  defp read_upload(path) do
    case :file.read_file(path) do
      {:ok, data} -> data
      _ -> ""
    end
  end

  @impl true
  def handle_async(:ai_draft, {:ok, {:ok, text}}, socket) do
    {:noreply,
     socket
     |> assign(busy: nil, body: text, internal: false)
     |> put_flash(:info, dgettext("support", "Draft inserted. Read it, change it if needed and send it yourself."))}
  end

  def handle_async(:translate_draft, {:ok, {:ok, text}}, socket) do
    {:noreply, socket |> assign(busy: nil, body: text) |> put_flash(:info, dgettext("support", "Draft translated."))}
  end

  def handle_async(:translate_message, {:ok, {message_id, {:ok, text}}}, socket) do
    {:noreply, assign(socket, busy: nil, translations: Map.put(socket.assigns.translations, message_id, text))}
  end

  def handle_async(:translate_message, {:ok, {_message_id, {:error, error}}}, socket),
    do: {:noreply, socket |> assign(busy: nil) |> flash_error(error)}

  def handle_async(_name, {:ok, {:error, error}}, socket),
    do: {:noreply, socket |> assign(busy: nil) |> flash_error(error)}

  def handle_async(_name, _failed, socket),
    do:
      {:noreply,
       socket |> assign(busy: nil) |> put_flash(:error, dgettext("support", "That did not work. Try again later."))}

  @impl true
  def handle_info({:support_event, %{type: :deleted, conversation_id: id}}, %{assigns: %{id: id}} = socket) do
    {:noreply,
     socket |> put_flash(:error, dgettext("support", "This conversation was deleted.")) |> push_navigate(to: "/support")}
  end

  def handle_info({:support_event, %{conversation_id: id}}, %{assigns: %{id: id}} = socket) do
    Inbox.mark_read(socket.assigns.current_actor, id)
    {:noreply, load(socket)}
  end

  def handle_info(_other, socket), do: {:noreply, socket}

  defp flash_error(socket, error),
    do: put_flash(socket, :error, MetriOwlWeb.I18n.error_message(error, socket.assigns.locale))

  defp user_language(%{locale: "de" <> _}), do: "de"
  defp user_language(_), do: "en"

  defp ai_reason(:not_configured), do: dgettext("support", "AI is not set up for this workspace.")
  defp ai_reason(:budget_exhausted), do: dgettext("support", "The AI budget of this month is used up.")

  # ------------------------------------------------------------------------------------------------ view

  @impl true
  def render(assigns) do
    conversation = assigns.data.conversation
    installation = assigns.data.installation

    assigns =
      assign(assigns, conversation: conversation, installation: installation, count: length(assigns.data.messages))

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
          title={@conversation.subject || dgettext("support", "Conversation")}
          back={%{href: "/support", label: dgettext("support", "Support")}}
        >
          <:actions>
            <.status_pill tone={status_tone(@conversation.status)}>{status_label(@conversation.status)}</.status_pill>
            <.status_pill tone="neutral" dot={false}>{category_label(@conversation.category)}</.status_pill>
            <.status_pill :if={rating_label(@conversation.rating)} tone="neutral" dot={false}>
              {rating_label(@conversation.rating)}
            </.status_pill>
          </:actions>
        </.page_header>

        <div :if={@github?} class="spIssueHead" id="github-issue-head">
          <.github_mark />
          <a href={issue_url(@conversation)} target="_blank" rel="noopener noreferrer" class="spIssueRef">
            {issue_ref(@conversation)} <span aria-hidden="true">↗</span>
          </a>
          <span :if={@conversation.github_author} class="muted">
            {dgettext("support", "opened by @%{login}", login: @conversation.github_author)}
          </span>
          <span :for={label <- @conversation.github_labels} class="spLabel">{label}</span>
        </div>

        <div class="spLayout">
          <div class="spMain">
            <section class="card" aria-label={dgettext("support", "Messages")}>
              <ol class="spThread" id="support-thread" phx-hook="SupportThread" data-count={@count}>
                <.message
                  :for={entry <- @data.messages}
                  entry={entry}
                  locale={@locale}
                  translation={@translations[entry.message.id]}
                  can_translate={@can_write and @ai == :ok}
                  translating={@busy != nil}
                />
              </ol>
            </section>

            <section :if={@can_write} class="card spComposerCard" aria-label={dgettext("support", "Reply")}>
              <form id="support-composer" phx-change="validate" phx-submit="send" class="stack">
                <label class="admField">
                  <span class="admLabel">
                    {if @internal, do: dgettext("support", "Internal note"), else: dgettext("support", "Reply to the user")}
                    <span :if={@github? and !@internal} class="spPublic" id="github-public">
                      {dgettext("support", "Public on GitHub")}
                    </span>
                  </span>
                  <textarea
                    name="body"
                    id="support-body"
                    rows="6"
                    maxlength="8000"
                    phx-debounce="300"
                    placeholder={dgettext("support", "Write a message …")}
                    disabled={@github_lock != nil and !@internal}
                  >{@body}</textarea>
                </label>

                <div :if={@github_lock != nil and !@internal} class="notice warn" id="github-lock" role="status">
                  <%= if @github_lock == :not_connected do %>
                    <p>
                      {dgettext(
                        "support",
                        "Replies to GitHub issues appear under your own GitHub name. Connect your GitHub account to answer; internal notes work without it."
                      )}
                    </p>
                    <a
                      class="button sm"
                      href={"/api/github-app/oauth/start?" <> URI.encode_query(%{"return_to" => "/support/#{@id}"})}
                    >
                      {dgettext("support", "Connect with GitHub")}
                    </a>
                  <% else %>
                    <p>
                      {dgettext(
                        "support",
                        "The repository is no longer connected to the inbox. The conversation can only be read; internal notes still work."
                      )}
                    </p>
                  <% end %>
                </div>

                <div class="spHelpers" role="group" aria-label={dgettext("support", "Reply helpers")}>
                  <div :if={@templates != []} class="spHelper">
                    <select name="template_id" aria-label={dgettext("support", "Template")}>
                      <option value="">{dgettext("support", "Choose a template …")}</option>
                      <option :for={t <- @templates} value={t.id} selected={t.id == @template_id}>{t.name}</option>
                    </select>
                    <button type="button" class="button secondary sm" phx-click="insert_template">
                      {dgettext("support", "Insert template")}
                    </button>
                  </div>
                  <div class="spHelper">
                    <input
                      type="text"
                      name="instruction"
                      value={@instruction}
                      maxlength="300"
                      phx-debounce="300"
                      placeholder={dgettext("support", "Hint for the draft (optional)")}
                      aria-label={dgettext("support", "Hint for the draft (optional)")}
                      disabled={@ai != :ok}
                    />
                    <button
                      type="button"
                      class="button secondary sm"
                      phx-click="ai_draft"
                      disabled={@ai != :ok or @busy != nil}
                      aria-describedby={if @ai != :ok, do: "ai-reason"}
                    >
                      {if @busy == :draft, do: dgettext("support", "Writing draft …"), else: dgettext("support", "AI draft")}
                    </button>
                    <button
                      type="button"
                      class="button secondary sm"
                      phx-click="translate_draft"
                      disabled={@ai != :ok or @busy != nil or String.trim(@body) == ""}
                    >
                      {dgettext("support", "Translate into the language of the user")}
                    </button>
                  </div>
                  <p :if={@ai != :ok} id="ai-reason" class="muted spAiReason">
                    {ai_reason(elem(@ai, 1))}
                  </p>
                </div>

                <div :if={!@internal and !@github?} class="spUploads">
                  <label class="admField">
                    <span class="admLabel">{dgettext("support", "Images")}</span>
                    <.live_file_input upload={@uploads.images} />
                    <small class="fieldHint admHint">{dgettext("support", "JPEG or PNG, up to 5 images of 8 MB.")}</small>
                  </label>
                  <ul :if={@uploads.images.entries != []} class="spUploadList">
                    <li :for={entry <- @uploads.images.entries}>
                      <span>{entry.client_name}</span>
                      <button
                        type="button"
                        class="button ghost sm"
                        phx-click="cancel_upload"
                        phx-value-ref={entry.ref}
                        aria-label={dgettext("support", "Remove %{name}", name: entry.client_name)}
                      >
                        {dgettext("support", "Remove")}
                      </button>
                      <small :for={err <- upload_errors(@uploads.images, entry)} class="fieldError admError">
                        {upload_error(err)}
                      </small>
                    </li>
                  </ul>
                  <small :for={err <- upload_errors(@uploads.images)} class="fieldError admError">
                    {upload_error(err)}
                  </small>
                </div>

                <div class="spSend">
                  <input type="hidden" name="internal" value="false" />
                  <label class="admCheck">
                    <input type="checkbox" name="internal" value="true" checked={@internal} />
                    <span>
                      <span class="admCheckLabel">{dgettext("support", "Internal note (the user does not see it)")}</span>
                    </span>
                  </label>
                  <input type="hidden" name="status" value="waiting_for_user" />
                  <label :if={!@internal} class="admCheck">
                    <input type="checkbox" name="status" value="resolved" checked={@close} />
                    <span>
                      <span class="admCheckLabel">{dgettext("support", "Mark as resolved")}</span>
                    </span>
                  </label>
                  <button
                    type="submit"
                    class="button primary"
                    id="support-send"
                    disabled={@github_lock != nil and !@internal}
                  >
                    {if @internal, do: dgettext("support", "Save note"), else: dgettext("support", "Send reply")}
                  </button>
                </div>
              </form>
            </section>
            <p :if={!@can_write} class="notice info">
              {dgettext("support", "You can read this conversation. Replying needs the editor role.")}
            </p>
          </div>

          <aside class="spSide" aria-label={dgettext("support", "Details")}>
            <section class="card spSideCard">
              <h2 class="spSideTitle">{dgettext("support", "Details")}</h2>
              <dl class="spFacts">
                <div>
                  <dt>{dgettext("support", "App")}</dt>
                  <dd>{@data.app_name}</dd>
                </div>
                <div>
                  <dt>{dgettext("support", "Started")}</dt>
                  <dd>{Format.date_time(@conversation.created_at, @locale)}</dd>
                </div>
                <div>
                  <dt>{dgettext("support", "Assigned to")}</dt>
                  <dd>{@data.assignee || dgettext("support", "Nobody")}</dd>
                </div>
                <div :if={@github?}>
                  <dt>{dgettext("support", "Channel")}</dt>
                  <dd>
                    <a href={issue_url(@conversation)} target="_blank" rel="noopener noreferrer">
                      {issue_ref(@conversation)}
                    </a>
                  </dd>
                </div>
              </dl>

              <form
                :if={@can_write and (!@github? or @github_lock == nil)}
                id="status-form"
                phx-change="set_status"
                class="stack tight"
              >
                <label class="admField">
                  <span class="admLabel">{dgettext("support", "Status")}</span>
                  <select name="status">
                    <option :for={s <- Inbox.statuses()} value={s} selected={s == @conversation.status}>
                      {status_label(s)}
                    </option>
                  </select>
                </label>
              </form>

              <form :if={@can_write} id="assign-form" phx-change="assign" class="stack tight">
                <label class="admField">
                  <span class="admLabel">{dgettext("support", "Assignee")}</span>
                  <select name="assignee">
                    <option value="">{dgettext("support", "Nobody")}</option>
                    <option :for={u <- @assignable} value={u.id} selected={u.id == @conversation.assignee_id}>
                      {u.display_name || u.username}
                    </option>
                  </select>
                </label>
              </form>
            </section>

            <section class="card spSideCard" id="known-issue">
              <h2 class="spSideTitle">{dgettext("support", "Known issue")}</h2>
              <%= if @conversation.known_issue_id do %>
                <p>
                  {Enum.find_value(
                    @issues,
                    dgettext("support", "A known issue"),
                    &(&1.id == @conversation.known_issue_id && &1.title)
                  )}
                </p>
                <p class="muted">
                  {if @conversation.close_message_on_resolve,
                    do: dgettext("support", "The user gets a closing message when it is fixed."),
                    else: dgettext("support", "No closing message.")}
                </p>
                <button :if={@can_write} type="button" class="button ghost sm" phx-click="unlink_issue">
                  {dgettext("support", "Remove link")}
                </button>
              <% else %>
                <p :if={@issues == []} class="muted">{dgettext("support", "This app has no known issues.")}</p>
                <form :if={@can_write and @issues != []} id="issue-form" phx-submit="link_issue" class="stack tight">
                  <select name="known_issue_id" aria-label={dgettext("support", "Known issue")}>
                    <option value="">{dgettext("support", "Choose a known issue …")}</option>
                    <option :for={i <- @issues} value={i.id}>{i.title}</option>
                  </select>
                  <label class="admCheck">
                    <input type="checkbox" name="auto_reply" value="true" />
                    <span class="admCheckLabel">{dgettext("support", "Send its public text as an automatic reply")}</span>
                  </label>
                  <label class="admCheck">
                    <input type="checkbox" name="close_message" value="true" checked />
                    <span class="admCheckLabel">{dgettext("support", "Send a closing message when it is fixed")}</span>
                  </label>
                  <button type="submit" class="button secondary sm">{dgettext("support", "Link")}</button>
                </form>
              <% end %>
            </section>

            <.diagnostics
              :if={!@github?}
              message={@diagnostic_message}
              installation={@installation}
              app_id={@conversation.app_id}
              locale={@locale}
            />

            <section :if={@is_admin} class="card spSideCard spDanger">
              <h2 class="spSideTitle">{dgettext("support", "Administration")}</h2>
              <button
                :if={!@github?}
                type="button"
                class="button danger sm"
                phx-click="block"
                data-confirm={
                  dgettext(
                    "support",
                    "Block this installation? New messages are accepted but nobody sees them, and its existing conversations are hidden."
                  )
                }
              >
                {dgettext("support", "Block installation")}
              </button>
              <button
                type="button"
                class="button danger sm"
                phx-click="delete"
                data-confirm={dgettext("support", "Delete this conversation with all messages and images for good?")}
              >
                {dgettext("support", "Delete conversation")}
              </button>
            </section>
          </aside>
        </div>
      </div>
    </Layouts.app>
    """
  end

  defp upload_error(:too_large), do: dgettext("support", "The image is larger than 8 MB.")
  defp upload_error(:too_many_files), do: dgettext("support", "A message can contain at most 5 images.")
  defp upload_error(:not_accepted), do: dgettext("support", "Only JPEG and PNG images are accepted.")
  defp upload_error(_), do: dgettext("support", "The image could not be uploaded.")
end
