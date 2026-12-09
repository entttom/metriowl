defmodule MetriOwl.Support.AppConversations do
  @moduledoc """
  Conversations of an installation, seen from the app (`/api/v0/support/*`, after `MetriOwlWeb.Support.AppAuth`
  verified the app key and the installation secret). Everything runs as the system actor and is confined to the
  installation (`installation_ref`) and its app: other conversations are `:not_found`, never 403.

  Functions return `{:ok, status, json}` (the HTTP status is 201 for new content, 200 otherwise) or
  `{:error, code}` / `{:error, :rate_limited, retry_after_seconds}`; codes are those of `MetriOwl.Support.AppErrors`.

  * **Content:** `body` (at most #{8000} characters), optional `subject` (at most #{200}), `category`, images (at most
    #{5}, JPEG/PNG only, cleaned by `MetriOwl.Support.Images`, stored by `MetriOwl.Support.Storage`), diagnostics
    (`MetriOwl.Support.Diagnostics`). Messages are never changed after sending. `Idempotency-Key`: a repeated create or
    send with the same key returns the stored object (status 200) and creates nothing.
  * **Status:** a message of the user opens a `waiting_for_user` or `resolved` conversation again (`open`).
  * **Shadow-ban:** a blocked installation gets exactly the same answers, but conversation, message and attachments
    are stored with `hidden: true` (see `MetriOwl.Support.Preparations.ExcludeHidden`); it reads its own hidden content.
    The team notification, the feedback hub entry and the live update (`MetriOwl.Support.Events`) sit behind
    `visible?/1` and are never created for hidden content.
  * **Rate limits:** `MetriOwl.Support.RateLimit` (conversations, messages, attachments per installation).
  """

  require Ash.Query

  alias MetriOwl.{Repo, Tenancy}

  alias MetriOwl.Support.{
    Attachment,
    Conversation,
    Diagnostics,
    Events,
    Images,
    Installations,
    Message,
    RateLimit,
    Storage
  }

  @max_body 8000
  @max_subject 200
  @preview 140
  @list_limit 50

  @type ctx :: %{tenant_id: String.t(), installation: struct()}

  # ------------------------------------------------------------------------------------------------ create

  @doc """
  Creates a conversation with its first message. `params`: `category`, `subject`, `body`, `session_id`,
  `diagnostics_consent`, `app_state`, `app_version`; `uploads`: files (`%{path: ...}` or `%Plug.Upload{}`);
  `opts[:idempotency_key]`.
  """
  def create(ctx, params, uploads, opts \\ []) do
    key = idempotency_key(opts[:idempotency_key])

    with {:ok, category} <- category(params["category"]),
         {:ok, subject} <- subject(params["subject"]),
         {:ok, body} <- body(params["body"]) do
      case key && existing_conversation(ctx, key) do
        %Conversation{} = conversation -> {:ok, 200, conversation_json(ctx, conversation, :full)}
        _ -> create_new(ctx, %{category: category, subject: subject, body: body, key: key}, params, uploads)
      end
    end
  end

  defp create_new(ctx, attrs, params, uploads) do
    with :ok <- rate(:conversations, ctx),
         {:ok, images} <- load_images(ctx, uploads),
         :ok <- require_content(attrs.body, images),
         {:ok, stored} <- write_images(ctx, images) do
      {diagnostics, app_state} = Diagnostics.build(ctx.tenant_id, ctx.installation, params)
      content = %{body: attrs.body, diagnostics: diagnostics, app_state: app_state, stored: stored}

      persist(ctx, stored, fn ->
        lock(ctx, attrs.key || "")

        case attrs.key && existing_conversation(ctx, attrs.key) do
          %Conversation{} = conversation ->
            delete_stored(ctx, stored)
            {200, conversation, nil}

          _ ->
            conversation = insert_conversation(ctx, attrs)
            message = insert_message(ctx, conversation, content, nil)
            {201, conversation, message}
        end
      end)
      |> reply(ctx)
    end
  end

  # Team notification, feedback hub entry and live update only after the commit (and only for visible content).
  defp reply({:ok, {status, conversation, message}}, ctx) do
    if status == 201, do: Events.conversation_created(ctx.tenant_id, conversation, message)
    {:ok, status, conversation_json(ctx, conversation, :full)}
  end

  defp reply({:error, _} = error, _ctx), do: error

  # ------------------------------------------------------------------------------------------------ messages

  @doc "Sends a message into a conversation of the installation (same parameters as `create/4`, without category)."
  def send_message(ctx, id, params, uploads, opts \\ []) do
    key = idempotency_key(opts[:idempotency_key])

    with {:ok, body} <- body(params["body"]),
         %Conversation{} = conversation <- find(ctx, id) || {:error, :not_found} do
      case key && existing_message(ctx, conversation, key) do
        %Message{} = message -> {:ok, 200, message_json(ctx, conversation, message)}
        _ -> send_new(ctx, conversation, %{body: body, key: key}, params, uploads)
      end
    end
  end

  defp send_new(ctx, conversation, attrs, params, uploads) do
    with :ok <- rate(:messages, ctx),
         {:ok, images} <- load_images(ctx, uploads),
         :ok <- require_content(attrs.body, images),
         {:ok, stored} <- write_images(ctx, images) do
      {diagnostics, app_state} = Diagnostics.build(ctx.tenant_id, ctx.installation, params)
      content = %{body: attrs.body, diagnostics: diagnostics, app_state: app_state, stored: stored}

      persist(ctx, stored, fn ->
        lock(ctx, "#{conversation.id}:#{attrs.key}")

        case attrs.key && existing_message(ctx, conversation, attrs.key) do
          %Message{} = message ->
            delete_stored(ctx, stored)
            {200, conversation, message}

          _ ->
            message = insert_message(ctx, conversation, content, attrs.key)
            {201, reopen(ctx, conversation, message), message}
        end
      end)
      |> case do
        {:ok, {status, conversation, message}} ->
          if status == 201, do: Events.message_received(ctx.tenant_id, conversation, message)
          {:ok, status, message_json(ctx, conversation, message)}

        {:error, _} = error ->
          error
      end
    end
  end

  # A message of the user opens a waiting or resolved conversation again and counts as "has seen everything".
  defp reopen(ctx, conversation, message) do
    status = if conversation.status in ["waiting_for_user", "resolved"], do: "open", else: conversation.status

    update_in_transaction!(
      conversation,
      %{status: status, last_message_at: message.created_at, user_read_at: message.created_at},
      ctx
    )
  end

  # ------------------------------------------------------------------------------------------------ read side

  @doc "The installation's conversations, newest activity first (at most #{@list_limit})."
  def list(ctx) do
    conversations =
      Conversation
      |> Ash.Query.for_read(:read, %{include_hidden: true}, system(ctx))
      |> Ash.Query.filter(installation_ref == ^ctx.installation.id and app_id == ^ctx.installation.app_id)
      |> Ash.Query.sort(last_message_at: :desc)
      |> Ash.Query.limit(@list_limit)
      |> Ash.read!()

    ids = Enum.map(conversations, & &1.id)
    previews = ids |> latest_messages(ctx) |> Map.new(&{&1.conversation_id, &1})
    team = ids |> team_messages(ctx) |> Enum.group_by(& &1.conversation_id)

    {:ok, 200,
     %{
       conversations:
         Enum.map(conversations, fn conversation ->
           conversation
           |> summary(unread(conversation, Map.get(team, conversation.id, [])))
           |> Map.put(:preview, preview(previews[conversation.id]))
         end)
     }}
  end

  @doc "One conversation with its messages (internal notes are never delivered)."
  def get(ctx, id) do
    case find(ctx, id) do
      %Conversation{} = conversation -> {:ok, 200, conversation_json(ctx, conversation, :full)}
      nil -> {:error, :not_found}
    end
  end

  @doc "The user has read the team's replies of the conversation."
  def mark_read(ctx, id) do
    with %Conversation{} = conversation <- find(ctx, id) || {:error, :not_found} do
      conversation
      |> Ash.Changeset.for_update(:update, %{user_read_at: DateTime.utc_now()}, system(ctx))
      |> Ash.update!()

      {:ok, 200, %{id: conversation.id, unread: 0}}
    end
  end

  @doc "Rating of a resolved conversation (`helpful` or `not_helpful`), once."
  def rate(ctx, id, rating) do
    with {:ok, rating} <- rating(rating),
         %Conversation{} = conversation <- find(ctx, id) || {:error, :not_found},
         :ok <- ratable(conversation) do
      conversation = conversation |> Ash.Changeset.for_update(:update, %{rating: rating}, system(ctx)) |> Ash.update!()
      {:ok, 200, %{id: conversation.id, rating: conversation.rating}}
    end
  end

  defp ratable(%Conversation{status: status}) when status != "resolved", do: {:error, :rating_not_allowed}
  defp ratable(%Conversation{rating: rating}) when not is_nil(rating), do: {:error, :already_rated}
  defp ratable(_conversation), do: :ok

  @doc "The conversation of the installation, or nil (also for another installation's or another app's conversation)."
  def find(ctx, id) when is_binary(id) do
    Conversation
    |> Ash.Query.for_read(:read, %{include_hidden: true}, system(ctx))
    |> Ash.Query.filter(id == ^id and installation_ref == ^ctx.installation.id and app_id == ^ctx.installation.app_id)
    |> Ash.read_one!()
  end

  def find(_ctx, _id), do: nil

  @doc """
  An attachment of the installation for delivery: `{:ok, attachment, data}` or `{:error, :not_found}`. Only
  attachments of non-internal messages of the installation's own conversations (hidden ones included, so a blocked
  user still sees its own images) whose stored path stays inside the support directory (`MetriOwl.Support.Storage`).
  """
  def attachment(ctx, id) when is_binary(id) do
    with %Attachment{} = attachment <- read_attachment(ctx, id),
         %Message{internal: false} = message <- read_message(ctx, attachment.message_id),
         %Conversation{} <- find(ctx, message.conversation_id),
         {:ok, data} <- Storage.read(ctx.tenant_id, attachment.path) do
      {:ok, attachment, data}
    else
      _ -> {:error, :not_found}
    end
  end

  def attachment(_ctx, _id), do: {:error, :not_found}

  defp read_attachment(ctx, id) do
    app_id = ctx.installation.app_id

    Attachment
    |> Ash.Query.for_read(:read, %{include_hidden: true}, system(ctx))
    |> Ash.Query.filter(id == ^id and app_id == ^app_id)
    |> Ash.read_one!()
  end

  defp read_message(ctx, id) do
    Message
    |> Ash.Query.for_read(:read, %{include_hidden: true}, system(ctx))
    |> Ash.Query.filter(id == ^id)
    |> Ash.read_one!()
  end

  @doc "False for content of a blocked installation: no notification, feedback hub entry or counter may be created."
  def visible?(%{hidden: hidden}), do: not hidden

  # ------------------------------------------------------------------------------------------------ validation

  defp category(value) when is_binary(value) do
    if value in MetriOwl.Support.AppErrors.categories(), do: {:ok, value}, else: {:error, :invalid_category}
  end

  defp category(_), do: {:error, :invalid_category}

  defp subject(value) when is_binary(value) do
    value = clean(value)

    cond do
      String.length(value) > @max_subject -> {:error, :subject_too_long}
      value == "" -> {:ok, nil}
      true -> {:ok, value}
    end
  end

  defp subject(_), do: {:ok, nil}

  defp body(value) when is_binary(value) do
    value = clean(value)
    if String.length(value) > @max_body, do: {:error, :message_too_long}, else: {:ok, value}
  end

  defp body(_), do: {:ok, ""}

  defp rating(value) when value in ["helpful", "not_helpful"], do: {:ok, value}
  defp rating(_), do: {:error, :invalid_rating}

  defp require_content("", []), do: {:error, :message_required}
  defp require_content(_body, _images), do: :ok

  # NUL bytes cannot be stored; the text is otherwise kept as sent (trimmed).
  defp clean(text), do: text |> String.replace(<<0>>, "") |> String.trim()

  defp idempotency_key(key) when is_binary(key) do
    case key |> String.trim() |> String.slice(0, 120) do
      "" -> nil
      key -> key
    end
  end

  defp idempotency_key(_), do: nil

  defp rate(bucket, ctx) do
    case RateLimit.check(bucket, ctx.installation.id) do
      :ok -> :ok
      {:error, retry_after} -> {:error, :rate_limited, retry_after}
    end
  end

  # ------------------------------------------------------------------------------------------------ images

  defp load_images(_ctx, []), do: {:ok, []}

  defp load_images(ctx, uploads) do
    with :ok <- if(length(uploads) > RateLimit.max_images(), do: {:error, :too_many_attachments}, else: :ok),
         {:ok, images} <- read_images(uploads),
         :ok <- rate_attachments(ctx, length(images)) do
      {:ok, images}
    end
  end

  defp read_images(uploads) do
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

  defp read_image(upload) do
    path = upload_path(upload)

    with {:ok, %File.Stat{size: size, type: :regular}} <- File.stat(path),
         true <- size <= RateLimit.max_image_bytes() || {:error, :attachment_too_large},
         {:ok, data} <- :file.read_file(path) do
      case Images.sanitize(data) do
        {:ok, image} -> {:ok, image}
        {:error, _} -> {:error, :invalid_attachment}
      end
    else
      {:error, :attachment_too_large} -> {:error, :attachment_too_large}
      _ -> {:error, :invalid_attachment}
    end
  end

  defp upload_path(%{path: path}) when is_binary(path), do: path
  defp upload_path(_), do: ""

  defp rate_attachments(_ctx, 0), do: :ok

  defp rate_attachments(ctx, count) do
    case RateLimit.check(:attachments, ctx.installation.id, count) do
      :ok -> :ok
      {:error, retry_after} -> {:error, :rate_limited, retry_after}
    end
  end

  # Files are written before the database transaction and removed when it fails.
  defp write_images(_ctx, []), do: {:ok, []}

  defp write_images(ctx, images) do
    app_id = ctx.installation.app_id

    Enum.reduce_while(images, {:ok, []}, fn image, {:ok, acc} ->
      relative = "support/#{app_id}/#{Ash.UUID.generate()}.#{image.extension}"

      case Storage.write(ctx.tenant_id, relative, image.data) do
        :ok ->
          {:cont, {:ok, [Map.put(image, :path, relative) | acc]}}

        :error ->
          delete_stored(ctx, acc)
          {:halt, {:error, :internal_error}}
      end
    end)
    |> case do
      {:ok, stored} -> {:ok, Enum.reverse(stored)}
      error -> error
    end
  end

  defp delete_stored(ctx, stored), do: Storage.delete_files(ctx.tenant_id, Enum.map(stored, & &1.path))

  # ------------------------------------------------------------------------------------------------ persistence

  defp persist(ctx, stored, fun) do
    case Repo.transaction(fun) do
      {:ok, result} ->
        {:ok, result}

      {:error, _reason} ->
        delete_stored(ctx, stored)
        {:error, :internal_error}
    end
  rescue
    exception ->
      delete_stored(ctx, stored)
      reraise exception, __STACKTRACE__
  end

  # Serialises concurrent requests with the same idempotency key (unique violations would poison the transaction).
  defp lock(ctx, key) do
    Repo.query!("SELECT pg_advisory_xact_lock(hashtext($1))", ["support:#{ctx.installation.id}:#{key}"])
  end

  defp insert_conversation(ctx, attrs) do
    create_in_transaction!(
      Conversation,
      %{
        app_id: ctx.installation.app_id,
        installation_ref: ctx.installation.id,
        category: attrs.category,
        subject: attrs.subject,
        hidden: Installations.blocked?(ctx.installation),
        idempotency_key: attrs.key,
        last_message_at: DateTime.utc_now()
      },
      ctx
    )
  end

  defp insert_message(ctx, conversation, content, key) do
    hidden = conversation.hidden or Installations.blocked?(ctx.installation)

    message =
      create_in_transaction!(
        Message,
        %{
          app_id: conversation.app_id,
          conversation_id: conversation.id,
          author_kind: "user",
          body: content.body,
          hidden: hidden,
          idempotency_key: key,
          diagnostics: content.diagnostics,
          app_state: content.app_state
        },
        ctx
      )

    for image <- content.stored do
      create_in_transaction!(
        Attachment,
        %{
          app_id: conversation.app_id,
          message_id: message.id,
          path: image.path,
          content_type: image.content_type,
          bytes: byte_size(image.data),
          width: image.width,
          height: image.height,
          hidden: hidden
        },
        ctx
      )
    end

    message
  end

  defp existing_conversation(ctx, key) do
    Conversation
    |> Ash.Query.for_read(:read, %{include_hidden: true}, system(ctx))
    |> Ash.Query.filter(installation_ref == ^ctx.installation.id and idempotency_key == ^key)
    |> Ash.read_one!()
  end

  defp existing_message(ctx, conversation, key) do
    Message
    |> Ash.Query.for_read(:read, %{include_hidden: true}, system(ctx))
    |> Ash.Query.filter(conversation_id == ^conversation.id and idempotency_key == ^key)
    |> Ash.read_one!()
  end

  defp system(ctx), do: Tenancy.system_opts(ctx.tenant_id)

  # Inside the transaction no notification can be sent half-way; there are no notifiers to inform afterwards.
  defp create_in_transaction!(resource, attrs, ctx) do
    {record, _notifications} =
      Ash.create!(resource, attrs, Tenancy.system_opts(ctx.tenant_id, return_notifications?: true))

    record
  end

  defp update_in_transaction!(record, attrs, ctx) do
    {record, _notifications} =
      record
      |> Ash.Changeset.for_update(:update, attrs, system(ctx))
      |> Ash.update!(return_notifications?: true)

    record
  end

  # ------------------------------------------------------------------------------------------------ JSON

  defp conversation_json(ctx, conversation, :full) do
    messages = visible_messages(ctx, conversation.id)
    attachments = attachments_of(ctx, Enum.map(messages, & &1.id))
    team = Enum.filter(messages, &(&1.author_kind != "user"))

    conversation
    |> summary(unread(conversation, team))
    |> Map.put(:messages, Enum.map(messages, &message_map(&1, Map.get(attachments, &1.id, []))))
  end

  defp message_json(ctx, conversation, message) do
    attachments = attachments_of(ctx, [message.id])

    message
    |> message_map(Map.get(attachments, message.id, []))
    |> Map.merge(%{conversation_id: conversation.id, conversation_status: conversation.status})
  end

  defp summary(conversation, unread) do
    %{
      id: conversation.id,
      category: conversation.category,
      subject: conversation.subject,
      status: conversation.status,
      rating: conversation.rating,
      created_at: iso(conversation.created_at),
      last_message_at: iso(conversation.last_message_at),
      unread: unread
    }
  end

  defp message_map(message, attachments) do
    %{
      id: message.id,
      author: message.author_kind,
      body: message.body,
      created_at: iso(message.created_at),
      attachments:
        Enum.map(attachments, fn attachment ->
          %{
            id: attachment.id,
            content_type: attachment.content_type,
            bytes: attachment.bytes,
            width: attachment.width,
            height: attachment.height,
            url: "/api/v0/support/attachments/#{attachment.id}"
          }
        end)
    }
  end

  defp preview(nil), do: ""
  defp preview(%Message{body: body}), do: String.slice(body, 0, @preview)

  defp unread(conversation, team_messages) do
    read_at = conversation.user_read_at

    Enum.count(team_messages, fn message ->
      is_nil(read_at) or DateTime.compare(message.created_at, read_at) == :gt
    end)
  end

  defp visible_messages(ctx, conversation_id) do
    Message
    |> Ash.Query.for_read(:read, %{include_hidden: true}, system(ctx))
    |> Ash.Query.filter(conversation_id == ^conversation_id and internal == false)
    |> Ash.Query.sort(created_at: :asc, id: :asc)
    |> Ash.read!()
  end

  defp latest_messages([], _ctx), do: []

  defp latest_messages(ids, ctx) do
    Message
    |> Ash.Query.for_read(:read, %{include_hidden: true}, system(ctx))
    |> Ash.Query.filter(conversation_id in ^ids and internal == false)
    |> Ash.Query.distinct(:conversation_id)
    |> Ash.Query.distinct_sort(created_at: :desc)
    |> Ash.Query.sort(conversation_id: :asc)
    |> Ash.read!()
  end

  defp team_messages([], _ctx), do: []

  defp team_messages(ids, ctx) do
    Message
    |> Ash.Query.for_read(:read, %{include_hidden: true}, system(ctx))
    |> Ash.Query.filter(conversation_id in ^ids and internal == false and author_kind != "user")
    |> Ash.read!()
  end

  defp attachments_of(_ctx, []), do: %{}

  defp attachments_of(ctx, message_ids) do
    Attachment
    |> Ash.Query.for_read(:read, %{include_hidden: true}, system(ctx))
    |> Ash.Query.filter(message_id in ^message_ids)
    |> Ash.Query.sort(created_at: :asc, id: :asc)
    |> Ash.read!()
    |> Enum.group_by(& &1.message_id)
  end

  defp iso(%DateTime{} = at), do: DateTime.to_iso8601(at)
  defp iso(_), do: nil
end
