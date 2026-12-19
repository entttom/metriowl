defmodule MetriOwl.Support.Events do
  @moduledoc """
  Side effects of conversations, sent after the database commit (never inside a transaction):

  * **Live update** of the team inbox: `Phoenix.PubSub` topic `support:<tenant>:<app>`, message
    `{:support_event, %{type, conversation_id, app_id}}` with `type` one of `:conversation_created`, `:message`,
    `:changed`, `:deleted`. Content of blocked installations is never announced.
  * **Team notification** (`MetriOwl.Notifications.Core.notify_support_message/3`, type `support_message`) for a new
    conversation and for every new message of a user, to the members with access to the app. The body ends with the
    in-app path of the conversation (`MetriOwl.Notifications.SalesLink` carries it to the inbox, e-mail, Telegram and
    push). Group keys `support:conversation:<id>` and `support:message:<id>` make a notification appear once per user.
  * **Refresh signal** for the widgets of the mobile apps (`MetriOwl.Notifications.Signals.touch/3`, topic
    `support`, task 8.3 of `add-mobile-app-foundation`): exactly one per new visible message of a user (a new
    conversation included; reopening by that message is the same event) and one per change of the status by the
    team or the system (`status_changed/3`); nothing when the status stays the same. The module comes from
    `config :metriowl, :signals_module` (default `MetriOwl.Notifications.Signals`), so tests can watch the calls.
  * **Feedback hub entry** (task 6.1): one entry per new, visible conversation in the built-in source `in_app` of the
    app (`MetriOwl.Intelligence.FeedbackHub`), with category, first message and the path of the conversation in the
    metadata; the entry id is kept in `Conversation.feedback_item_id` and removed again by `conversation_deleted/2`.
    A GitHub conversation links the entry of a feedback source that already polls the repository, else it gets one
    in the built-in source `support_github` (`github_conversation_created/4`).

  Everything is guarded by `MetriOwl.Support.AppConversations.visible?/1`: hidden content (shadow-banned
  installations) creates nothing. A failing side effect is logged (without texts) and never fails the request that
  caused it.
  """

  require Logger

  alias MetriOwl.Intelligence.FeedbackHub
  alias MetriOwl.Notifications.{Core, SalesLink}
  alias MetriOwl.Reviews.App
  alias MetriOwl.Support.{AppConversations, Conversation}
  alias MetriOwl.Tenancy

  @quote_chars 200

  # ------------------------------------------------------------------------------------------------ PubSub

  @doc "PubSub topic of the support events of an app."
  def topic(tenant_id, app_id), do: "support:#{tenant_id}:#{app_id}"

  @doc "Subscribes the calling process to the support events of the given apps."
  def subscribe(tenant_id, app_ids) when is_list(app_ids) do
    for app_id <- app_ids, do: Phoenix.PubSub.subscribe(MetriOwl.PubSub, topic(tenant_id, app_id))
    :ok
  end

  @doc "Announces a change of a conversation (team side: status, assignee, reply, deletion)."
  def broadcast(tenant_id, app_id, type, conversation_id) do
    Phoenix.PubSub.broadcast(
      MetriOwl.PubSub,
      topic(tenant_id, app_id),
      {:support_event, %{type: type, conversation_id: conversation_id, app_id: app_id}}
    )
  end

  # ------------------------------------------------------------------------------------------------ app side

  @doc "A new conversation with its first message was created by an installation."
  def conversation_created(tenant_id, %Conversation{} = conversation, message) do
    guarded(fn ->
      if visible?(conversation, message) do
        feedback_entry(tenant_id, conversation, message)
        notify(tenant_id, conversation, message, :conversation)
        broadcast(tenant_id, conversation.app_id, :conversation_created, conversation.id)
        signal(tenant_id, conversation.app_id)
      end
    end)
  end

  @doc "A new message of a user arrived in an existing conversation."
  def message_received(tenant_id, %Conversation{} = conversation, message) do
    guarded(fn ->
      if visible?(conversation, message) do
        notify(tenant_id, conversation, message, :message)
        broadcast(tenant_id, conversation.app_id, :message, conversation.id)
        signal(tenant_id, conversation.app_id)
      end
    end)
  end

  @doc """
  A conversation was created from a GitHub issue (change `add-github-issues-inbox`): links the feedback hub entry of
  the same issue when a feedback source polls the repository, else adds one to the built-in source `support_github`;
  announces it live. `notify: false` (taking over on switching on, or an issue of a team member) sends no
  notification and no refresh signal.
  """
  def github_conversation_created(tenant_id, %Conversation{} = conversation, message, opts \\ []) do
    guarded(fn ->
      github_feedback_entry(tenant_id, conversation, message)

      if Keyword.get(opts, :notify, true) do
        notify(tenant_id, conversation, message, :conversation)
        signal(tenant_id, conversation.app_id)
      end

      broadcast(tenant_id, conversation.app_id, :conversation_created, conversation.id)
    end)
  end

  defp visible?(conversation, message),
    do: AppConversations.visible?(conversation) and AppConversations.visible?(message)

  # ------------------------------------------------------------------------------------------------ team side

  @doc "The team changed a conversation (reply, status, assignee, known issue)."
  def changed(tenant_id, %Conversation{} = conversation) do
    if AppConversations.visible?(conversation), do: broadcast(tenant_id, conversation.app_id, :changed, conversation.id)
    :ok
  end

  @doc """
  The team or the system set the status of a conversation (`before` is the status it had): one refresh signal when
  it changed and the conversation is visible, nothing otherwise.
  """
  def status_changed(tenant_id, before, %Conversation{} = conversation) do
    guarded(fn ->
      if before != conversation.status and AppConversations.visible?(conversation),
        do: signal(tenant_id, conversation.app_id)
    end)
  end

  @doc "A conversation was deleted: removes its feedback hub entry and informs open inboxes."
  def conversation_deleted(tenant_id, %Conversation{} = conversation) do
    guarded(fn ->
      if is_binary(conversation.feedback_item_id),
        do: FeedbackHub.delete_system_feedback(tenant_id, [conversation.feedback_item_id])

      broadcast(tenant_id, conversation.app_id, :deleted, conversation.id)
    end)
  end

  # ------------------------------------------------------------------------------------------------ signals

  defp signal(tenant_id, app_id) do
    module = Application.get_env(:metriowl, :signals_module, MetriOwl.Notifications.Signals)
    module.touch(tenant_id, "support", app_id: app_id)
  end

  # ------------------------------------------------------------------------------------------------ feedback hub

  defp feedback_entry(tenant_id, conversation, message) do
    with {:ok, source_id} <- FeedbackHub.ensure_system_source(tenant_id, conversation.app_id, "in_app"),
         {:ok, item_id} <-
           FeedbackHub.add_system_feedback(tenant_id, source_id, %{
             external_id: conversation.id,
             title: conversation.subject,
             body: if(message.body == "", do: "[image]", else: message.body),
             version: message.diagnostics["app_version"],
             metadata: %{
               "category" => conversation.category,
               "conversation_id" => conversation.id,
               "support_path" => "/support/#{conversation.id}"
             },
             created_at: conversation.created_at
           }) do
      conversation
      |> Ash.Changeset.for_update(:update, %{feedback_item_id: item_id}, Tenancy.system_opts(tenant_id))
      |> Ash.update!()
    end
  end

  defp github_feedback_entry(tenant_id, conversation, message) do
    item_id =
      FeedbackHub.github_issue_item(tenant_id, conversation.github_repo, conversation.github_issue_id) ||
        with {:ok, source_id} <- FeedbackHub.ensure_system_source(tenant_id, conversation.app_id, "support_github"),
             {:ok, id} <-
               FeedbackHub.add_system_feedback(tenant_id, source_id, %{
                 external_id: "github:#{conversation.github_issue_id}",
                 title: conversation.subject,
                 body: if(message.body == "", do: conversation.subject || "", else: message.body),
                 metadata: %{
                   "category" => conversation.category,
                   "conversation_id" => conversation.id,
                   "support_path" => "/support/#{conversation.id}",
                   "url" => "https://github.com/#{conversation.github_repo}/issues/#{conversation.github_issue_number}"
                 },
                 created_at: conversation.created_at
               }) do
          id
        else
          _ -> nil
        end

    if item_id do
      conversation
      |> Ash.Changeset.for_update(:update, %{feedback_item_id: item_id}, Tenancy.system_opts(tenant_id))
      |> Ash.update!()
    end
  end

  # ------------------------------------------------------------------------------------------------ notification

  defp notify(tenant_id, conversation, message, kind) do
    app_name = app_name(tenant_id, conversation.app_id)
    path = "/support/#{conversation.id}"

    {title, group_key} =
      case kind do
        :conversation -> {"Neue Support-Konversation: #{app_name}", "support:conversation:#{conversation.id}"}
        :message -> {"Neue Support-Nachricht: #{app_name}", "support:message:#{message.id}"}
      end

    Core.notify_support_message(tenant_id, conversation.app_id,
      title: title,
      body: SalesLink.append(quoted(conversation, message), path),
      group_key: group_key
    )
  end

  defp quoted(conversation, message) do
    text = if message.body == "", do: "[image]", else: message.body
    text = String.slice(text, 0, @quote_chars)
    if conversation.subject in [nil, ""], do: text, else: conversation.subject <> ": " <> text
  end

  defp app_name(tenant_id, app_id) do
    case Ash.get(App, app_id, Tenancy.system_opts(tenant_id, not_found_error?: false)) do
      {:ok, %App{name: name}} -> name
      _ -> ""
    end
  end

  defp guarded(fun) do
    fun.()
    :ok
  rescue
    exception ->
      Logger.error("[support] side effect failed: #{inspect(exception.__struct__)}")
      :ok
  end
end
