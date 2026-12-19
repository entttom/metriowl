defmodule MetriOwl.Support.KnownIssues do
  @moduledoc """
  Conversations and known issues (`MetriOwl.Intelligence.ProductIntelligence`, read through its interface
  `known_issue_public_text/3`; internal fields of the issue never reach a user).

  * `link/4` – an editor links a conversation with a known issue of the same app. Options: `:auto_reply` (the user
    gets the public text of the issue as a message of the system, once per issue) and `:close_message` (the user gets
    the closing message when the issue is fixed). `unlink/2` removes the link.
  * `reconcile/1` – the Oban job `MetriOwl.Workers.SupportKnownIssues` (every minute per tenant): for every linked
    conversation with `close_message_on_resolve` whose issue is `fixed` and which has no closing message yet, the
    system sends the closing message (`resolved_text` of the issue, else a standard text in the language of the
    installation) and sets the conversation to `resolved`. Because the job looks at the state of the issues instead of
    waiting for the `known_issue_resolved` event of `ProductIntelligence`, a missed event costs nothing: the next run
    catches up. Exactly one closing message per conversation and issue is guaranteed by the message's idempotency key
    (`known_issue_resolved:<issue id>`, unique per conversation); the auto reply uses `known_issue_linked:<issue id>`.
  * Hidden conversations (blocked installations) get nothing.

  Audit: `support.known_issue_linked`, `support.known_issue_unlinked` (ids only).
  """
  use Gettext, backend: MetriOwlWeb.Gettext

  require Ash.Query
  require Logger

  alias MetriOwl.{Actor, Audit, Tenancy, UserError}
  alias MetriOwl.Intelligence.{KnownIssue, ProductIntelligence}
  alias MetriOwl.Support.{AppConversations, Conversation, Events, GitHubChannel, Message, SupportInstallation, Team}

  # ------------------------------------------------------------------------------------------------ link

  @doc """
  Links a conversation with a known issue. Returns `{:ok, %{conversation, replied?}}`.
  """
  @spec link(Actor.t(), String.t(), String.t(), keyword()) :: {:ok, map()} | {:error, UserError.t()}
  def link(%Actor{} = actor, conversation_id, issue_id, opts \\ []) do
    with {:ok, conversation} <- Team.fetch(actor, conversation_id),
         {:ok, issue} <- ProductIntelligence.known_issue_public_text(actor.tenant_id, issue_id, actor),
         :ok <- same_app(conversation, issue),
         {:ok, updated} <-
           Team.team_update(actor, conversation, %{
             known_issue_id: issue.id,
             close_message_on_resolve: opts[:close_message] == true
           }) do
      replied? = if opts[:auto_reply] == true, do: auto_reply(actor, updated, issue) == :sent, else: false

      Audit.log(actor.tenant_id, "support.known_issue_linked",
        entity_type: "support_conversation",
        entity_id: conversation.id,
        actor: actor,
        detail: %{known_issue_id: issue.id, auto_reply: replied?, close_message: opts[:close_message] == true}
      )

      Events.changed(actor.tenant_id, updated)
      {:ok, %{conversation: updated, replied?: replied?}}
    end
  end

  @doc "Removes the link of a conversation."
  @spec unlink(Actor.t(), String.t()) :: {:ok, Conversation.t()} | {:error, UserError.t()}
  def unlink(%Actor{} = actor, conversation_id) do
    with {:ok, conversation} <- Team.fetch(actor, conversation_id),
         {:ok, updated} <-
           Team.team_update(actor, conversation, %{known_issue_id: nil, close_message_on_resolve: false}) do
      Audit.log(actor.tenant_id, "support.known_issue_unlinked",
        entity_type: "support_conversation",
        entity_id: conversation.id,
        actor: actor,
        detail: %{known_issue_id: conversation.known_issue_id}
      )

      Events.changed(actor.tenant_id, updated)
      {:ok, updated}
    end
  end

  defp same_app(%{app_id: app_id}, %{app_id: app_id}), do: :ok

  defp same_app(_conversation, _issue),
    do:
      {:error,
       UserError.new("Das bekannte Problem gehört zu einer anderen App.", "The known issue belongs to another app.")}

  defp auto_reply(actor, conversation, issue) do
    text = blank_to_nil(issue.public_text)

    post_system_message(actor.tenant_id, conversation, "known_issue_linked:#{issue.id}", :linked, issue, text,
      status: "waiting_for_user"
    )
  end

  # ------------------------------------------------------------------------------------------------ reconcile

  @doc "One pass for a tenant: sends the missing closing messages. Returns `%{closed: n}`."
  @spec reconcile(String.t()) :: %{closed: non_neg_integer()}
  def reconcile(tenant_id) do
    opts = Tenancy.system_opts(tenant_id)

    fixed =
      KnownIssue
      |> Ash.Query.filter(status == "fixed")
      |> Ash.read!(opts)
      |> Map.new(&{&1.id, &1})

    closed =
      case Map.keys(fixed) do
        [] ->
          0

        ids ->
          Conversation
          |> Ash.Query.filter(known_issue_id in ^ids and close_message_on_resolve == true)
          |> Ash.read!(opts)
          |> Enum.count(&close(tenant_id, &1, Map.fetch!(fixed, &1.known_issue_id)))
      end

    %{closed: closed}
  end

  defp close(tenant_id, conversation, issue) do
    public = %{
      id: issue.id,
      title: issue.title,
      fixed_version: issue.fixed_version,
      public_text: issue.public_text,
      resolved_text: issue.resolved_text
    }

    result =
      post_system_message(
        tenant_id,
        conversation,
        "known_issue_resolved:#{issue.id}",
        :resolved,
        public,
        blank_to_nil(issue.resolved_text),
        status: "resolved"
      )

    result == :sent
  rescue
    exception ->
      Logger.error("[support] closing message failed: #{inspect(exception.__struct__)}")
      false
  end

  # ------------------------------------------------------------------------------------------------ system message

  @doc """
  Writes a message of the system into a conversation (author kind `system`) once per `key`, sets the status and the
  timestamps. `:sent` or `:exists` (the key was used before: nothing is written twice).
  """
  def post_system_message(tenant_id, conversation, key, kind, issue, text, opts) do
    system = Tenancy.system_opts(tenant_id)

    exists? =
      Message
      |> Ash.Query.for_read(:read, %{include_hidden: true}, system)
      |> Ash.Query.filter(conversation_id == ^conversation.id and idempotency_key == ^key)
      |> Ash.read_one!()

    cond do
      exists? ->
        :exists

      not AppConversations.visible?(conversation) ->
        :exists

      true ->
        body = text || default_text(kind, issue, locale(tenant_id, conversation))

        with {:ok, external} <- github_post(tenant_id, conversation, body, opts[:status]) do
          write_system_message(tenant_id, conversation, key, body, external, opts)
        end
    end
  end

  # GitHub conversations (change add-github-issues-inbox): the message is a comment of the tenant's GitHub App
  # (installation token); `resolved` closes the issue too. When GitHub refuses or the repository is off, nothing is
  # written, so the next pass tries again.
  defp github_post(tenant_id, %Conversation{channel: "github"} = conversation, body, status) do
    with :ok <- MetriOwl.Support.GitHubIssues.writable(tenant_id, conversation),
         {:ok, token} <- MetriOwl.Settings.GithubApp.installation_token(tenant_id, conversation.github_repo),
         {:ok, %{"id" => id}} <-
           GitHubChannel.post_comment(token, conversation.github_repo, conversation.github_issue_number, body) do
      if status == "resolved" and conversation.github_state != "closed",
        do: GitHubChannel.set_state(token, conversation.github_repo, conversation.github_issue_number, "closed")

      {:ok, %{external_id: "comment:#{id}", external_author: nil}}
    else
      _ -> :exists
    end
  end

  defp github_post(_tenant_id, _conversation, _body, _status), do: {:ok, %{}}

  defp write_system_message(tenant_id, conversation, key, body, external, opts) do
    system = Tenancy.system_opts(tenant_id)

    github_state =
      if conversation.channel == "github" and opts[:status] == "resolved",
        do: %{github_state: "closed"},
        else: %{}

    case Ash.create(
           Message,
           Map.merge(
             %{
               app_id: conversation.app_id,
               conversation_id: conversation.id,
               author_kind: "system",
               body: body,
               idempotency_key: key
             },
             external
           ),
           system
         ) do
      {:ok, message} ->
        conversation
        |> Ash.Changeset.for_update(
          :update,
          Map.merge(
            %{status: opts[:status], last_message_at: message.created_at, last_team_message_at: message.created_at},
            github_state
          ),
          system
        )
        |> Ash.update!()
        |> then(fn updated ->
          Events.changed(tenant_id, updated)
          Events.status_changed(tenant_id, conversation.status, updated)
          MetriOwl.Support.Push.enqueue_reply(tenant_id, updated, message)
        end)

        :sent

      {:error, _} ->
        # Lost a race for the unique key: someone else wrote the message.
        :exists
    end
  end

  # GitHub is public: automatic messages there are English.
  defp locale(_tenant_id, %Conversation{channel: "github"}), do: "en"

  defp locale(tenant_id, conversation) do
    case Ash.get(
           SupportInstallation,
           conversation.installation_ref,
           Tenancy.system_opts(tenant_id, not_found_error?: false)
         ) do
      {:ok, %SupportInstallation{locale: "de" <> _}} -> "de"
      _ -> "en"
    end
  end

  # Standard texts when the issue has no text of its own (title, and the fixed version when known).
  defp default_text(kind, issue, locale) do
    Gettext.with_locale(MetriOwlWeb.Gettext, locale, fn ->
      case {kind, issue.fixed_version in [nil, ""]} do
        {:linked, _} ->
          dgettext(
            "support",
            "We know about this problem (“%{title}”) and are working on a fix. We will write to you here as soon as it is solved.",
            title: issue.title
          )

        {:resolved, true} ->
          dgettext("support", "Good news: the problem “%{title}” is solved. Thank you for your patience.",
            title: issue.title
          )

        {:resolved, false} ->
          dgettext(
            "support",
            "Good news: the problem “%{title}” is solved in version %{version}. Please update the app. Thank you for your patience.",
            title: issue.title,
            version: issue.fixed_version
          )
      end
    end)
  end

  defp blank_to_nil(value) when is_binary(value), do: if(String.trim(value) == "", do: nil, else: String.trim(value))
  defp blank_to_nil(_), do: nil
end
