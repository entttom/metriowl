defmodule MetriOwl.Support.Inbox do
  @moduledoc """
  Reads of the team inbox (LiveViews `/support`, `/support/:id`, `/support/blocked`, and the API). Everything runs
  with the actor's Ash options, so the policies decide: members see the conversations of the apps they can access,
  never hidden content (shadow-banned installations); only tenant admins ask for hidden rows, and only in `blocked/1`.

  Read state: per member in `MetriOwl.Support.ConversationRead`; whether a conversation is unread is the calculation
  `unread` of `MetriOwl.Support.Conversation`, so the web and the API show the same state. Text search needs no
  index (`ILIKE`, like the search of the review work queue; design 12 of `add-mobile-app-foundation`).

  * `list/3` – conversations of the accessible apps, newest activity first. Filters (string keys, all optional):
    `"app"`, `"channel"` (`in_app` or `github`), `"status"`, `"category"`, `"platform"`, `"q"` (text, at least #{2} characters after trimming, else
    ignored; case-insensitive over subject, messages, internal notes and the GitHub author; `12` or `#12` also
    finds GitHub issue 12), `"assigned"` (`"me"`: assigned to the
    acting member) and `"unread"` (`"true"`: unread for the acting member). Every row carries `unread`.
  * `counts/2` – open, waiting, resolved and unread counts for the same filters (without the status and unread
    filter).
  * `get/2` – one conversation with installation, messages (internal notes included for the team) and attachments.
  * `messages_page/4` – the messages of a conversation page by page, newest first (mobile apps).
  * `support_apps/1` – the accessible apps in which support is set up.
  * `mark_read/2` – marks a conversation as read for the acting member (web: opening and replying; API:
    `PUT /v1/support/conversations/:id/read`).
  * `home_summary/2` – open and unread counts and the three newest unread conversations (compact overview of the
    mobile apps, `MetriOwl.Public.Contracts.support_summary/0`).
  * `blocked/1` – blocked installations and the hidden content of shadow-banned installations (admins).
  * `ratings/1` – helpful / not helpful ratings per app.
  * `attachment/3` – an image of a conversation with its file (web and API download).
  """

  require Ash.Query

  alias MetriOwl.{Actor, Tenancy}
  alias MetriOwl.Support.{Attachment, Conversation, ConversationRead, Message, Storage, SupportInstallation}
  alias MetriOwl.Support.SupportSetting

  @statuses ~w(open waiting_for_user resolved)
  @channels ~w(in_app github)
  @categories ~w(problem bug idea question)
  @platforms ~w(ios macos android web other)
  @preview 140
  @min_query 2
  @max_query 200

  def statuses, do: @statuses

  @doc "Channels offered by the filter: in-app conversations and GitHub issues."
  def channels, do: @channels
  def categories, do: @categories

  @doc "Platforms offered by the filter."
  def platforms, do: @platforms

  @doc "The accessible apps `[%{id, name}]`, sorted by name."
  def apps(%Actor{} = actor) do
    actor |> MetriOwl.ProductAnalytics.Query.accessible_apps() |> Enum.map(&%{id: &1.id, name: &1.name})
  end

  # ------------------------------------------------------------------------------------------------ list

  @doc "Rows of the inbox: `%{conversation, app_name, installation, preview, last_author}` newest activity first."
  @spec list(Actor.t(), map(), pos_integer()) :: [map()]
  def list(%Actor{} = actor, filters, limit \\ 50) do
    opts = Tenancy.opts(actor)

    conversations =
      actor
      |> scoped(filters)
      |> filter_status(filters["status"])
      |> filter_unread(filters["unread"])
      |> Ash.Query.load(:unread)
      |> Ash.Query.sort(last_message_at: :desc, id: :asc)
      |> Ash.Query.limit(limit)
      |> Ash.read!(opts)

    ids = Enum.map(conversations, & &1.id)
    names = Map.new(apps(actor), &{&1.id, &1.name})
    installations = installations(opts, Enum.map(conversations, & &1.installation_ref))
    latest = latest_messages(opts, ids)

    for conversation <- conversations do
      last = Map.get(latest, conversation.id)

      %{
        conversation: conversation,
        app_name: Map.get(names, conversation.app_id, ""),
        installation: Map.get(installations, conversation.installation_ref),
        preview: if(last, do: String.slice(last.body, 0, @preview), else: ""),
        last_author: last && last.author_kind,
        unread: conversation.unread == true
      }
    end
  end

  @doc "`%{open, waiting_for_user, resolved, unread}` for the filters without the status and unread filter."
  def counts(%Actor{} = actor, filters) do
    opts = Tenancy.opts(actor)
    query = scoped(actor, filters)

    count = fn status -> query |> Ash.Query.filter(status == ^status) |> Ash.count!(opts) end

    %{
      open: count.("open"),
      waiting_for_user: count.("waiting_for_user"),
      resolved: count.("resolved"),
      unread: query |> filter_unread("true") |> Ash.count!(opts)
    }
  end

  @doc "The search text of a filter (trimmed), or nil when it is shorter than #{@min_query} characters."
  @spec search_term(term()) :: String.t() | nil
  def search_term(value) when is_binary(value) do
    term = value |> String.replace(<<0>>, "") |> String.trim() |> String.slice(0, @max_query)
    if String.length(term) >= @min_query, do: term
  end

  def search_term(_value), do: nil

  @doc "Least number of characters of the text search."
  def min_query, do: @min_query

  defp scoped(actor, filters) do
    app_ids = actor |> apps() |> Enum.map(& &1.id)

    Conversation
    |> Ash.Query.filter(app_id in ^app_ids)
    |> filter_app(filters["app"])
    |> filter_channel(filters["channel"])
    |> filter_category(filters["category"])
    |> filter_platform(filters["platform"])
    |> filter_assigned(filters["assigned"], actor)
    |> filter_text(search_term(filters["q"]))
  end

  defp filter_unread(query, value) when value in [true, "true"], do: Ash.Query.filter(query, unread == true)
  defp filter_unread(query, _), do: query

  defp filter_assigned(query, "me", %Actor{user_id: user_id}) when is_binary(user_id),
    do: Ash.Query.filter(query, assignee_id == ^user_id)

  # Without a user behind the actor nothing is assigned to "me".
  defp filter_assigned(query, "me", _actor), do: Ash.Query.filter(query, false)
  defp filter_assigned(query, _, _actor), do: query

  # Subject, messages and internal notes; hidden messages never match (their conversations are hidden as well, the
  # condition only makes it explicit). The related read policies of `Message` apply inside `exists`.
  defp filter_text(query, nil), do: query

  defp filter_text(query, term) do
    pattern = "%" <> escape_like(term) <> "%"

    case issue_number(term) do
      nil ->
        Ash.Query.filter(
          query,
          ilike(subject, ^pattern) or ilike(github_author, ^pattern) or
            exists(messages, hidden == false and ilike(body, ^pattern))
        )

      number ->
        Ash.Query.filter(
          query,
          github_issue_number == ^number or ilike(subject, ^pattern) or ilike(github_author, ^pattern) or
            exists(messages, hidden == false and ilike(body, ^pattern))
        )
    end
  end

  # "12" or "#12" also finds GitHub issue 12.
  defp issue_number(term) do
    case Regex.run(~r/\A#?(\d{1,9})\z/, term) do
      [_, digits] -> String.to_integer(digits)
      _ -> nil
    end
  end

  defp escape_like(value), do: String.replace(value, ~r/[\\%_]/, fn match -> "\\" <> match end)

  defp filter_app(query, app) when is_binary(app) and app != "", do: Ash.Query.filter(query, app_id == ^app)
  defp filter_app(query, [_ | _] = apps), do: Ash.Query.filter(query, app_id in ^apps)
  defp filter_app(query, _), do: query

  defp filter_channel(query, channel) when channel in @channels, do: Ash.Query.filter(query, channel == ^channel)
  defp filter_channel(query, _), do: query

  defp filter_status(query, status) when status in @statuses, do: Ash.Query.filter(query, status == ^status)
  defp filter_status(query, _), do: query

  defp filter_category(query, category) when category in @categories,
    do: Ash.Query.filter(query, category == ^category)

  defp filter_category(query, _), do: query

  defp filter_platform(query, platform) when platform in @platforms,
    do: Ash.Query.filter(query, installation.platform == ^platform)

  defp filter_platform(query, _), do: query

  defp installations(_opts, []), do: %{}

  defp installations(opts, refs) do
    refs = refs |> Enum.filter(&is_binary/1) |> Enum.uniq()

    SupportInstallation
    |> Ash.Query.filter(id in ^refs)
    |> Ash.read!(opts)
    |> Map.new(&{&1.id, &1})
  end

  defp latest_messages(_opts, []), do: %{}

  defp latest_messages(opts, ids) do
    Message
    |> Ash.Query.filter(conversation_id in ^ids and internal == false)
    |> Ash.Query.distinct(:conversation_id)
    |> Ash.Query.distinct_sort(created_at: :desc)
    |> Ash.Query.sort(conversation_id: :asc)
    |> Ash.read!(opts)
    |> Map.new(&{&1.conversation_id, &1})
  end

  # ------------------------------------------------------------------------------------------------ one conversation

  @doc """
  One conversation of the actor's apps with `installation`, `app_name`, `messages` (each with `attachments`; oldest
  first) and `assignee` (display name or nil); `{:error, :not_found}` for unknown, hidden and foreign conversations.
  """
  @spec get(Actor.t(), String.t()) :: {:ok, map()} | {:error, :not_found}
  def get(%Actor{} = actor, id) when is_binary(id) do
    opts = Tenancy.opts(actor)

    case Ash.get(Conversation, id, Keyword.merge(opts, not_found_error?: false, load: [:unread])) do
      {:ok, %Conversation{} = conversation} -> {:ok, load(actor, conversation, opts)}
      _ -> {:error, :not_found}
    end
  end

  def get(_actor, _id), do: {:error, :not_found}

  @doc """
  Messages of a conversation the actor can see (same visibility as `get/2`), newest first, `limit` from `offset`:
  `{:ok, [%{message, attachments}], more?}` or `{:error, :not_found}`.
  """
  @spec messages_page(Actor.t(), String.t(), non_neg_integer(), pos_integer()) ::
          {:ok, [map()], boolean()} | {:error, :not_found}
  def messages_page(%Actor{} = actor, id, offset, limit) when is_binary(id) do
    opts = Tenancy.opts(actor)

    case Ash.get(Conversation, id, Keyword.put(opts, :not_found_error?, false)) do
      {:ok, %Conversation{} = conversation} ->
        messages =
          Message
          |> Ash.Query.filter(conversation_id == ^conversation.id)
          |> Ash.Query.sort(created_at: :desc, id: :desc)
          |> Ash.Query.offset(offset)
          |> Ash.Query.limit(limit + 1)
          |> Ash.read!(opts)

        {page, rest} = Enum.split(messages, limit)
        {:ok, with_attachments(page, opts), rest != []}

      _ ->
        {:error, :not_found}
    end
  end

  def messages_page(_actor, _id, _offset, _limit), do: {:error, :not_found}

  @doc """
  The accessible apps `[%{id, name}]` in which support is set up: an SDK installation registered for support, a
  conversation exists, the app has its own support settings or a GitHub repository is switched on for the inbox.
  """
  @spec support_apps(Actor.t()) :: [%{id: String.t(), name: String.t()}]
  def support_apps(%Actor{} = actor) do
    opts = Tenancy.opts(actor)

    Enum.filter(apps(actor), fn %{id: app_id} ->
      Enum.any?([SupportInstallation, Conversation, SupportSetting, MetriOwl.Support.GithubRepo], fn resource ->
        resource |> Ash.Query.filter(app_id == ^app_id) |> Ash.exists?(opts)
      end)
    end)
  end

  # ------------------------------------------------------------------------------------------------ read state

  @doc """
  Marks a conversation the actor can see as read for the acting member (`read_at` now, or `opts[:at]`). `:ok`, or
  `{:error, :not_found}` for unknown, hidden and foreign conversations and actors without a user.
  """
  @spec mark_read(Actor.t(), String.t(), keyword()) :: :ok | {:error, :not_found}
  def mark_read(actor, id, opts \\ [])

  def mark_read(%Actor{user_id: user_id} = actor, id, opts) when is_binary(id) and is_binary(user_id) do
    tenant_opts = Tenancy.opts(actor)

    with {:ok, %Conversation{} = conversation} <-
           Ash.get(Conversation, id, Keyword.put(tenant_opts, :not_found_error?, false)),
         {:ok, _} <-
           ConversationRead
           |> Ash.Changeset.for_create(
             :mark,
             %{
               conversation_id: conversation.id,
               app_id: conversation.app_id,
               read_at: Keyword.get_lazy(opts, :at, &DateTime.utc_now/0)
             },
             tenant_opts
           )
           |> Ash.create() do
      :ok
    else
      _ -> {:error, :not_found}
    end
  end

  def mark_read(_actor, _id, _opts), do: {:error, :not_found}

  # ------------------------------------------------------------------------------------------------ home summary

  @doc """
  Support block of the compact overview (`GET /v1/home/summary`): `open` (conversations with status `open`),
  `unread` (unread for the acting member) and `top`, the up to three unread conversations with the newest user
  message (`%{id, appId, preview, at}`, preview at most #{@preview} characters of that message). Only accessible apps
  (and only `app_id` when given, a list of app ids for several apps); hidden content of blocked installations never
  counts. `home_summary/3` takes `limit:` for more or fewer than three entries in `top`.
  """
  @spec home_summary(Actor.t(), String.t() | [String.t()] | nil, keyword()) ::
          %{open: integer(), unread: integer(), top: [map()]}
  def home_summary(%Actor{} = actor, app_id, options \\ []) do
    opts = Tenancy.opts(actor)
    query = scoped(actor, %{"app" => app_id})
    unread = filter_unread(query, "true")

    top =
      unread
      |> Ash.Query.load(:last_user_message_at)
      |> Ash.Query.sort(last_user_message_at: :desc, id: :asc)
      |> Ash.Query.limit(max(1, Keyword.get(options, :limit, 3)))
      |> Ash.read!(opts)

    latest = latest_user_messages(opts, Enum.map(top, & &1.id))

    %{
      open: query |> Ash.Query.filter(status == "open") |> Ash.count!(opts),
      unread: Ash.count!(unread, opts),
      top:
        for conversation <- top do
          %{
            id: conversation.id,
            appId: conversation.app_id,
            preview: latest |> Map.get(conversation.id, "") |> String.slice(0, @preview),
            at: conversation.last_user_message_at
          }
        end
    }
  end

  defp latest_user_messages(_opts, []), do: %{}

  defp latest_user_messages(opts, ids) do
    Message
    |> Ash.Query.filter(conversation_id in ^ids and internal == false and author_kind == "user")
    |> Ash.Query.distinct(:conversation_id)
    |> Ash.Query.distinct_sort(created_at: :desc)
    |> Ash.Query.sort(conversation_id: :asc)
    |> Ash.read!(opts)
    |> Map.new(&{&1.conversation_id, &1.body})
  end

  defp load(actor, conversation, opts) do
    messages =
      Message
      |> Ash.Query.filter(conversation_id == ^conversation.id)
      |> Ash.Query.sort(created_at: :asc, id: :asc)
      |> Ash.read!(opts)

    %{
      conversation: conversation,
      installation: Map.get(installations(opts, [conversation.installation_ref]), conversation.installation_ref),
      app_name: actor |> apps() |> Enum.find_value("", &(&1.id == conversation.app_id && &1.name)),
      messages: with_attachments(messages, opts),
      assignee: assignee_name(actor.tenant_id, conversation.assignee_id)
    }
  end

  defp with_attachments([], _opts), do: []

  defp with_attachments(messages, opts) do
    ids = Enum.map(messages, & &1.id)

    attachments =
      Attachment
      |> Ash.Query.filter(message_id in ^ids)
      |> Ash.Query.sort(created_at: :asc, id: :asc)
      |> Ash.read!(opts)
      |> Enum.group_by(& &1.message_id)

    Enum.map(messages, &%{message: &1, attachments: Map.get(attachments, &1.id, [])})
  end

  defp assignee_name(_tenant_id, nil), do: nil

  defp assignee_name(tenant_id, user_id) do
    case Ash.get(MetriOwl.Accounts.User, user_id, Tenancy.system_opts(tenant_id, not_found_error?: false)) do
      {:ok, %{display_name: name, username: username}} -> name || username
      _ -> nil
    end
  end

  @doc """
  An attachment the actor may read (policies of the attachment: app access, no hidden content unless an admin asks
  for it with `hidden?`) with its file: `{:ok, attachment, binary}` or `{:error, :not_found}` (unknown, foreign,
  hidden, missing or unsafe path).
  """
  @spec attachment(Actor.t(), String.t(), boolean()) :: {:ok, Attachment.t(), binary()} | {:error, :not_found}
  def attachment(actor, id, hidden? \\ false)

  def attachment(%Actor{} = actor, id, hidden?) when is_binary(id) do
    query =
      Attachment
      |> Ash.Query.for_read(:read, %{include_hidden: hidden?}, Tenancy.opts(actor))
      |> Ash.Query.filter(id == ^id)

    with {:ok, %Attachment{} = attachment} <- Ash.read_one(query),
         {:ok, data} <- Storage.read(actor.tenant_id, attachment.path) do
      {:ok, attachment, data}
    else
      _ -> {:error, :not_found}
    end
  end

  def attachment(_actor, _id, _hidden?), do: {:error, :not_found}

  @doc "Display names of users by id (system read; only names leave this function)."
  def user_names(tenant_id, ids) do
    ids = ids |> Enum.filter(&is_binary/1) |> Enum.uniq()

    MetriOwl.Accounts.User
    |> Ash.Query.filter(id in ^ids)
    |> Ash.read!(Tenancy.system_opts(tenant_id))
    |> Map.new(&{&1.id, &1.display_name || &1.username})
  end

  # ------------------------------------------------------------------------------------------------ blocked

  @doc """
  The view of blocked installations (admins; `[]` for everybody else): installations that are blocked or still hold
  hidden content, each as `%{installation, app_name, blocked_by, conversations: [%{conversation, messages}]}`,
  most recently blocked first.
  """
  @spec blocked(Actor.t()) :: [map()]
  def blocked(%Actor{} = actor) do
    if Actor.admin?(actor), do: load_blocked(actor), else: []
  end

  defp load_blocked(actor) do
    opts = Tenancy.opts(actor)
    names = Map.new(apps(actor), &{&1.id, &1.name})

    hidden =
      Conversation
      |> Ash.Query.for_read(:read, %{include_hidden: true}, opts)
      |> Ash.Query.filter(hidden == true)
      |> Ash.Query.sort(last_message_at: :desc)
      |> Ash.read!()

    blocked = SupportInstallation |> Ash.Query.filter(not is_nil(blocked_at)) |> Ash.read!(opts)
    refs = Enum.uniq(Enum.map(hidden, & &1.installation_ref) ++ Enum.map(blocked, & &1.id))
    installations = installations(opts, refs)
    by_installation = Enum.group_by(hidden, & &1.installation_ref)
    messages = hidden_messages(opts, Enum.map(hidden, & &1.id))
    blockers = user_names(actor.tenant_id, Enum.map(blocked, & &1.blocked_by))

    refs
    |> Enum.map(&Map.get(installations, &1))
    |> Enum.reject(&is_nil/1)
    |> Enum.filter(&Map.has_key?(names, &1.app_id))
    |> Enum.sort_by(&(&1.blocked_at || ~U[2000-01-01 00:00:00Z]), {:desc, DateTime})
    |> Enum.map(fn installation ->
      %{
        installation: installation,
        app_name: Map.fetch!(names, installation.app_id),
        blocked_by: Map.get(blockers, installation.blocked_by),
        conversations:
          for conversation <- Map.get(by_installation, installation.id, []) do
            %{conversation: conversation, messages: Map.get(messages, conversation.id, [])}
          end
      }
    end)
  end

  defp hidden_messages(_opts, []), do: %{}

  defp hidden_messages(opts, ids) do
    Message
    |> Ash.Query.for_read(:read, %{include_hidden: true}, opts)
    |> Ash.Query.filter(conversation_id in ^ids and internal == false)
    |> Ash.Query.sort(created_at: :asc, id: :asc)
    |> Ash.read!()
    |> Enum.group_by(& &1.conversation_id)
  end

  # ------------------------------------------------------------------------------------------------ ratings

  @doc "`%{app_id => %{helpful, not_helpful}}` of the accessible apps (only apps with ratings)."
  @spec ratings(Actor.t()) :: map()
  def ratings(%Actor{} = actor) do
    app_ids = actor |> apps() |> Enum.map(& &1.id)

    Conversation
    |> Ash.Query.filter(app_id in ^app_ids and not is_nil(rating))
    |> Ash.Query.select([:app_id, :rating])
    |> Ash.read!(Tenancy.opts(actor))
    |> Enum.group_by(& &1.app_id, & &1.rating)
    |> Map.new(fn {app_id, ratings} ->
      {app_id,
       %{
         helpful: Enum.count(ratings, &(&1 == "helpful")),
         not_helpful: Enum.count(ratings, &(&1 == "not_helpful"))
       }}
    end)
  end
end
