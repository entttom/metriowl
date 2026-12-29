defmodule MetriOwl.Support.GitHubChannel do
  @moduledoc """
  The GitHub side of conversations with channel `github` (change `add-github-issues-inbox`, spec
  `support/github-issues`). Everything GitHub-specific lives here; `MetriOwl.Support.Team` branches on the channel and
  `MetriOwl.Support.GitHubIssues` is the interface for other areas and the workers.

  **Payloads.** `issue/1` and `comment/1` reduce GitHub's JSON (webhook or REST) to the fields kept: ids, number,
  title, body, state, labels, author (login and id), timestamps; a pull request is marked and never taken over.

  **Upserts** (webhook job, polling and the team's own replies use the same functions, so a webhook echo of a reply
  and the reply itself meet in one message):

  * `upsert_issue/4` – creates the conversation of an issue (first message = issue text, `external_id`
    `"issue:<id>"`) or follows title, text, labels (category) and state. A stored newer `github_updated_at` wins.
    Closing on GitHub sets `resolved`, reopening sets `open` and clears every read mark (unread again). Closed issues
    that are unknown are skipped unless the event created them.
  * `upsert_comment/5` – a comment (`external_id` `"comment:<id>"`): new ones are a message of the team when the
    author's GitHub account is connected to a member (no notification, read for that member), otherwise of the user
    (notification, a waiting conversation becomes `open`; a resolved one stays resolved but turns unread). Edits
    change the text in place.
  * `delete_comment/3`, `delete_issue/2`.
  * `adopt_messages/2` – messages of a GitHub account that was connected to a member after they were taken over become
    messages of the team.

  Option `notify: false` (taking over on switching on) creates no notification and no refresh signal; the
  conversations are unread anyway.

  **Writing to GitHub** with a token (member's user token or the app's installation token): `post_comment/4`,
  `set_state/4`. Errors are `UserError`s in the user's words, never GitHub's wording.
  """

  require Ash.Query

  alias MetriOwl.{ExternalHTTP, Repo, Tenancy, UserError}
  alias MetriOwl.Settings.{GithubApp, GithubUserAuth}
  alias MetriOwl.Support.{Conversation, ConversationRead, Events, GithubRepo, Message}

  @api "https://api.github.com"
  @max_body 65_000

  # ------------------------------------------------------------------------------------------------ payloads

  @doc "The fields of an issue that are kept, or nil for something that is no issue."
  def issue(%{"id" => id, "number" => number} = raw) when is_integer(id) and is_integer(number) do
    %{
      id: id,
      number: number,
      title: text(raw["title"], 300),
      body: text(raw["body"], @max_body),
      state: if(raw["state"] == "closed", do: "closed", else: "open"),
      labels: labels(raw["labels"]),
      author: get_in(raw, ["user", "login"]),
      author_id: get_in(raw, ["user", "id"]),
      created_at: time(raw["created_at"]),
      updated_at: time(raw["updated_at"]),
      pull_request?: is_map(raw["pull_request"])
    }
  end

  def issue(_), do: nil

  @doc "The fields of a comment that are kept, or nil."
  def comment(%{"id" => id} = raw) when is_integer(id) do
    %{
      id: id,
      body: text(raw["body"], @max_body),
      author: get_in(raw, ["user", "login"]),
      author_id: get_in(raw, ["user", "id"]),
      bot?: get_in(raw, ["user", "type"]) == "Bot",
      via_app: get_in(raw, ["performed_via_github_app", "id"]),
      created_at: time(raw["created_at"]),
      updated_at: time(raw["updated_at"])
    }
  end

  def comment(_), do: nil

  defp text(value, max) when is_binary(value), do: value |> String.replace(<<0>>, "") |> String.slice(0, max)
  defp text(_value, _max), do: ""

  defp labels(list) when is_list(list) do
    list
    |> Enum.map(fn
      %{"name" => name} when is_binary(name) -> name
      name when is_binary(name) -> name
      _ -> nil
    end)
    |> Enum.reject(&is_nil/1)
    |> Enum.map(&String.slice(&1, 0, 100))
    |> Enum.take(30)
  end

  defp labels(_), do: []

  defp time(value) when is_binary(value) do
    case DateTime.from_iso8601(value) do
      {:ok, dt, _} -> dt
      _ -> nil
    end
  end

  defp time(%{"__datetime__" => value}), do: time(value)
  defp time(_), do: nil

  @doc "Category of a conversation from the issue labels (`bug`, `enhancement`/`feature`, `question`, else `problem`)."
  def category(labels) do
    names = Enum.map(labels, &String.downcase/1)

    cond do
      Enum.any?(names, &(&1 in ["bug", "type: bug", "kind/bug"])) -> "bug"
      Enum.any?(names, &(&1 in ["enhancement", "feature", "feature request", "type: feature"])) -> "idea"
      Enum.any?(names, &(&1 in ["question", "type: question"])) -> "question"
      true -> "problem"
    end
  end

  # ------------------------------------------------------------------------------------------------ lookups

  @doc "The switched-on repository row of `repo` (case-insensitive), or nil."
  def enabled_repo(tenant_id, repo) when is_binary(repo) do
    wanted = String.downcase(repo)

    GithubRepo
    |> Ash.Query.filter(enabled == true)
    |> Ash.read!(Tenancy.system_opts(tenant_id))
    |> Enum.find(&(String.downcase(&1.repo) == wanted))
  end

  def enabled_repo(_tenant_id, _repo), do: nil

  @doc "The conversation of a GitHub issue id (hidden ones included), or nil."
  def conversation_for(tenant_id, issue_id) when is_integer(issue_id) do
    Conversation
    |> Ash.Query.for_read(:read_any)
    |> Ash.Query.filter(github_issue_id == ^issue_id)
    |> Ash.read_one!(Tenancy.system_opts(tenant_id))
  end

  defp message_for(tenant_id, conversation_id, external_id) do
    Message
    |> Ash.Query.for_read(:read_any)
    |> Ash.Query.filter(conversation_id == ^conversation_id and external_id == ^external_id)
    |> Ash.read_one!(Tenancy.system_opts(tenant_id))
  end

  # ------------------------------------------------------------------------------------------------ issues

  @doc """
  Takes over an issue of the switched-on repository `repo` (a `GithubRepo`). Options: `notify` (default true),
  `create_closed` (default false: an unknown closed issue is skipped), `accounts` (`%{github_user_id => user_id}`,
  loaded when missing). Returns `{:ok, conversation}`, `{:ok, :skipped}` or `{:error, reason}`.
  """
  def upsert_issue(tenant_id, %GithubRepo{} = repo, issue, opts \\ []) do
    cond do
      is_nil(issue) or issue.pull_request? ->
        {:ok, :skipped}

      conversation = conversation_for(tenant_id, issue.id) ->
        update_issue(tenant_id, conversation, repo, issue, opts)

      issue.state == "closed" and not Keyword.get(opts, :create_closed, false) ->
        {:ok, :skipped}

      true ->
        create_issue(tenant_id, repo, issue, opts)
    end
  end

  defp create_issue(tenant_id, repo, issue, opts) do
    accounts = accounts(tenant_id, opts)
    team_user = accounts[issue.author_id]
    created = issue.created_at || DateTime.utc_now()

    result =
      Repo.transaction(fn ->
        with {:ok, conversation} <-
               Conversation
               |> Ash.Changeset.for_create(:create, %{
                 app_id: repo.app_id,
                 channel: "github",
                 category: category(issue.labels),
                 subject: blank_nil(issue.title),
                 status: if(issue.state == "closed", do: "resolved", else: "open"),
                 last_message_at: created,
                 last_team_message_at: if(team_user, do: created),
                 github_repo: repo.repo,
                 github_issue_id: issue.id,
                 github_issue_number: issue.number,
                 github_state: issue.state,
                 github_labels: issue.labels,
                 github_author: issue.author,
                 github_updated_at: issue.updated_at
               })
               |> quiet_create(tenant_id),
             {:ok, message} <- insert_message(tenant_id, conversation, issue_message(issue, team_user)) do
          {conversation, message}
        else
          {:error, error} -> Repo.rollback(error)
        end
      end)

    case result do
      {:ok, {conversation, message}} ->
        Events.github_conversation_created(tenant_id, conversation, message,
          notify: Keyword.get(opts, :notify, true) and is_nil(team_user)
        )

        {:ok, conversation}

      {:error, error} ->
        # A parallel job created the same issue first (unique index): continue as an update.
        case conversation_for(tenant_id, issue.id) do
          nil -> {:error, error}
          conversation -> update_issue(tenant_id, conversation, repo, issue, opts)
        end
    end
  end

  defp issue_message(issue, team_user) do
    %{
      external_id: "issue:#{issue.id}",
      body: issue.body,
      author_kind: if(team_user, do: "team", else: "user"),
      author_user_id: team_user,
      external_author: issue.author,
      created_at: issue.created_at || DateTime.utc_now()
    }
  end

  defp update_issue(tenant_id, conversation, repo, issue, opts) do
    if older?(issue.updated_at, conversation.github_updated_at) do
      {:ok, conversation}
    else
      before = conversation.status
      reopened? = conversation.github_state == "closed" and issue.state == "open"

      status =
        cond do
          issue.state == "closed" -> "resolved"
          reopened? -> "open"
          true -> conversation.status
        end

      attrs = %{
        subject: blank_nil(issue.title),
        category: category(issue.labels),
        status: status,
        github_repo: repo.repo,
        github_issue_number: issue.number,
        github_state: issue.state,
        github_labels: issue.labels,
        github_author: issue.author || conversation.github_author,
        github_updated_at: issue.updated_at || conversation.github_updated_at
      }

      with {:ok, updated} <- update_conversation(tenant_id, conversation, attrs) do
        edit_message(tenant_id, conversation, "issue:#{issue.id}", issue.body, issue.author)
        if reopened?, do: clear_reads(tenant_id, conversation.id)

        if Keyword.get(opts, :notify, true) do
          Events.changed(tenant_id, updated)
          Events.status_changed(tenant_id, before, updated)
        end

        {:ok, updated}
      end
    end
  end

  defp older?(%DateTime{} = new, %DateTime{} = stored), do: DateTime.compare(new, stored) == :lt
  defp older?(_new, _stored), do: false

  @doc "An issue was deleted on GitHub: its conversation goes (with its feedback hub entry)."
  def delete_issue(tenant_id, issue_id) when is_integer(issue_id) do
    case conversation_for(tenant_id, issue_id) do
      nil ->
        :ok

      conversation ->
        :ok = Ash.destroy(conversation, Tenancy.system_opts(tenant_id))
        Events.conversation_deleted(tenant_id, conversation)
        :ok
    end
  end

  # ------------------------------------------------------------------------------------------------ comments

  @doc """
  Takes over a comment of `issue` (the issue is taken over first when it is unknown and open). Options as
  `upsert_issue/4`, plus `author_user_id` (the member who just wrote the comment through MetriOwl). Returns
  `{:ok, message}`, `{:ok, :skipped}` or `{:error, reason}`.
  """
  def upsert_comment(tenant_id, %GithubRepo{} = repo, issue, comment, opts \\ []) do
    with %{} <- comment,
         {:ok, %Conversation{} = conversation} <- conversation_of(tenant_id, repo, issue, opts) do
      external_id = "comment:#{comment.id}"

      case message_for(tenant_id, conversation.id, external_id) do
        nil -> create_comment(tenant_id, conversation, comment, external_id, opts)
        message -> edit_comment(tenant_id, conversation, message, comment)
      end
    else
      nil -> {:ok, :skipped}
      {:ok, :skipped} -> {:ok, :skipped}
      {:error, _} = error -> error
    end
  end

  defp conversation_of(tenant_id, repo, issue, opts) do
    case issue && conversation_for(tenant_id, issue.id) do
      %Conversation{} = conversation -> {:ok, conversation}
      nil -> upsert_issue(tenant_id, repo, issue, opts)
    end
  end

  defp create_comment(tenant_id, conversation, comment, external_id, opts) do
    accounts = accounts(tenant_id, opts)
    team_user = Keyword.get(opts, :author_user_id) || accounts[comment.author_id]

    kind =
      cond do
        team_user -> "team"
        comment.bot? -> "system"
        true -> "user"
      end

    if is_nil(team_user) and own_app_comment?(tenant_id, comment) do
      # Written by MetriOwl itself as the GitHub App (automatic messages): the message exists already or is being
      # written by `KnownIssues`; the echo must not become a second one.
      {:ok, :skipped}
    else
      attrs = %{
        external_id: external_id,
        body: comment.body,
        author_kind: kind,
        author_user_id: team_user,
        external_author: comment.author,
        created_at: comment.created_at || DateTime.utc_now()
      }

      case insert_message(tenant_id, conversation, attrs) do
        {:ok, message} ->
          after_comment(tenant_id, conversation, message, kind, opts)

        {:error, error} ->
          # The webhook echo of a reply and the reply itself race for the same comment (unique index).
          case message_for(tenant_id, conversation.id, external_id) do
            nil -> {:error, error}
            message -> edit_comment(tenant_id, conversation, message, comment)
          end
      end
    end
  end

  defp own_app_comment?(tenant_id, %{via_app: app_id}) when is_integer(app_id) do
    case GithubApp.get_config(tenant_id) do
      %{app_id: ^app_id} -> true
      _ -> false
    end
  end

  defp own_app_comment?(_tenant_id, _comment), do: false

  defp after_comment(tenant_id, conversation, message, kind, opts) do
    latest = later(conversation.last_message_at, message.created_at)
    team_user = message.author_user_id

    attrs =
      case kind do
        "team" ->
          %{
            last_message_at: latest,
            last_team_message_at: later(conversation.last_team_message_at, message.created_at),
            status: if(conversation.status == "open", do: "waiting_for_user", else: conversation.status)
          }

        "system" ->
          %{last_message_at: latest}

        "user" ->
          %{
            last_message_at: latest,
            status: if(conversation.status == "waiting_for_user", do: "open", else: conversation.status)
          }
      end

    with {:ok, updated} <- update_conversation(tenant_id, conversation, attrs) do
      notify? = Keyword.get(opts, :notify, true)

      cond do
        kind == "team" ->
          if is_nil(Keyword.get(opts, :author_user_id)), do: mark_read(tenant_id, updated, team_user)
          if notify?, do: Events.changed(tenant_id, updated)

        kind == "system" ->
          if notify?, do: Events.changed(tenant_id, updated)

        notify? ->
          Events.message_received(tenant_id, updated, message)

        true ->
          :ok
      end

      if notify?, do: Events.status_changed(tenant_id, conversation.status, updated)
      {:ok, message}
    end
  end

  defp later(nil, b), do: b
  defp later(a, nil), do: a
  defp later(a, b), do: if(DateTime.compare(a, b) == :lt, do: b, else: a)

  defp edit_comment(tenant_id, conversation, message, comment) do
    if message.body != comment.body or (comment.author && message.external_author != comment.author) do
      with {:ok, updated} <- update_message(tenant_id, message, comment.body, comment.author) do
        Events.changed(tenant_id, conversation)
        {:ok, updated}
      end
    else
      {:ok, message}
    end
  end

  @doc "A comment was deleted on GitHub: its message goes."
  def delete_comment(tenant_id, issue_id, comment_id) when is_integer(issue_id) and is_integer(comment_id) do
    with %Conversation{} = conversation <- conversation_for(tenant_id, issue_id),
         %Message{} = message <- message_for(tenant_id, conversation.id, "comment:#{comment_id}") do
      :ok = Ash.destroy(message, Tenancy.system_opts(tenant_id))
      Events.changed(tenant_id, conversation)
    end

    :ok
  end

  # ------------------------------------------------------------------------------------------------ own accounts

  @doc """
  Turns the messages written by the GitHub logins of `logins` (`%{github_login => user_id}`) that count as messages of
  a user into messages of the team, and brings the conversations in line: time of the last team message, and
  `waiting_for_user` for an open conversation that ends with such a comment. No notifications. Idempotent. `:ok`.
  """
  def adopt_messages(_tenant_id, logins) when map_size(logins) == 0, do: :ok

  def adopt_messages(tenant_id, logins) do
    names = Map.keys(logins)

    Message
    |> Ash.Query.for_read(:read_any)
    |> Ash.Query.filter(author_kind == "user" and not is_nil(external_id) and external_author in ^names)
    |> Ash.read!(Tenancy.system_opts(tenant_id))
    |> Enum.group_by(& &1.conversation_id)
    |> Enum.each(fn {conversation_id, messages} ->
      Enum.each(messages, fn message ->
        message
        |> Ash.Changeset.for_update(:adopt, %{author_user_id: logins[message.external_author]})
        |> Ash.update!(Tenancy.system_opts(tenant_id))
      end)

      follow_adopted(tenant_id, conversation_id, messages)
    end)
  end

  defp follow_adopted(tenant_id, conversation_id, messages) do
    conversation =
      Conversation
      |> Ash.Query.for_read(:read_any)
      |> Ash.Query.filter(id == ^conversation_id)
      |> Ash.read_one!(Tenancy.system_opts(tenant_id))

    newest = Enum.max_by(messages, & &1.created_at, DateTime)
    ends_with_it? = DateTime.compare(newest.created_at, conversation.last_message_at) != :lt
    # An issue the member opened stays open (as in `create_issue/4`); only a comment is an answer.
    answered? = ends_with_it? and String.starts_with?(newest.external_id, "comment:")

    attrs = %{
      last_team_message_at: later(conversation.last_team_message_at, newest.created_at),
      status: if(answered? and conversation.status == "open", do: "waiting_for_user", else: conversation.status)
    }

    with {:ok, updated} <- update_conversation(tenant_id, conversation, attrs) do
      Events.changed(tenant_id, updated)
      Events.status_changed(tenant_id, conversation.status, updated)
    end
  end

  # ------------------------------------------------------------------------------------------------ writes

  defp insert_message(tenant_id, conversation, attrs) do
    Message
    |> Ash.Changeset.for_create(
      :create,
      Map.merge(attrs, %{conversation_id: conversation.id, app_id: conversation.app_id})
    )
    |> quiet_create(tenant_id)
  end

  # Inside a transaction Ash would warn about missed notifications; the support resources have no notifiers.
  defp quiet_create(changeset, tenant_id) do
    case Ash.create(changeset, Tenancy.system_opts(tenant_id, return_notifications?: true)) do
      {:ok, record, _notifications} -> {:ok, record}
      other -> other
    end
  end

  defp edit_message(tenant_id, conversation, external_id, body, author) do
    case message_for(tenant_id, conversation.id, external_id) do
      %Message{body: ^body} -> :ok
      %Message{} = message -> update_message(tenant_id, message, body, author)
      nil -> :ok
    end
  end

  defp update_message(tenant_id, message, body, author) do
    message
    |> Ash.Changeset.for_update(:update, %{body: body, external_author: author || message.external_author})
    |> Ash.update(Tenancy.system_opts(tenant_id))
  end

  defp update_conversation(tenant_id, conversation, attrs) do
    conversation
    |> Ash.Changeset.for_update(:update, attrs)
    |> Ash.update(Tenancy.system_opts(tenant_id))
  end

  defp clear_reads(tenant_id, conversation_id) do
    ConversationRead
    |> Ash.Query.filter(conversation_id == ^conversation_id)
    |> Ash.bulk_destroy!(:destroy, %{}, Tenancy.system_opts(tenant_id, strategy: [:atomic, :stream]))

    :ok
  end

  defp mark_read(tenant_id, conversation, user_id) do
    # The system actor (policy bypass) carrying the member: `:mark` takes the user from the actor.
    actor = %{MetriOwl.Actor.system("github") | tenant_id: tenant_id, user_id: user_id}

    ConversationRead
    |> Ash.Changeset.for_create(:mark, %{
      conversation_id: conversation.id,
      app_id: conversation.app_id,
      read_at: DateTime.utc_now()
    })
    |> Ash.Changeset.force_change_attribute(:user_id, user_id)
    |> Ash.create(Tenancy.system_opts(tenant_id) |> Keyword.put(:actor, actor))

    :ok
  end

  defp accounts(tenant_id, opts),
    do: Keyword.get_lazy(opts, :accounts, fn -> GithubUserAuth.team_accounts(tenant_id) end)

  defp blank_nil(""), do: nil
  defp blank_nil(value), do: value

  # ------------------------------------------------------------------------------------------------ GitHub API

  @doc "Posts a comment on issue `number` of `repo` with `token`. `{:ok, raw_comment}` or `{:error, UserError}`."
  def post_comment(token, repo, number, body) do
    request(:post, "#{@api}/repos/#{path(repo)}/issues/#{number}/comments", token, %{body: body})
  end

  @doc ~s|Closes ("closed", reason completed) or reopens ("open") issue `number`. `{:ok, raw_issue}` or error.|
  def set_state(token, repo, number, "closed"),
    do:
      request(:patch, "#{@api}/repos/#{path(repo)}/issues/#{number}", token, %{
        state: "closed",
        state_reason: "completed"
      })

  def set_state(token, repo, number, "open"),
    do:
      request(:patch, "#{@api}/repos/#{path(repo)}/issues/#{number}", token, %{state: "open", state_reason: "reopened"})

  @doc "GET of a GitHub API path (listing for the polling). `{:ok, json}` or `{:error, UserError}`."
  def get(token, url) do
    case ExternalHTTP.vendor_request(:get, url,
           headers: GithubApp.headers(token),
           max_body: 8 * 1024 * 1024,
           label: "GitHub"
         ) do
      {:ok, %{status: status} = response} when status in 200..299 -> ExternalHTTP.json(response, "GitHub response")
      {:ok, %{status: status}} -> {:error, error_for(status)}
      {:error, _} = error -> error
    end
  end

  defp request(method, url, token, json) do
    case ExternalHTTP.vendor_request(method, url,
           headers: GithubApp.headers(token),
           json: json,
           max_body: 1024 * 1024,
           label: "GitHub"
         ) do
      {:ok, %{status: status} = response} when status in 200..299 -> ExternalHTTP.json(response, "GitHub response")
      {:ok, %{status: status}} -> {:error, error_for(status)}
      {:error, _} -> {:error, unreachable()}
    end
  end

  @doc false
  def path(repo), do: repo |> String.split("/", parts: 2) |> Enum.map_join("/", &URI.encode_www_form/1)

  defp error_for(401),
    do:
      UserError.new(
        "GitHub hat die Anmeldung abgelehnt. Bitte das GitHub-Konto unter Sicherheit neu verbinden.",
        "GitHub refused the sign-in. Please connect the GitHub account again under Security."
      )

  defp error_for(403),
    do:
      UserError.new(
        "GitHub hat die Aktion abgelehnt: fehlende Rechte im Repository oder das Issue ist gesperrt.",
        "GitHub refused the action: missing rights in the repository or the issue is locked."
      )

  defp error_for(status) when status in [404, 410],
    do:
      UserError.new(
        "Das Issue gibt es auf GitHub nicht mehr oder es ist nicht erreichbar.",
        "The issue no longer exists on GitHub or cannot be reached."
      )

  defp error_for(422),
    do: UserError.new("GitHub hat den Inhalt nicht angenommen.", "GitHub did not accept the content.")

  defp error_for(_status), do: unreachable()

  defp unreachable,
    do:
      UserError.new(
        "GitHub ist gerade nicht erreichbar. Bitte später erneut versuchen.",
        "GitHub cannot be reached right now. Please try again later."
      )
end
