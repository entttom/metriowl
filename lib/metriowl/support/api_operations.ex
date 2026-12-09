defmodule MetriOwl.Support.APIOperations do
  @moduledoc """
  API operations of the support area (REST `/api/v1/support/…` and MCP, see `MetriOwl.Public.Operations`): the team
  side of the in-app support. Announcements, settings and push credentials come from
  `MetriOwl.Support.AnnouncementAPIOperations`.

  The functions call the same domain functions as the LiveViews (`Inbox`, `Team`, `KnownIssues`), so policies, limits,
  push and audit entries (with the token as actor) are the same as in the web.

  | Permission | Operations |
  |---|---|
  | `support:read` | list and read conversations (messages, internal notes, diagnostic context, images), ratings, download an image (REST only) |
  | `support:write` (editor) | reply, internal note, status, assignee, link/unlink a known issue |
  | `support:manage` (admin) | blocked installations, block/unblock, delete a conversation, erase the support data of an installation |

  Replies carry text only: the images of the web composer are uploads, which the JSON API does not offer. The `id`
  of an installation (`installation.id`) is the row id used by `block`, `unblock` and `erase`; `installation.installationId`
  is the id the SDK reports. Blocked content never shows up outside `support_installations_blocked_list`.
  """

  alias MetriOwl.{Actor, UserError}
  alias MetriOwl.Public.Operation
  alias MetriOwl.Support.{APIShapes, Inbox, KnownIssues, Team}

  @read ["support:read"]
  @write ["support:write"]
  @manage ["support:manage"]
  @statuses ~w(open waiting_for_user resolved)

  defp id, do: %{type: "string", description: "Conversation id"}
  defp installation_id, do: %{type: "string", description: "Installation id (`installation.id` of a conversation)"}
  defp app_id, do: %{type: "string", description: "App id"}

  defp read(opts), do: Operation.new(Keyword.merge([permissions: @read], opts))

  defp write(opts) do
    Operation.new(Keyword.merge([permissions: @write, min_role: "editor", read_only?: false], opts))
  end

  defp manage(opts) do
    Operation.new(Keyword.merge([permissions: @manage, min_role: "admin", read_only?: false], opts))
  end

  def operations, do: reads() ++ writes() ++ manages()

  # ------------------------------------------------------------------------------------------------ support:read

  defp reads do
    [
      read(
        name: "support_conversations_list",
        method: :get,
        path: "/v1/support/conversations",
        summary: "List in-app support conversations (newest activity first)",
        description:
          "Conversations of the apps the caller can access, without the content of blocked installations. " <>
            "Filter by app, status, category and platform.",
        paginated?: true,
        input: %{
          type: "object",
          properties: %{
            app_id: app_id(),
            status: %{type: "string", enum: @statuses},
            category: %{type: "string", enum: Inbox.categories()},
            platform: %{type: "string", enum: Inbox.platforms()}
          }
        },
        run: &__MODULE__.conversations_list/2
      ),
      read(
        name: "support_conversation_get",
        method: :get,
        path: "/v1/support/conversations/:id",
        summary: "One conversation with its messages, internal notes, images and diagnostic context",
        description:
          "Messages oldest first. `internal` marks notes of the team (never delivered to the app). `diagnostics` is " <>
            "the snapshot taken with the message (only platform and version without the user's consent); " <>
            "`appStateJson` is the masked app state the app sent with consent, as JSON text. Images are listed with " <>
            "their id; download them with `GET /v1/support/attachments/:id` (REST only).",
        input: %{type: "object", properties: %{id: id()}, required: ["id"]},
        run: &__MODULE__.conversation_get/2
      ),
      read(
        name: "support_ratings_get",
        method: :get,
        path: "/v1/support/ratings",
        summary: "Helpful / not helpful ratings of resolved conversations per app",
        run: &__MODULE__.ratings_get/2
      ),
      read(
        name: "support_attachment_download",
        method: :get,
        path: "/v1/support/attachments/:id",
        summary: "Download an image of a conversation",
        description: "File download (cleaned JPEG or PNG). REST only.",
        response: :file,
        input: %{
          type: "object",
          properties: %{id: %{type: "string", description: "Attachment id"}},
          required: ["id"]
        },
        run: &__MODULE__.attachment_download/2
      )
    ]
  end

  # ------------------------------------------------------------------------------------------------ support:write

  defp writes do
    [
      write(
        name: "support_reply_send",
        method: :post,
        path: "/v1/support/conversations/:id/replies",
        destructive?: true,
        summary: "Reply to a conversation: the user sees the text in the app (and gets a push when set up)",
        description:
          "Sends a reply as the team (status becomes `waiting_for_user`, or `resolved` with `status`). Text only: " <>
            "images are not part of the API. Cannot be taken back.",
        input: %{
          type: "object",
          properties: %{
            id: id(),
            body: %{type: "string", maxLength: 8000, description: "The reply"},
            status: %{type: "string", enum: ["waiting_for_user", "resolved"], description: "Default waiting_for_user"}
          },
          required: ["id", "body"]
        },
        run: &__MODULE__.reply_send/2
      ),
      write(
        name: "support_note_add",
        method: :post,
        path: "/v1/support/conversations/:id/notes",
        summary: "Add an internal note (never delivered to the app)",
        input: %{
          type: "object",
          properties: %{id: id(), body: %{type: "string", maxLength: 8000}},
          required: ["id", "body"]
        },
        run: &__MODULE__.note_add/2
      ),
      write(
        name: "support_conversation_status_set",
        method: :put,
        path: "/v1/support/conversations/:id/status",
        idempotent?: true,
        summary: "Set the status of a conversation (open, waiting_for_user, resolved)",
        input: %{
          type: "object",
          properties: %{id: id(), status: %{type: "string", enum: @statuses}},
          required: ["id", "status"]
        },
        run: &__MODULE__.status_set/2
      ),
      write(
        name: "support_conversation_assign",
        method: :put,
        path: "/v1/support/conversations/:id/assignee",
        idempotent?: true,
        summary: "Assign a conversation to an editor or admin with access to the app (null removes the assignment)",
        input: %{
          type: "object",
          properties: %{id: id(), assignee_id: %{type: ["string", "null"], description: "User id or null"}},
          required: ["id"]
        },
        run: &__MODULE__.assign/2
      ),
      write(
        name: "support_known_issue_link",
        method: :put,
        path: "/v1/support/conversations/:id/known-issue",
        idempotent?: true,
        destructive?: true,
        summary: "Link a conversation to a known issue of the same app",
        description:
          "With `auto_reply` the user gets the public text of the issue as a message (once per issue); with " <>
            "`close_message` the user gets the closing message when the issue is fixed.",
        input: %{
          type: "object",
          properties: %{
            id: id(),
            known_issue_id: %{type: "string"},
            auto_reply: %{type: "boolean"},
            close_message: %{type: "boolean"}
          },
          required: ["id", "known_issue_id"]
        },
        run: &__MODULE__.known_issue_link/2
      ),
      write(
        name: "support_known_issue_unlink",
        method: :delete,
        path: "/v1/support/conversations/:id/known-issue",
        idempotent?: true,
        summary: "Remove the link of a conversation to a known issue",
        input: %{type: "object", properties: %{id: id()}, required: ["id"]},
        run: &__MODULE__.known_issue_unlink/2
      )
    ]
  end

  # ------------------------------------------------------------------------------------------------ support:manage

  defp manages do
    [
      manage(
        name: "support_installations_blocked_list",
        method: :get,
        path: "/v1/support/installations/blocked",
        read_only?: true,
        summary: "List blocked installations with their hidden conversations",
        description:
          "Installations that are blocked or still hold hidden content (shadow ban), most recently blocked first, " <>
            "each with the hidden conversations and their messages. Only this list shows hidden content.",
        paginated?: true,
        run: &__MODULE__.blocked_list/2
      ),
      manage(
        name: "support_installation_block",
        method: :post,
        path: "/v1/support/installations/:id/block",
        destructive?: true,
        idempotent?: true,
        summary: "Block an installation: it keeps writing, but nobody sees its content (shadow ban)",
        description:
          "The existing content of the installation is hidden and its feedback entries are removed; the app " <>
            "gets the same answers as before.",
        input: %{type: "object", properties: %{id: installation_id()}, required: ["id"]},
        run: &__MODULE__.block/2
      ),
      manage(
        name: "support_installation_unblock",
        method: :post,
        path: "/v1/support/installations/:id/unblock",
        idempotent?: true,
        summary: "Unblock an installation and show its conversations again",
        input: %{type: "object", properties: %{id: installation_id()}, required: ["id"]},
        run: &__MODULE__.unblock/2
      ),
      manage(
        name: "support_installation_erase",
        method: :post,
        path: "/v1/support/installations/:id/erase",
        destructive?: true,
        summary: "Erase the support data of an installation for good",
        description:
          "Deletes the registration with its conversations, messages, images, push tokens and announcement " <>
            "receipts. Usage data stays (`usage_installation_erase` removes both). Cannot be undone.",
        input: %{type: "object", properties: %{id: installation_id()}, required: ["id"]},
        run: &__MODULE__.erase/2
      ),
      manage(
        name: "support_conversation_delete",
        method: :delete,
        path: "/v1/support/conversations/:id",
        destructive?: true,
        summary: "Delete a conversation with its messages and images for good",
        input: %{type: "object", properties: %{id: id()}, required: ["id"]},
        run: &__MODULE__.conversation_delete/2
      )
    ]
  end

  # ------------------------------------------------------------------------------------------------ reads

  @doc false
  def conversations_list(%Actor{} = actor, input) do
    filters = %{
      "app" => input["app_id"],
      "status" => input["status"],
      "category" => input["category"],
      "platform" => input["platform"]
    }

    {:ok, actor |> Inbox.list(filters, 500) |> Enum.map(&APIShapes.list_row/1)}
  end

  @doc false
  def conversation_get(%Actor{} = actor, %{"id" => id}) do
    with {:ok, detail} <- Inbox.get(actor, id), do: {:ok, APIShapes.detail(detail)}
  end

  @doc false
  def ratings_get(%Actor{} = actor, _input) do
    names = Map.new(Inbox.apps(actor), &{&1.id, &1.name})

    {:ok,
     for {app_id, counts} <- Inbox.ratings(actor), Map.has_key?(names, app_id) do
       Map.merge(%{app_id: app_id, app_name: names[app_id]}, counts)
     end}
  end

  @doc false
  def attachment_download(%Actor{} = actor, %{"id" => id}) do
    with {:ok, attachment, data} <- Inbox.attachment(actor, id) do
      {type, extension} =
        if attachment.content_type == "image/png", do: {"image/png", "png"}, else: {"image/jpeg", "jpg"}

      {:file, type, "#{attachment.id}.#{extension}", data}
    end
  end

  # ------------------------------------------------------------------------------------------------ writes

  @doc false
  def reply_send(%Actor{} = actor, %{"id" => id} = input) do
    with :ok <- conversation(actor, id),
         {:ok, %{message: message, conversation: conversation}} <-
           Team.reply(actor, id, %{"body" => input["body"], "status" => input["status"]}) do
      {:created, %{message: APIShapes.message(message, []), conversation: APIShapes.conversation(conversation)}}
    end
  end

  @doc false
  def note_add(%Actor{} = actor, %{"id" => id} = input) do
    with :ok <- conversation(actor, id),
         {:ok, %{message: message, conversation: conversation}} <-
           Team.reply(actor, id, %{"body" => input["body"], "internal" => true}) do
      {:created, %{message: APIShapes.message(message, []), conversation: APIShapes.conversation(conversation)}}
    end
  end

  @doc false
  def status_set(%Actor{} = actor, %{"id" => id, "status" => status}) do
    with :ok <- conversation(actor, id),
         {:ok, updated} <- Team.set_status(actor, id, status) do
      {:ok, APIShapes.conversation(updated)}
    end
  end

  @doc false
  def assign(%Actor{} = actor, %{"id" => id} = input) do
    with :ok <- conversation(actor, id),
         {:ok, updated} <- Team.assign(actor, id, input["assignee_id"]) do
      {:ok, APIShapes.conversation(updated)}
    end
  end

  @doc false
  def known_issue_link(%Actor{} = actor, %{"id" => id, "known_issue_id" => issue_id} = input) do
    with :ok <- conversation(actor, id),
         {:ok, %{conversation: updated, replied?: replied?}} <-
           KnownIssues.link(actor, id, issue_id,
             auto_reply: input["auto_reply"] == true,
             close_message: input["close_message"] == true
           ) do
      {:ok, %{conversation: APIShapes.conversation(updated), replied: replied?}}
    end
  end

  @doc false
  def known_issue_unlink(%Actor{} = actor, %{"id" => id}) do
    with :ok <- conversation(actor, id),
         {:ok, updated} <- KnownIssues.unlink(actor, id) do
      {:ok, APIShapes.conversation(updated)}
    end
  end

  # ------------------------------------------------------------------------------------------------ manage

  @doc false
  def blocked_list(%Actor{} = actor, _input), do: {:ok, actor |> Inbox.blocked() |> Enum.map(&APIShapes.blocked/1)}

  @doc false
  def block(%Actor{} = actor, %{"id" => id}) do
    with :ok <- installation(actor, id),
         {:ok, blocked} <- Team.block(actor, id) do
      {:ok, APIShapes.installation(blocked)}
    end
  end

  @doc false
  def unblock(%Actor{} = actor, %{"id" => id}) do
    with :ok <- installation(actor, id),
         {:ok, unblocked} <- Team.unblock(actor, id) do
      {:ok, APIShapes.installation(unblocked)}
    end
  end

  @doc false
  def erase(%Actor{} = actor, %{"id" => id}) do
    with :ok <- installation(actor, id),
         {:ok, counts} <- Team.erase_installation(actor, id) do
      {:ok, %{erased: counts}}
    end
  end

  @doc false
  def conversation_delete(%Actor{} = actor, %{"id" => id}) do
    with :ok <- conversation(actor, id), :ok <- Team.delete_conversation(actor, id), do: {:ok, %{deleted: true}}
  end

  # ------------------------------------------------------------------------------------------------ helpers

  # Unknown, hidden and foreign conversations and installations are 404 (the domain functions say "not found" as a
  # `UserError`, which would be a 422 here).
  defp conversation(actor, id) do
    case Team.fetch(actor, id) do
      {:ok, _} -> :ok
      {:error, %UserError{}} -> {:error, :not_found}
    end
  end

  defp installation(actor, id) do
    case Team.installation(actor, id) do
      {:ok, _} -> :ok
      {:error, %UserError{}} -> {:error, :not_found}
    end
  end
end
