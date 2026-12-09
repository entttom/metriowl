defmodule MetriOwl.Support.Inbox do
  @moduledoc """
  Reads of the team inbox (LiveViews `/support`, `/support/:id`, `/support/blocked`). Everything runs with the actor's
  Ash options, so the policies decide: members see the conversations of the apps they can access, never hidden content
  (shadow-banned installations); only tenant admins ask for hidden rows, and only in `blocked/1`.

  * `list/3` – conversations of the accessible apps, newest activity first. Filters (string keys, all optional):
    `"app"`, `"status"`, `"category"`, `"platform"`.
  * `counts/2` – open, waiting and resolved counts for the same filters (without the status filter).
  * `get/2` – one conversation with installation, messages (internal notes included for the team) and attachments.
  * `blocked/1` – blocked installations and the hidden content of shadow-banned installations (admins).
  * `ratings/1` – helpful / not helpful ratings per app.
  * `attachment/3` – an image of a conversation with its file (web and API download).
  """

  require Ash.Query

  alias MetriOwl.{Actor, Tenancy}
  alias MetriOwl.Support.{Attachment, Conversation, Message, Storage, SupportInstallation}

  @statuses ~w(open waiting_for_user resolved)
  @categories ~w(problem bug idea question)
  @platforms ~w(ios macos android web other)
  @preview 140

  def statuses, do: @statuses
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
        last_author: last && last.author_kind
      }
    end
  end

  @doc "`%{open, waiting_for_user, resolved}` for the filters without the status filter."
  def counts(%Actor{} = actor, filters) do
    opts = Tenancy.opts(actor)

    count = fn status -> actor |> scoped(filters) |> Ash.Query.filter(status == ^status) |> Ash.count!(opts) end

    %{
      open: count.("open"),
      waiting_for_user: count.("waiting_for_user"),
      resolved: count.("resolved")
    }
  end

  defp scoped(actor, filters) do
    app_ids = actor |> apps() |> Enum.map(& &1.id)

    Conversation
    |> Ash.Query.filter(app_id in ^app_ids)
    |> filter_app(filters["app"])
    |> filter_category(filters["category"])
    |> filter_platform(filters["platform"])
  end

  defp filter_app(query, app) when is_binary(app) and app != "", do: Ash.Query.filter(query, app_id == ^app)
  defp filter_app(query, _), do: query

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
    refs = Enum.uniq(refs)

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

    case Ash.get(Conversation, id, Keyword.put(opts, :not_found_error?, false)) do
      {:ok, %Conversation{} = conversation} -> {:ok, load(actor, conversation, opts)}
      _ -> {:error, :not_found}
    end
  end

  def get(_actor, _id), do: {:error, :not_found}

  defp load(actor, conversation, opts) do
    messages =
      Message
      |> Ash.Query.filter(conversation_id == ^conversation.id)
      |> Ash.Query.sort(created_at: :asc, id: :asc)
      |> Ash.read!(opts)

    ids = Enum.map(messages, & &1.id)

    attachments =
      case ids do
        [] ->
          %{}

        _ ->
          Attachment
          |> Ash.Query.filter(message_id in ^ids)
          |> Ash.Query.sort(created_at: :asc, id: :asc)
          |> Ash.read!(opts)
          |> Enum.group_by(& &1.message_id)
      end

    %{
      conversation: conversation,
      installation: Map.get(installations(opts, [conversation.installation_ref]), conversation.installation_ref),
      app_name: actor |> apps() |> Enum.find_value("", &(&1.id == conversation.app_id && &1.name)),
      messages: Enum.map(messages, &%{message: &1, attachments: Map.get(attachments, &1.id, [])}),
      assignee: assignee_name(actor.tenant_id, conversation.assignee_id)
    }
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
