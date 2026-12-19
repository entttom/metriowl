defmodule MetriOwl.Support.Team do
  @moduledoc """
  What the team does with conversations (web inbox; the API of group 9 uses the same functions). Every function takes
  the actor, goes through the Ash policies of the resources (editors reply and change conversations, admins block and
  delete, always limited to apps the actor can access) and answers `{:ok, ...}` or `{:error, %MetriOwl.UserError{}}`.

  * `reply/4` – a reply (status becomes `waiting_for_user`, or `resolved` when chosen) or an internal note (never
    delivered to the app, changes nothing else). Replies may carry up to #{5} JPEG/PNG images (cleaned like the images of
    app users). Timestamps of the conversation (`last_message_at`, `last_team_message_at`) are updated in the same
    transaction, so the app sees the reply with the next `GET /state`.
  * `set_status/3`, `assign/3` – status (`open`, `waiting_for_user`, `resolved`) and assignee (an editor or admin with
    access to the app, or nil).
  * `block/2`, `unblock/2` – shadow-ban of an installation (admins). Blocking hides the existing content of the
    installation too (conversations, messages, attachments) and removes its feedback hub entries; unblocking shows
    that content again (removed feedback hub entries are not recreated).
  * `delete_conversation/2` – deletes a conversation with messages, attachment rows and files, and its feedback hub
    entry (admins).

  GitHub conversations (channel `github`, change `add-github-issues-inbox`): a reply is first a comment on GitHub
  under the member's connected account (`MetriOwl.Settings.GithubUserAuth`), then the message (same upsert as the
  webhook, so its echo never doubles it); no images; with `resolved` the issue is closed afterwards, and when only the
  closing fails the reply stays, the status becomes `waiting_for_user` and the error says the issue stayed open.
  Setting `resolved` or leaving it closes resp. reopens the issue first; `open` ↔ `waiting_for_user` stays local.
  Without a connection, or when the repository is no longer switched on, both are refused. Internal notes never go to
  GitHub.

  Audit events (never message texts): `support.reply_sent`, `support.note_added`, `support.status_changed`,
  `support.assigned`, `support.installation_blocked`, `support.installation_unblocked`, `support.conversation_deleted`;
  linking known issues is in `MetriOwl.Support.KnownIssues`.
  """

  require Ash.Query

  alias MetriOwl.{Actor, Audit, Repo, Tenancy, UserError}
  alias MetriOwl.Insights.SQL
  alias MetriOwl.Settings.GithubUserAuth

  alias MetriOwl.Support.{
    Attachment,
    Conversation,
    Events,
    GitHubChannel,
    GitHubIssues,
    Images,
    Message,
    Push,
    RateLimit,
    Storage,
    SupportInstallation
  }

  @max_body 8000

  # ------------------------------------------------------------------------------------------------ reply

  @doc """
  Replies to a conversation. `params` (string keys): `"body"`, `"internal"` (`true` for a note), `"status"`
  (`waiting_for_user` by default, or `resolved`). `uploads`: `[%{path: tmp_file}]`. Returns
  `{:ok, %{message, conversation}}`.
  """
  @spec reply(Actor.t(), String.t(), map(), list()) :: {:ok, map()} | {:error, UserError.t()}
  def reply(%Actor{} = actor, conversation_id, params, uploads \\ []) do
    internal? = truthy?(params["internal"])
    body = params |> Map.get("body", "") |> to_string() |> String.replace(<<0>>, "") |> String.trim()
    status = if params["status"] == "resolved", do: "resolved", else: "waiting_for_user"

    with {:ok, conversation} <- fetch(actor, conversation_id),
         :ok <- editor(actor),
         :ok <- check_body(body, uploads, internal?) do
      if conversation.channel == "github" and not internal? do
        github_reply(actor, conversation, body, status, uploads)
      else
        with {:ok, images} <- load_images(uploads),
             do: persist_reply(actor, conversation, %{body: body, internal: internal?, status: status}, images)
      end
    end
  end

  # ------------------------------------------------------------------------------------------------ GitHub

  defp github_reply(_actor, _conversation, _body, _status, [_ | _]),
    do:
      {:error,
       UserError.new(
         "Antworten auf GitHub können keine Bilder enthalten.",
         "Replies on GitHub cannot contain images."
       )}

  defp github_reply(actor, conversation, body, status, []) do
    tenant_id = actor.tenant_id

    with {:ok, row} <- github_writable(tenant_id, conversation),
         {:ok, token} <- github_token(actor),
         {:ok, raw} <-
           GitHubChannel.post_comment(token, conversation.github_repo, conversation.github_issue_number, body),
         {:ok, %Message{} = message} <-
           GitHubChannel.upsert_comment(tenant_id, row, github_issue(conversation), GitHubChannel.comment(raw),
             author_user_id: actor.user_id,
             notify: false
           ) do
      {result, conversation} =
        case status do
          "resolved" -> github_close_after_reply(actor, token, conversation)
          _ -> {:ok, conversation}
        end

      {:ok, updated} =
        conversation
        |> Ash.Changeset.for_update(
          :update,
          github_status_attrs(conversation, status, result),
          Tenancy.system_opts(tenant_id)
        )
        |> Ash.update()

      audit_reply(actor, updated, message, %{internal: false, status: updated.status}, 0)
      MetriOwl.Support.Inbox.mark_read(actor, updated.id)
      Events.changed(tenant_id, updated)
      Events.status_changed(tenant_id, conversation.status, updated)

      case result do
        :ok ->
          {:ok, %{message: message, conversation: updated}}

        {:error, _} ->
          {:error,
           UserError.new(
             "Die Antwort steht auf GitHub, aber das Issue konnte nicht geschlossen werden und bleibt offen.",
             "The reply is on GitHub, but the issue could not be closed and stays open."
           )}
      end
    else
      {:error, %UserError{}} = error -> error
      {:error, error} -> {:error, to_user_error(error)}
      _ -> {:error, generic()}
    end
  end

  defp github_close_after_reply(actor, token, conversation) do
    case GitHubChannel.set_state(token, conversation.github_repo, conversation.github_issue_number, "closed") do
      {:ok, _} ->
        {:ok, refetch(actor.tenant_id, conversation)}

      {:error, error} ->
        {{:error, error}, refetch(actor.tenant_id, conversation)}
    end
  end

  # A reply on a closed issue that does not close it keeps the conversation resolved (the issue stays closed).
  defp github_status_attrs(_conversation, "resolved", :ok), do: %{status: "resolved", github_state: "closed"}
  defp github_status_attrs(_conversation, _status, {:error, _}), do: %{status: "waiting_for_user"}
  defp github_status_attrs(%{github_state: "closed"}, _status, _result), do: %{status: "resolved"}
  defp github_status_attrs(_conversation, _status, _result), do: %{status: "waiting_for_user"}

  defp refetch(tenant_id, conversation),
    do: Ash.get!(Conversation, conversation.id, Tenancy.system_opts(tenant_id, action: :read_any))

  defp github_issue(conversation),
    do: %{
      id: conversation.github_issue_id,
      number: conversation.github_issue_number,
      state: conversation.github_state,
      pull_request?: false
    }

  defp github_writable(tenant_id, conversation) do
    case GitHubIssues.writable(tenant_id, conversation) do
      :ok -> {:ok, GitHubChannel.enabled_repo(tenant_id, conversation.github_repo)}
      {:error, :repo_off} -> {:error, GitHubIssues.repo_off_error()}
    end
  end

  @doc "The GitHub token of the member behind `actor`, or the error that tells them to connect their account."
  def github_token(%Actor{user_id: user_id, tenant_id: tenant_id}) do
    case GithubUserAuth.token(tenant_id, user_id) do
      {:ok, %{token: token}} ->
        {:ok, token}

      {:error, _} ->
        {:error,
         UserError.new(
           "Verbinde zuerst dein GitHub-Konto (Sicherheit → GitHub-Konto), um auf GitHub zu antworten.",
           "Connect your GitHub account first (Security → GitHub account) to answer on GitHub."
         )}
    end
  end

  defp github_set_status(actor, conversation, status) do
    closing? = status == "resolved" and conversation.status != "resolved"
    reopening? = conversation.status == "resolved" and status != "resolved"

    if closing? or reopening? do
      with {:ok, _row} <- github_writable(actor.tenant_id, conversation),
           {:ok, token} <- github_token(actor),
           {:ok, _} <-
             GitHubChannel.set_state(
               token,
               conversation.github_repo,
               conversation.github_issue_number,
               if(closing?, do: "closed", else: "open")
             ) do
        state = if closing?, do: "closed", else: "open"

        conversation
        |> Ash.Changeset.for_update(
          :update,
          %{status: status, github_state: state},
          Tenancy.system_opts(actor.tenant_id)
        )
        |> Ash.update()
        |> mapped()
      end
    else
      team_update(actor, conversation, %{status: status})
    end
  end

  defp check_body(body, uploads, internal?) do
    cond do
      String.length(body) > @max_body ->
        {:error,
         UserError.new(
           "Die Nachricht darf höchstens 8000 Zeichen haben.",
           "The message can have at most 8000 characters."
         )}

      internal? and uploads != [] ->
        {:error,
         UserError.new("Interne Notizen können keine Bilder enthalten.", "Internal notes cannot contain images.")}

      body == "" and uploads == [] ->
        {:error, UserError.new("Bitte einen Text oder ein Bild eingeben.", "Please enter a text or an image.")}

      true ->
        :ok
    end
  end

  defp load_images([]), do: {:ok, []}

  defp load_images(uploads) when length(uploads) > 5,
    do:
      {:error,
       UserError.new("Eine Nachricht kann höchstens 5 Bilder enthalten.", "A message can contain at most 5 images.")}

  defp load_images(uploads) do
    Enum.reduce_while(uploads, {:ok, []}, fn upload, {:ok, acc} ->
      case read_image(upload) do
        {:ok, image} -> {:cont, {:ok, [image | acc]}}
        {:error, _} = error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, images} -> {:ok, Enum.reverse(images)}
      error -> error
    end
  end

  # `%{data: binary}` (already read by the caller, e.g. a LiveView upload whose temp file is gone afterwards) or
  # `%{path: file}`.
  defp read_image(%{data: data}) when is_binary(data) do
    if byte_size(data) > RateLimit.max_image_bytes() do
      {:error, UserError.new("Ein Bild darf höchstens 8 MB groß sein.", "An image can be at most 8 MB.")}
    else
      case Images.sanitize(data) do
        {:ok, image} -> {:ok, image}
        _ -> {:error, invalid_image()}
      end
    end
  end

  defp read_image(%{path: path}) when is_binary(path) do
    with {:ok, %File.Stat{size: size, type: :regular}} <- File.stat(path),
         true <- size <= RateLimit.max_image_bytes() || :too_large,
         {:ok, data} <- :file.read_file(path),
         {:ok, image} <- Images.sanitize(data) do
      {:ok, image}
    else
      :too_large ->
        {:error, UserError.new("Ein Bild darf höchstens 8 MB groß sein.", "An image can be at most 8 MB.")}

      _ ->
        {:error, invalid_image()}
    end
  end

  defp read_image(_), do: {:error, invalid_image()}

  defp invalid_image,
    do:
      UserError.new(
        "Nur gültige JPEG- und PNG-Bilder werden akzeptiert.",
        "Only valid JPEG and PNG images are accepted."
      )

  defp persist_reply(actor, conversation, attrs, images) do
    tenant_id = actor.tenant_id
    opts = Tenancy.opts(actor)

    with {:ok, stored} <- write_images(tenant_id, conversation.app_id, images) do
      result =
        Repo.transaction(fn ->
          with {:ok, message} <-
                 Message
                 |> Ash.Changeset.for_create(
                   :reply,
                   %{
                     conversation_id: conversation.id,
                     app_id: conversation.app_id,
                     body: attrs.body,
                     internal: attrs.internal
                   },
                   opts
                 )
                 |> Ash.create(),
               :ok <- create_attachments(message, stored, opts),
               {:ok, conversation, notifications} <- touch(conversation, message, attrs, tenant_id) do
            %{message: message, conversation: conversation, attachments: length(stored), notifications: notifications}
          else
            {:error, error} -> Repo.rollback(error)
          end
        end)

      case result do
        {:ok, %{message: message, conversation: updated, notifications: notifications} = done} ->
          Ash.Notifier.notify(notifications)
          audit_reply(actor, updated, message, attrs, done.attachments)
          # Whoever answers (or writes a note) has read the conversation.
          MetriOwl.Support.Inbox.mark_read(actor, updated.id)

          unless attrs.internal do
            Events.changed(tenant_id, updated)
            Events.status_changed(tenant_id, conversation.status, updated)
            Push.enqueue_reply(tenant_id, updated, message)
          end

          {:ok, Map.take(done, [:message, :conversation])}

        {:error, error} ->
          Storage.delete_files(tenant_id, Enum.map(stored, & &1.path))
          {:error, to_user_error(error)}
      end
    end
  end

  defp write_images(tenant_id, app_id, images) do
    Enum.reduce_while(images, {:ok, []}, fn image, {:ok, acc} ->
      relative = "support/#{app_id}/#{Ash.UUID.generate()}.#{image.extension}"

      case Storage.write(tenant_id, relative, image.data) do
        :ok ->
          {:cont, {:ok, [Map.put(image, :path, relative) | acc]}}

        :error ->
          Storage.delete_files(tenant_id, Enum.map(acc, & &1.path))

          {:halt,
           {:error, UserError.new("Das Bild konnte nicht gespeichert werden.", "The image could not be stored.")}}
      end
    end)
    |> case do
      {:ok, stored} -> {:ok, Enum.reverse(stored)}
      error -> error
    end
  end

  defp create_attachments(message, stored, opts) do
    Enum.reduce_while(stored, :ok, fn image, :ok ->
      result =
        Attachment
        |> Ash.Changeset.for_create(
          :create,
          %{
            app_id: message.app_id,
            message_id: message.id,
            path: image.path,
            content_type: image.content_type,
            bytes: byte_size(image.data),
            width: image.width,
            height: image.height,
            hidden: false
          },
          opts
        )
        |> Ash.create()

      case result do
        {:ok, _} -> {:cont, :ok}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  # A reply moves the conversation on; an internal note changes nothing.
  defp touch(conversation, _message, %{internal: true}, _tenant_id), do: {:ok, conversation, []}

  defp touch(conversation, message, attrs, tenant_id) do
    conversation
    |> Ash.Changeset.for_update(
      :update,
      %{status: attrs.status, last_message_at: message.created_at, last_team_message_at: message.created_at},
      Tenancy.system_opts(tenant_id)
    )
    |> Ash.update(return_notifications?: true)
    |> case do
      {:ok, updated, notifications} -> {:ok, updated, notifications}
      {:error, error} -> {:error, error}
    end
  end

  defp audit_reply(actor, conversation, message, %{internal: true}, _count) do
    Audit.log(actor.tenant_id, "support.note_added",
      entity_type: "support_conversation",
      entity_id: conversation.id,
      actor: actor,
      detail: %{message_id: message.id, app_id: conversation.app_id}
    )
  end

  defp audit_reply(actor, conversation, message, attrs, count) do
    Audit.log(actor.tenant_id, "support.reply_sent",
      entity_type: "support_conversation",
      entity_id: conversation.id,
      actor: actor,
      detail: %{message_id: message.id, app_id: conversation.app_id, status: attrs.status, attachments: count}
    )
  end

  # ------------------------------------------------------------------------------------------------ status, assignee

  @doc "Sets the status of a conversation."
  @spec set_status(Actor.t(), String.t(), String.t()) :: {:ok, Conversation.t()} | {:error, UserError.t()}
  def set_status(%Actor{} = actor, conversation_id, status) do
    with {:ok, conversation} <- fetch(actor, conversation_id),
         :ok <- editor(actor),
         :ok <- valid_status(status),
         {:ok, updated} <-
           if(conversation.channel == "github",
             do: github_set_status(actor, conversation, status),
             else: team_update(actor, conversation, %{status: status})
           ) do
      if conversation.status != status do
        Audit.log(actor.tenant_id, "support.status_changed",
          entity_type: "support_conversation",
          entity_id: conversation.id,
          actor: actor,
          detail: %{from: conversation.status, to: status, app_id: conversation.app_id}
        )
      end

      Events.changed(actor.tenant_id, updated)
      Events.status_changed(actor.tenant_id, conversation.status, updated)
      {:ok, updated}
    end
  end

  defp valid_status(status) when status in ["open", "waiting_for_user", "resolved"], do: :ok
  defp valid_status(_), do: {:error, UserError.new("Ungültiger Status.", "Invalid status.")}

  @doc "Assigns a conversation to an editor or admin with access to the app, or removes the assignment (`nil`/`\"\"`)."
  @spec assign(Actor.t(), String.t(), String.t() | nil) :: {:ok, Conversation.t()} | {:error, UserError.t()}
  def assign(%Actor{} = actor, conversation_id, user_id) do
    user_id = if user_id in [nil, ""], do: nil, else: user_id

    with {:ok, conversation} <- fetch(actor, conversation_id),
         :ok <- editor(actor),
         :ok <- assignable(actor.tenant_id, conversation.app_id, user_id),
         {:ok, updated} <- team_update(actor, conversation, %{assignee_id: user_id}) do
      Audit.log(actor.tenant_id, "support.assigned",
        entity_type: "support_conversation",
        entity_id: conversation.id,
        actor: actor,
        detail: %{assignee_id: user_id, app_id: conversation.app_id}
      )

      Events.changed(actor.tenant_id, updated)
      {:ok, updated}
    end
  end

  defp assignable(_tenant_id, _app_id, nil), do: :ok

  defp assignable(tenant_id, app_id, user_id) do
    if Enum.any?(MetriOwl.Reviews.Collaboration.assignable_users(tenant_id, app_id), &(&1.id == user_id)),
      do: :ok,
      else:
        {:error,
         UserError.new(
           "Diese Person kann die Konversation nicht übernehmen.",
           "This person cannot take the conversation."
         )}
  end

  @doc false
  def team_update(actor, conversation, attrs) do
    conversation
    |> Ash.Changeset.for_update(:team_update, attrs, Tenancy.opts(actor))
    |> Ash.update()
    |> case do
      {:ok, updated} -> {:ok, updated}
      {:error, error} -> {:error, to_user_error(error)}
    end
  end

  # ------------------------------------------------------------------------------------------------ block

  @doc """
  Blocks the installation of a conversation (admins): new content is accepted but hidden; existing content is hidden
  too and its feedback hub entries are removed. Returns `{:ok, installation}`.
  """
  @spec block(Actor.t(), String.t()) :: {:ok, SupportInstallation.t()} | {:error, UserError.t()}
  def block(%Actor{} = actor, installation_ref) do
    with :ok <- admin(actor),
         {:ok, installation} <- fetch_installation(actor, installation_ref),
         {:ok, blocked} <-
           installation |> Ash.Changeset.for_update(:block, %{}, Tenancy.opts(actor)) |> Ash.update() |> mapped() do
      feedback_ids = hide_content(actor.tenant_id, installation.id)
      MetriOwl.Intelligence.FeedbackHub.delete_system_feedback(actor.tenant_id, feedback_ids)

      Audit.log(actor.tenant_id, "support.installation_blocked",
        entity_type: "support_installation",
        entity_id: installation.id,
        actor: actor,
        detail: %{app_id: installation.app_id}
      )

      broadcast_app(actor.tenant_id, installation.app_id)
      {:ok, blocked}
    end
  end

  @doc """
  Lifts the block of an installation (admins) and shows its conversations again, so the user is not left writing into
  conversations nobody sees. Removed feedback hub entries are not recreated.
  """
  @spec unblock(Actor.t(), String.t()) :: {:ok, SupportInstallation.t()} | {:error, UserError.t()}
  def unblock(%Actor{} = actor, installation_ref) do
    with :ok <- admin(actor),
         {:ok, installation} <- fetch_installation(actor, installation_ref),
         {:ok, unblocked} <-
           installation |> Ash.Changeset.for_update(:unblock, %{}, Tenancy.opts(actor)) |> Ash.update() |> mapped() do
      set_hidden(actor.tenant_id, installation.id, false)
      broadcast_app(actor.tenant_id, installation.app_id)

      Audit.log(actor.tenant_id, "support.installation_unblocked",
        entity_type: "support_installation",
        entity_id: installation.id,
        actor: actor,
        detail: %{app_id: installation.app_id}
      )

      {:ok, unblocked}
    end
  end

  # Hides every conversation, message and attachment of the installation; returns the feedback entries to remove.
  defp hide_content(tenant_id, installation_ref) do
    SQL.run(tenant_id, fn ->
      # Feedback entry ids first (the last statement clears the column), then the flags of everything below.
      feedback =
        Repo.query!(
          "SELECT feedback_item_id AS value FROM support_conversations WHERE installation_ref = $1 AND feedback_item_id IS NOT NULL",
          [installation_ref]
        )
        |> SQL.rows()
        |> Enum.map(& &1["value"])

      Repo.query!("UPDATE support_conversations SET feedback_item_id = NULL WHERE installation_ref = $1", [
        installation_ref
      ])

      feedback
    end)
    |> tap(fn _ -> set_hidden(tenant_id, installation_ref, true) end)
  end

  # Sets the hidden flag of every conversation, message and attachment of the installation.
  defp set_hidden(tenant_id, installation_ref, hidden) do
    SQL.run(tenant_id, fn ->
      Repo.query!(
        "UPDATE support_attachments SET hidden = $2 WHERE message_id IN (SELECT m.id FROM support_messages m JOIN support_conversations c ON c.id = m.conversation_id WHERE c.installation_ref = $1)",
        [installation_ref, hidden]
      )

      Repo.query!(
        "UPDATE support_messages SET hidden = $2 WHERE conversation_id IN (SELECT id FROM support_conversations WHERE installation_ref = $1)",
        [installation_ref, hidden]
      )

      Repo.query!(
        "UPDATE support_conversations SET hidden = $2, updated_at = now() WHERE installation_ref = $1",
        [installation_ref, hidden]
      )
    end)
  end

  defp fetch_installation(actor, ref) when is_binary(ref) do
    case Ash.get(SupportInstallation, ref, Keyword.put(Tenancy.opts(actor), :not_found_error?, false)) do
      {:ok, %SupportInstallation{} = installation} -> {:ok, installation}
      _ -> {:error, not_found()}
    end
  end

  defp fetch_installation(_actor, _ref), do: {:error, not_found()}

  @doc "One installation (by its row id) of an app the actor can access, or `{:error, UserError}`."
  @spec installation(Actor.t(), String.t()) :: {:ok, SupportInstallation.t()} | {:error, UserError.t()}
  def installation(%Actor{} = actor, ref), do: fetch_installation(actor, ref)

  @doc """
  Erases the support data of one installation (admins): the registration with conversations, messages, attachment
  files, push tokens and announcement receipts, and the feedback hub entries of its conversations. The usage data of
  the installation stays (it is erased by `MetriOwl.ProductAnalytics.Privacy.erase_installation/3`, which calls this
  as well). Returns `{:ok, counts}` (see `MetriOwl.Support.Privacy`).
  """
  @spec erase_installation(Actor.t(), String.t()) :: {:ok, map()} | {:error, UserError.t()}
  def erase_installation(%Actor{} = actor, installation_ref) do
    with :ok <- admin(actor),
         {:ok, installation} <- fetch_installation(actor, installation_ref) do
      counts =
        MetriOwl.Support.Privacy.erase_installation(actor.tenant_id, installation.app_id, installation.installation_id)

      Audit.log(actor.tenant_id, "support.installation_erased",
        entity_type: "support_installation",
        entity_id: installation.id,
        actor: actor,
        detail: Map.put(counts, :app_id, installation.app_id)
      )

      broadcast_app(actor.tenant_id, installation.app_id)
      {:ok, counts}
    end
  end

  # ------------------------------------------------------------------------------------------------ delete

  @doc "Deletes a conversation with everything below it, its attachment files and its feedback hub entry (admins)."
  @spec delete_conversation(Actor.t(), String.t()) :: :ok | {:error, UserError.t()}
  def delete_conversation(%Actor{} = actor, conversation_id) do
    with :ok <- admin(actor),
         {:ok, conversation} <- fetch(actor, conversation_id) do
      paths = attachment_paths(actor, conversation)

      case conversation |> Ash.Changeset.for_destroy(:destroy, %{}, Tenancy.opts(actor)) |> Ash.destroy() do
        :ok ->
          Storage.delete_files(actor.tenant_id, paths)
          Events.conversation_deleted(actor.tenant_id, conversation)

          Audit.log(actor.tenant_id, "support.conversation_deleted",
            entity_type: "support_conversation",
            entity_id: conversation.id,
            actor: actor,
            detail: %{app_id: conversation.app_id}
          )

          :ok

        {:error, error} ->
          {:error, to_user_error(error)}
      end
    end
  end

  defp attachment_paths(actor, conversation) do
    ids =
      Message
      |> Ash.Query.filter(conversation_id == ^conversation.id)
      |> Ash.Query.select([:id])
      |> Ash.read!(Tenancy.opts(actor))
      |> Enum.map(& &1.id)

    Attachment
    |> Ash.Query.filter(message_id in ^ids)
    |> Ash.read!(Tenancy.opts(actor))
    |> Enum.map(& &1.path)
  end

  # ------------------------------------------------------------------------------------------------ helpers

  @doc false
  def fetch(%Actor{} = actor, id) when is_binary(id) do
    case Ash.get(Conversation, id, Keyword.put(Tenancy.opts(actor), :not_found_error?, false)) do
      {:ok, %Conversation{} = conversation} -> {:ok, conversation}
      _ -> {:error, not_found()}
    end
  end

  def fetch(_actor, _id), do: {:error, not_found()}

  defp broadcast_app(tenant_id, app_id), do: Events.broadcast(tenant_id, app_id, :changed, nil)

  defp editor(actor) do
    if Actor.editor?(actor),
      do: :ok,
      else: {:error, UserError.new("Dafür ist die Rolle Editor nötig.", "This needs the editor role.")}
  end

  defp admin(actor) do
    if Actor.admin?(actor),
      do: :ok,
      else: {:error, UserError.new("Das dürfen nur Admins.", "Only admins can do this.")}
  end

  defp not_found, do: UserError.new("Konversation nicht gefunden.", "Conversation not found.")

  defp mapped({:ok, value}), do: {:ok, value}
  defp mapped({:error, error}), do: {:error, to_user_error(error)}

  defp truthy?(value), do: value in [true, "true", "1", "on"]

  @doc false
  def to_user_error(%UserError{} = error), do: error

  def to_user_error(%Ash.Error.Forbidden{}),
    do: UserError.new("Dafür fehlt die Berechtigung.", "You are not allowed to do this.")

  def to_user_error(%Ash.Error.Invalid{errors: errors}) do
    if Enum.any?(errors, &match?(%Ash.Error.Forbidden.Policy{}, &1)),
      do: UserError.new("Dafür fehlt die Berechtigung.", "You are not allowed to do this."),
      else: generic()
  end

  def to_user_error(_), do: generic()

  defp generic, do: UserError.new("Das hat nicht geklappt.", "That did not work.")
end
