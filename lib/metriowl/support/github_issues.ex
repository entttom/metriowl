defmodule MetriOwl.Support.GitHubIssues do
  @moduledoc """
  Interface of the support area for GitHub issues in the inbox (change `add-github-issues-inbox`). Other areas and
  the workers call only these functions; the GitHub details are in `MetriOwl.Support.GitHubChannel`.

  * **Webhook** (`MetriOwl.Settings` controller after the signature check): `enqueue_event/4` keeps the fields of an
    `issues` or `issue_comment` event and queues `MetriOwl.Workers.SupportGitHubEvent` (queue `processing`, unique per
    delivery for 24 h). Events of repositories that are not switched on are dropped here already.
  * **Job:** `apply_event/2` runs the upserts; a repository that is switched off, gone from the app or of another
    tenant changes nothing.
  * **Polling** (`MetriOwl.Workers.SupportGitHubSync`): `sync_tenant/1` takes over the open issues of newly switched-on
    repositories (backfill, in pages, without notifications) and catches up on missed events of the others (`since`
    the last run minus 5 minutes).
  * **Members' own comments:** `adopt_member_messages/2` turns comments that were taken over before their author
    connected the GitHub account into messages of the team (on connecting, and in every `sync_tenant/1`).
  * **Switching repositories** (`repos/2`, `set_repo/4`, admins) and `writable/2`, the reason why a GitHub
    conversation cannot be answered right now (or `:ok`).
  """

  require Ash.Query

  alias MetriOwl.{Actor, Audit, Tenancy, UserError}
  alias MetriOwl.Reviews.Repositories
  alias MetriOwl.Settings.{GithubApp, GithubUserAuth}
  alias MetriOwl.Support.{Conversation, GitHubChannel, GithubRepo}
  alias MetriOwl.Workers.SupportGitHubEvent

  @overlap_s 300
  @issue_pages 10
  @backfill_pages 3
  @per_page 100

  # ------------------------------------------------------------------------------------------------ webhook

  @doc """
  Queues the job of a webhook event. `:ok` (queued or already queued), `:ignored` (other event, pull request or a
  repository that is not switched on).
  """
  def enqueue_event(tenant_id, event, delivery, payload) when is_binary(tenant_id) and is_map(payload) do
    with {:ok, args} <- event_args(event, payload),
         %GithubRepo{} <- GitHubChannel.enabled_repo(tenant_id, args["repo"]) do
      args
      |> Map.merge(%{"tenant_id" => tenant_id, "delivery" => String.slice(to_string(delivery), 0, 100)})
      |> SupportGitHubEvent.new()
      |> Oban.insert!()

      :ok
    else
      _ -> :ignored
    end
  end

  @doc false
  def event_args(event, %{"action" => action, "repository" => %{"full_name" => repo}} = payload)
      when event in ["issues", "issue_comment"] and is_binary(action) and is_binary(repo) do
    issue = payload["issue"]

    if is_map(issue) and not is_map(issue["pull_request"]) do
      {:ok,
       %{
         "event" => event,
         "action" => action,
         "repo" => repo,
         "issue" => slim_issue(issue),
         "comment" => if(is_map(payload["comment"]), do: slim_comment(payload["comment"]))
       }}
    else
      :ignored
    end
  end

  def event_args(_event, _payload), do: :ignored

  defp slim_issue(issue) do
    issue
    |> Map.take(~w(id number title body state created_at updated_at))
    |> Map.put("labels", issue |> Map.get("labels", []) |> List.wrap() |> Enum.map(&label_name/1))
    |> Map.put("user", Map.take(issue["user"] || %{}, ~w(login id)))
  end

  defp slim_comment(comment) do
    comment
    |> Map.take(~w(id body created_at updated_at))
    |> Map.put("user", Map.take(comment["user"] || %{}, ~w(login id type)))
    |> Map.put("performed_via_github_app", Map.take(comment["performed_via_github_app"] || %{}, ~w(id)))
  end

  defp label_name(%{"name" => name}), do: name
  defp label_name(name) when is_binary(name), do: name
  defp label_name(_), do: nil

  # ------------------------------------------------------------------------------------------------ job

  @doc "Applies a queued event. `:ok` or `{:error, reason}` (retried by the job)."
  def apply_event(tenant_id, %{"event" => event, "action" => action, "repo" => repo} = args) do
    case live_repo(tenant_id, repo) do
      nil ->
        :ok

      %GithubRepo{} = row ->
        issue = GitHubChannel.issue(args["issue"])
        comment = GitHubChannel.comment(args["comment"])
        result(apply_action(tenant_id, row, event, action, issue, comment))
    end
  end

  def apply_event(_tenant_id, _args), do: :ok

  defp apply_action(tenant_id, _row, "issues", "deleted", %{id: id}, _comment),
    do: GitHubChannel.delete_issue(tenant_id, id)

  defp apply_action(_tenant_id, _row, "issues", "transferred", _issue, _comment), do: :ok

  defp apply_action(tenant_id, row, "issues", "opened", issue, _comment),
    do: GitHubChannel.upsert_issue(tenant_id, row, issue, create_closed: true)

  defp apply_action(tenant_id, row, "issues", _action, issue, _comment),
    do: GitHubChannel.upsert_issue(tenant_id, row, issue)

  defp apply_action(tenant_id, _row, "issue_comment", "deleted", %{id: issue_id}, %{id: comment_id}),
    do: GitHubChannel.delete_comment(tenant_id, issue_id, comment_id)

  defp apply_action(tenant_id, row, "issue_comment", _action, issue, comment),
    do: GitHubChannel.upsert_comment(tenant_id, row, issue, comment)

  defp apply_action(_tenant_id, _row, _event, _action, _issue, _comment), do: :ok

  defp result({:error, %UserError{}}), do: :ok
  defp result({:error, reason}), do: {:error, reason}
  defp result(_), do: :ok

  # A switched-on repository that the app still lists.
  defp live_repo(tenant_id, repo) do
    case GitHubChannel.enabled_repo(tenant_id, repo) do
      %GithubRepo{} = row -> if Repositories.find(tenant_id, row.app_id, row.repo), do: row
      nil -> nil
    end
  end

  # ------------------------------------------------------------------------------------------------ polling

  @doc """
  Abgleich of every switched-on repository of a tenant: backfill pages for new ones, missed events for the others.
  Returns `%{repos: n, more: boolean}`; `more` means a backfill has further pages or a repository was switched on
  while this pass ran (its own job was not queued, as one was running), so the worker runs again soon.
  """
  def sync_tenant(tenant_id) do
    rows = enabled_rows(tenant_id)
    accounts = GithubUserAuth.team_accounts(tenant_id)
    adopt_member_messages(tenant_id, GithubUserAuth.team_logins(tenant_id))

    more =
      Enum.reduce(rows, false, fn row, more ->
        row = if Repositories.find(tenant_id, row.app_id, row.repo), do: row

        case row && sync_repo(tenant_id, row, accounts) do
          :more -> true
          _ -> more
        end
      end)

    %{repos: length(rows), more: more or switched_on_meanwhile?(tenant_id, rows)}
  end

  @doc """
  Messages of GitHub conversations written by the connected accounts `logins` (`%{github_login => user_id}`) that still
  count as messages of a user become messages of the team. Notifies nobody and changes nothing the second time. `:ok`.
  """
  def adopt_member_messages(tenant_id, logins) when is_binary(tenant_id) and is_map(logins),
    do: GitHubChannel.adopt_messages(tenant_id, logins)

  defp enabled_rows(tenant_id),
    do: GithubRepo |> Ash.Query.filter(enabled == true) |> Ash.read!(Tenancy.system_opts(tenant_id))

  defp switched_on_meanwhile?(tenant_id, rows) do
    seen = MapSet.new(rows, & &1.id)

    tenant_id
    |> enabled_rows()
    |> Enum.any?(&(not MapSet.member?(seen, &1.id) and not &1.backfill_complete))
  end

  defp sync_repo(tenant_id, row, accounts) do
    started = DateTime.utc_now()

    with {:ok, token} <- GithubApp.installation_token(tenant_id, row.repo) do
      if row.backfill_complete,
        do: incremental(tenant_id, row, token, accounts, started),
        else: backfill(tenant_id, row, token, accounts, started)
    end
    |> case do
      {:error, %UserError{} = error} ->
        update_row(tenant_id, row, %{last_error: Jason.encode!(%{de: error.de, en: error.en})})
        :error

      other ->
        other
    end
  end

  defp backfill(tenant_id, row, token, accounts, started) do
    opts = [notify: false, accounts: accounts]

    Enum.reduce_while(row.backfill_page..(row.backfill_page + @backfill_pages - 1)//1, :done, fn page, _ ->
      url =
        "https://api.github.com/repos/#{GitHubChannel.path(row.repo)}/issues?" <>
          URI.encode_query(%{state: "open", sort: "created", direction: "asc", per_page: @per_page, page: page})

      case GitHubChannel.get(token, url) do
        {:ok, list} when is_list(list) ->
          for raw <- list, issue = GitHubChannel.issue(raw), not issue.pull_request? do
            with {:ok, %Conversation{}} <- GitHubChannel.upsert_issue(tenant_id, row, issue, opts),
                 do: backfill_comments(tenant_id, row, token, issue, opts)
          end

          if length(list) < @per_page do
            update_row(tenant_id, row, %{backfill_complete: true, synced_at: started, last_error: nil})
            {:halt, :done}
          else
            update_row(tenant_id, row, %{backfill_page: page + 1, last_error: nil})
            {:cont, :more}
          end

        {:error, error} ->
          {:halt, {:error, error}}

        _ ->
          {:halt, :done}
      end
    end)
  end

  defp backfill_comments(tenant_id, row, token, issue, opts) do
    each_page(
      "https://api.github.com/repos/#{GitHubChannel.path(row.repo)}/issues/#{issue.number}/comments",
      token,
      %{},
      fn raw ->
        GitHubChannel.upsert_comment(tenant_id, row, issue, GitHubChannel.comment(raw), opts)
      end
    )
  end

  defp incremental(tenant_id, row, token, accounts, started) do
    since = (row.synced_at || started) |> DateTime.add(-@overlap_s, :second) |> DateTime.to_iso8601()
    opts = [accounts: accounts]
    base = "https://api.github.com/repos/#{GitHubChannel.path(row.repo)}"

    issues =
      each_page("#{base}/issues", token, %{state: "all", since: since, sort: "updated", direction: "asc"}, fn raw ->
        GitHubChannel.upsert_issue(tenant_id, row, GitHubChannel.issue(raw), opts)
      end)

    comments =
      each_page("#{base}/issues/comments", token, %{since: since, sort: "updated", direction: "asc"}, fn raw ->
        with number when is_integer(number) <- issue_number(raw["issue_url"]),
             %Conversation{} = conversation <- conversation_by_number(tenant_id, row.repo, number) do
          GitHubChannel.upsert_comment(tenant_id, row, issue_of(conversation), GitHubChannel.comment(raw), opts)
        end
      end)

    case {issues, comments} do
      {:done, :done} ->
        update_row(tenant_id, row, %{synced_at: started, last_error: nil})
        :done

      {{:error, error}, _} ->
        {:error, error}

      {_, {:error, error}} ->
        {:error, error}

      _ ->
        # Budget used up: the cursor stays, the next run goes over the same span again (idempotent).
        :done
    end
  end

  # Calls `fun` for every element of every page (at most @issue_pages pages). `:done`, `:budget` or `{:error, e}`.
  defp each_page(url, token, query, fun) do
    Enum.reduce_while(1..@issue_pages, :budget, fn page, _ ->
      full = url <> "?" <> URI.encode_query(Map.merge(query, %{per_page: @per_page, page: page}))

      case GitHubChannel.get(token, full) do
        {:ok, list} when is_list(list) ->
          Enum.each(list, fun)
          if length(list) < @per_page, do: {:halt, :done}, else: {:cont, :budget}

        {:error, error} ->
          {:halt, {:error, error}}

        _ ->
          {:halt, :done}
      end
    end)
  end

  defp issue_number(url) when is_binary(url) do
    case Regex.run(~r{/issues/(\d+)$}, url) do
      [_, number] -> String.to_integer(number)
      _ -> nil
    end
  end

  defp issue_number(_), do: nil

  defp conversation_by_number(tenant_id, repo, number) do
    wanted = String.downcase(repo)

    Conversation
    |> Ash.Query.for_read(:read_any)
    |> Ash.Query.filter(channel == "github" and github_issue_number == ^number)
    |> Ash.read!(Tenancy.system_opts(tenant_id))
    |> Enum.find(&(String.downcase(&1.github_repo || "") == wanted))
  end

  # The issue as far as a comment needs it (the conversation exists, so it is never created again).
  defp issue_of(conversation),
    do: %{
      id: conversation.github_issue_id,
      number: conversation.github_issue_number,
      state: conversation.github_state,
      pull_request?: false
    }

  defp update_row(tenant_id, row, attrs) do
    row |> Ash.Changeset.for_update(:update, attrs) |> Ash.update!(Tenancy.system_opts(tenant_id))
    :ok
  end

  # ------------------------------------------------------------------------------------------------ switching

  @doc """
  The GitHub repositories of an app with their inbox switch: `[%{repo, enabled, backfill_complete, synced_at,
  last_error, taken_by}]` (`taken_by`: name of another app that has the repository switched on). Members with access
  to the app.
  """
  def repos(%Actor{} = actor, app_id) do
    rows = GithubRepo |> Ash.read!(Tenancy.opts(actor))
    all = GithubRepo |> Ash.read!(Tenancy.system_opts(actor.tenant_id))

    for entry <- Repositories.list(actor, app_id) do
      key = String.downcase(entry.repo)
      own = Enum.find(rows, &(&1.app_id == app_id and String.downcase(&1.repo) == key))
      other = Enum.find(all, &(&1.enabled and &1.app_id != app_id and String.downcase(&1.repo) == key))

      %{
        repo: entry.repo,
        enabled: !!(own && own.enabled),
        backfill_complete: !!(own && own.backfill_complete),
        synced_at: own && own.synced_at,
        last_error: own && decode_error(own.last_error),
        taken_by: other && app_name(actor.tenant_id, other.app_id)
      }
    end
  end

  defp decode_error(nil), do: nil

  defp decode_error(text) do
    case Jason.decode(text) do
      {:ok, %{"de" => de, "en" => en}} -> UserError.new(de, en)
      _ -> nil
    end
  end

  defp app_name(tenant_id, app_id) do
    case Ash.get(MetriOwl.Reviews.App, app_id, Tenancy.system_opts(tenant_id, not_found_error?: false)) do
      {:ok, %{name: name}} -> name
      _ -> app_id
    end
  end

  @doc """
  Switches the inbox for `repo` of `app_id` on or off (admins). Switching on needs a GitHub App with access to the
  repository, the repository in the app's list and no other app with it switched on; it starts the backfill.
  `{:ok, row}` or `{:error, UserError}`. Audit `support.github_repo_enabled` / `support.github_repo_disabled`.
  """
  def set_repo(%Actor{} = actor, app_id, repo, enabled) when is_boolean(enabled) do
    tenant_id = actor.tenant_id

    with :ok <- admin(actor),
         %{repo: repo} <- Repositories.find(actor, app_id, to_string(repo)) || {:error, unknown_repo()},
         :ok <- if(enabled, do: check_enable(tenant_id, app_id, repo), else: :ok),
         {:ok, row} <- write_switch(actor, app_id, repo, enabled) do
      Audit.log(tenant_id, if(enabled, do: "support.github_repo_enabled", else: "support.github_repo_disabled"),
        entity_type: "app",
        entity_id: app_id,
        actor: actor,
        detail: %{app_id: app_id, repo: repo}
      )

      if enabled and not row.backfill_complete, do: MetriOwl.Workers.SupportGitHubSync.enqueue(tenant_id)
      {:ok, row}
    end
  end

  defp check_enable(tenant_id, app_id, repo) do
    key = String.downcase(repo)

    taken =
      GithubRepo
      |> Ash.Query.filter(enabled == true and app_id != ^app_id)
      |> Ash.read!(Tenancy.system_opts(tenant_id))
      |> Enum.find(&(String.downcase(&1.repo) == key))

    cond do
      taken ->
        name = app_name(tenant_id, taken.app_id)

        {:error,
         UserError.new(
           "#{repo} ist schon bei der App #{name} für den Posteingang eingeschaltet.",
           "#{repo} is already switched on for the inbox of the app #{name}."
         )}

      is_nil(GithubApp.get_config(tenant_id)) ->
        {:error,
         UserError.new(
           "Für GitHub-Issues im Posteingang braucht es eine GitHub App. Richte sie unter GitHub ein.",
           "GitHub issues in the inbox need a GitHub App. Set it up under GitHub."
         )}

      true ->
        case GithubApp.installation_token(tenant_id, repo) do
          {:ok, _} -> :ok
          {:error, %UserError{}} = error -> error
        end
    end
  end

  defp write_switch(actor, app_id, repo, enabled) do
    opts = Tenancy.opts(actor)
    key = String.downcase(repo)

    existing =
      GithubRepo
      |> Ash.read!(Tenancy.system_opts(actor.tenant_id))
      |> Enum.find(&(String.downcase(&1.repo) == key))

    case existing do
      nil ->
        GithubRepo
        |> Ash.Changeset.for_create(:create, %{app_id: app_id, repo: repo, enabled: enabled})
        |> Ash.create(opts)

      %{app_id: ^app_id} = row ->
        row |> Ash.Changeset.for_update(:update, %{enabled: enabled}) |> Ash.update(opts)

      row ->
        # Moves to this app (it was switched off at the other one): starts over with a backfill.
        row
        |> Ash.Changeset.for_update(:update, %{
          app_id: app_id,
          enabled: enabled,
          backfill_complete: false,
          backfill_page: 1,
          synced_at: nil
        })
        |> Ash.update(Tenancy.system_opts(actor.tenant_id))
    end
    |> case do
      {:ok, row} -> {:ok, row}
      {:error, error} -> {:error, MetriOwl.Support.Team.to_user_error(error)}
    end
  end

  # ------------------------------------------------------------------------------------------------ guards

  @doc """
  `:ok` when the team can answer or change the status of a GitHub conversation through GitHub, else
  `{:error, :repo_off}` (switched off, gone from the app or another app).
  """
  def writable(tenant_id, %Conversation{channel: "github"} = conversation) do
    case live_repo(tenant_id, conversation.github_repo) do
      %GithubRepo{app_id: app_id} when app_id == conversation.app_id -> :ok
      _ -> {:error, :repo_off}
    end
  end

  def writable(_tenant_id, _conversation), do: :ok

  @doc "The error of a switched-off repository."
  def repo_off_error,
    do:
      UserError.new(
        "Das Repository ist nicht mehr mit dem Posteingang verbunden. Das Gespräch kann nur noch gelesen werden.",
        "The repository is no longer connected to the inbox. The conversation can only be read."
      )

  defp admin(actor) do
    if Actor.admin?(actor),
      do: :ok,
      else: {:error, UserError.new("Das dürfen nur Admins.", "Only admins can do this.")}
  end

  defp unknown_repo,
    do:
      UserError.new(
        "Dieses Repository ist bei der App nicht hinterlegt.",
        "This repository is not listed for the app."
      )

  # ------------------------------------------------------------------------------------------------ rollback

  @doc """
  Maintenance before a code rollback (design of `add-github-issues-inbox`): deletes every GitHub conversation of a
  tenant with its messages and read states, the repository switches and the built-in feedback source
  `support_github` with its items. Needs only the repo (no Oban, no PubSub), so it runs with
  `bin/metriowl eval` (see `docs/inventory/support.md`). Writes `support.github_conversations_purged` with the counts.
  Returns `{:ok, %{conversations: n, repos: n, feedback_sources: n}}`.
  """
  def purge_tenant(tenant_id) when is_binary(tenant_id) do
    counts =
      MetriOwl.Insights.SQL.run(tenant_id, fn ->
        %{num_rows: conversations} =
          MetriOwl.Repo.query!("DELETE FROM support_conversations WHERE channel = 'github'", [])

        %{num_rows: repos} = MetriOwl.Repo.query!("DELETE FROM support_github_repos", [])

        %{num_rows: sources} =
          MetriOwl.Repo.query!("DELETE FROM feedback_sources WHERE kind = 'support_github'", [])

        %{conversations: conversations, repos: repos, feedback_sources: sources}
      end)

    Audit.log(tenant_id, "support.github_conversations_purged",
      entity_type: "tenant",
      entity_id: tenant_id,
      actor: Actor.system("maintenance"),
      detail: counts
    )

    {:ok, counts}
  end
end
