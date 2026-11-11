defmodule ReviewRelay.Settings.IssueSync do
  @moduledoc """
  Development-issue integrations (port of `src/lib/issue-sync.ts`): GitHub (GitHub App or PAT), Jira (REST v3,
  task with ADF description) and Linear (GraphQL `issueCreate`). Issue states are synced back every 15 minutes;
  failing links still get `last_synced_at` bumped, so they back off instead of starving all other links.
  """

  require Ash.Query
  alias ReviewRelay.{Crypto, ExternalHTTP, Tenancy, UserError}
  alias ReviewRelay.Reviews.{App, Review}
  alias ReviewRelay.Settings.{GithubApp, IssueIntegration, IssueLink}

  @providers ~w(github jira linear)

  def list(tenant_id, app_id \\ nil) do
    IssueIntegration
    |> then(fn q -> if app_id, do: Ash.Query.filter(q, app_id == ^app_id), else: q end)
    |> Ash.Query.sort(name: :asc)
    |> Ash.read!(Tenancy.system_opts(tenant_id))
  end

  @doc """
  Saves an integration. `input`: `id`, `app_id`, `provider`, `name`, `base_url`, `project_key`, `repo`, `team_id`,
  `token`, `enabled`. Returns `{:ok, id}` or `{:error, %UserError{}}`.
  """
  def save(tenant_id, actor, input) do
    id = blank(input[:id])
    existing = if id, do: get(tenant_id, id)
    # The provider of an existing integration is fixed: its token and issue links belong to that provider.
    provider = if existing, do: existing.provider, else: to_string(input[:provider] || "github")
    name = String.trim(to_string(input[:name] || ""))
    base_url = blank(input[:base_url])
    repo = blank(input[:repo])
    token = blank(input[:token])
    app_id = to_string(input[:app_id] || "")
    app_only = provider == "github" and GithubApp.get_config(tenant_id) != nil

    with :ok <-
           check(
             is_nil(id) or existing != nil,
             "Die Integration wurde nicht gefunden.",
             "The integration was not found."
           ),
         :ok <- check(provider in @providers, "Unbekannter Anbieter.", "Unknown provider."),
         :ok <-
           check(
             app_exists?(tenant_id, app_id),
             "Die ausgewählte App existiert nicht mehr.",
             "The selected app no longer exists."
           ),
         :ok <- check(name != "", "Bitte einen Namen eingeben.", "Please enter a name."),
         :ok <- check_provider(provider, base_url, repo),
         :ok <-
           check(
             existing != nil or token != nil or app_only,
             "Bitte einen Token angeben.",
             "Please enter a token."
           ) do
      token_enc =
        cond do
          token -> Crypto.encrypt_secret(tenant_id, token)
          is_nil(existing) and app_only -> Crypto.encrypt_secret(tenant_id, GithubApp.token_sentinel())
          true -> nil
        end

      attrs = %{
        app_id: app_id,
        provider: provider,
        name: name,
        base_url: base_url,
        project_key: blank(input[:project_key]),
        repo: repo,
        team_id: blank(input[:team_id]),
        enabled: input[:enabled] != false
      }

      opts = Tenancy.opts(actor)

      result =
        if existing do
          attrs = if token_enc, do: Map.put(attrs, :token_encrypted, token_enc), else: attrs
          existing |> Ash.Changeset.for_update(:update, attrs) |> Ash.update(opts)
        else
          IssueIntegration
          |> Ash.Changeset.for_create(:create, Map.put(attrs, :token_encrypted, token_enc))
          |> Ash.create(opts)
        end

      with {:ok, row} <- result do
        ReviewRelay.Audit.log(tenant_id, "operations.issue_integration_saved",
          entity_type: "issue_integration",
          entity_id: row.id,
          actor: actor
        )

        {:ok, row.id}
      end
    end
  end

  @doc "Number of issue links (on reviews, feature requests and known issues) that use the integration."
  def link_count(tenant_id, integration_id) do
    IssueLink
    |> Ash.Query.filter(integration_id == ^integration_id)
    |> Ash.count!(Tenancy.system_opts(tenant_id))
  end

  @doc """
  Deletes an integration that no review is linked to. Returns `{:ok, name}` or `{:error, %UserError{}}`; an
  integration with links is kept (deleting it would remove the issue links from the reviews) and can be disabled.
  """
  def delete(tenant_id, actor, id) do
    case get(tenant_id, to_string(id)) do
      nil ->
        {:error, UserError.new("Die Integration wurde nicht gefunden.", "The integration was not found.")}

      row ->
        case link_count(tenant_id, row.id) do
          0 ->
            with :ok <- Ash.destroy(row, Tenancy.opts(actor)) do
              ReviewRelay.Audit.log(tenant_id, "operations.issue_integration_deleted",
                entity_type: "issue_integration",
                entity_id: row.id,
                actor: actor,
                detail: %{name: row.name}
              )

              {:ok, row.name}
            end

          links ->
            {:error,
             UserError.new(
               "„#{row.name}“ ist mit #{links} Ticket(s) verknüpft und kann nicht gelöscht werden. Deaktiviere die Integration stattdessen – die Verknüpfungen an den Reviews bleiben so erhalten.",
               "“#{row.name}” is linked to #{links} issue(s) and cannot be deleted. Disable the integration instead – this keeps the links on the reviews."
             )}
        end
    end
  end

  defp check_provider("jira", nil, _),
    do: {:error, UserError.new("Bitte die Jira-Basis-URL angeben.", "Please enter the Jira base URL.")}

  defp check_provider("jira", base_url, _), do: validate_url(base_url, "Jira Base URL")

  defp check_provider("github", _, nil),
    do:
      {:error,
       UserError.new(
         "Bitte das GitHub-Repository angeben (owner/repository).",
         "Please enter the GitHub repository (owner/repository)."
       )}

  defp check_provider("github", _, repo) when is_binary(repo) do
    check(
      GithubApp.valid_repo?(repo),
      "Ungültiges GitHub-Repository. Erwartet wird owner/repository.",
      "Invalid GitHub repository. Expected owner/repository."
    )
  end

  defp check_provider("linear", base_url, _) when is_binary(base_url), do: validate_url(base_url, "Linear API URL")
  defp check_provider(_, _, _), do: :ok

  defp validate_url(url, label) do
    case ExternalHTTP.validate_external_http_url(url, label) do
      {:ok, _} -> :ok
      error -> error
    end
  end

  defp check(true, _de, _en), do: :ok
  defp check(_, de, en), do: {:error, UserError.new(de, en)}

  defp get(tenant_id, id) do
    case Ash.get(IssueIntegration, id, Tenancy.system_opts(tenant_id, not_found_error?: false)) do
      {:ok, row} -> row
      _ -> nil
    end
  end

  defp app_exists?(_tenant_id, ""), do: false

  defp app_exists?(tenant_id, app_id),
    do: match?({:ok, %App{}}, Ash.get(App, app_id, Tenancy.system_opts(tenant_id, not_found_error?: false)))

  # ------------------------------------------------------------------------------------------------- create

  @doc "Creates an issue from a review. Returns `{:ok, link}` or `{:error, %UserError{}}`."
  def create_from_review(tenant_id, actor, review_or_id, integration_id) do
    opts = Tenancy.system_opts(tenant_id)

    with %IssueIntegration{enabled: true} = i <- get(tenant_id, to_string(integration_id)) || :not_found,
         %Review{} = review <- load_review(tenant_id, review_or_id),
         true <- review.app_id == i.app_id,
         :ok <- can_access(actor, review.app_id),
         app = Ash.get!(App, review.app_id, opts),
         {title, body} = issue_text(review, app),
         {:ok, created} <- create(tenant_id, i, title, body) do
      link =
        IssueLink
        |> Ash.Changeset.for_create(:create, %{
          review_id: review.id,
          integration_id: i.id,
          external_id: created.external_id,
          external_key: created.key,
          external_url: if(created.url == "", do: nil, else: created.url),
          state: created.state,
          last_synced_at: DateTime.utc_now()
        })
        |> Ash.create!(opts)

      ReviewRelay.Audit.log(tenant_id, "review.issue_created",
        entity_type: "review",
        entity_id: review.id,
        actor: actor,
        detail: %{integrationId: i.id, key: created.key}
      )

      {:ok, link}
    else
      {:error, %UserError{}} = error ->
        error

      :not_found ->
        {:error,
         UserError.new("Issue-Integration nicht gefunden oder deaktiviert.", "Issue integration not found or disabled.")}

      %IssueIntegration{} ->
        {:error,
         UserError.new("Issue-Integration nicht gefunden oder deaktiviert.", "Issue integration not found or disabled.")}

      _ ->
        {:error,
         UserError.new(
           "Review gehört nicht zur konfigurierten App.",
           "The review does not belong to the configured app."
         )}
    end
  end

  @doc false
  def issue_text(review, app) do
    title = "[Review #{review.rating}★] " <> String.slice(review.title || review.body || "App feedback", 0, 160)

    body =
      [
        "ReviewRelay review #{review.id}",
        "App: #{app.name}",
        review.app_version && "Version: #{review.app_version}",
        review.territory && "Territory: #{review.territory}",
        "Rating: #{review.rating}/5",
        "Title: #{review.title || "—"}",
        "Review:\n#{review.body || "—"}",
        "ReviewRelay path: /reviews/#{review.id}"
      ]
      |> Enum.reject(&(&1 in [nil, false, ""]))
      |> Enum.join("\n\n")

    {title, body}
  end

  defp create(tenant_id, %{provider: "github"} = i, title, body) do
    with :ok <- present(i.repo, "GitHub repo missing"),
         {:ok, token} <- GithubApp.auth_token(tenant_id, i.repo, i.token_encrypted),
         {:ok, response} <-
           ExternalHTTP.request(:post, "https://api.github.com/repos/#{i.repo}/issues",
             headers: github_headers(token),
             json: %{title: title, body: body},
             label: "GitHub API"
           ),
         {:ok, r} <- ok_json(response, "GitHub") do
      {:ok,
       %{
         external_id: to_string(r["id"]),
         key: to_string(r["number"]),
         url: to_string(r["html_url"] || ""),
         state: to_string(r["state"] || "open")
       }}
    end
  end

  defp create(tenant_id, %{provider: "jira"} = i, title, body) do
    with :ok <- present(i.base_url && i.project_key, "Jira base URL/project missing"),
         base = String.trim_trailing(i.base_url, "/"),
         {:ok, response} <-
           ExternalHTTP.request(:post, base <> "/rest/api/3/issue",
             headers: [{"authorization", auth_header(token(tenant_id, i))}, {"accept", "application/json"}],
             json: %{
               fields: %{
                 project: %{key: i.project_key},
                 summary: String.slice(title, 0, 255),
                 issuetype: %{name: "Task"},
                 description: %{
                   type: "doc",
                   version: 1,
                   content: [%{type: "paragraph", content: [%{type: "text", text: String.slice(body, 0, 30_000)}]}]
                 }
               }
             },
             label: "Jira API"
           ),
         {:ok, r} <- ok_json(response, "Jira") do
      key = to_string(r["key"])

      {:ok,
       %{external_id: to_string(r["id"]), key: key, url: "#{base}/browse/#{URI.encode_www_form(key)}", state: "open"}}
    end
  end

  defp create(tenant_id, i, title, body) do
    with :ok <- present(i.team_id, "Linear team ID missing"),
         {:ok, data} <-
           linear(
             tenant_id,
             i,
             "mutation Create($input: IssueCreateInput!){issueCreate(input:$input){success issue{id identifier url state{name}}}}",
             %{
               input: %{
                 teamId: i.team_id,
                 title: String.slice(title, 0, 255),
                 description: String.slice(body, 0, 30_000)
               }
             }
           ),
         %{} = r <- get_in(data, ["issueCreate", "issue"]) || {:error, plain("Linear did not create issue")} do
      {:ok,
       %{
         external_id: to_string(r["id"]),
         key: to_string(r["identifier"] || r["id"]),
         url: to_string(r["url"] || ""),
         state: to_string(get_in(r, ["state", "name"]) || "open")
       }}
    end
  end

  defp linear(tenant_id, i, query, variables) do
    url = i.base_url || "https://api.linear.app/graphql"

    with {:ok, response} <-
           ExternalHTTP.request(:post, url,
             headers: [{"authorization", auth_header(token(tenant_id, i))}],
             json: %{query: query, variables: variables},
             label: "Linear API"
           ),
         {:ok, data} <- ok_json(response, "Linear") do
      case data do
        %{"errors" => [first | _]} -> {:error, plain("Linear: " <> to_string(first["message"] || "GraphQL error"))}
        %{"data" => data} -> {:ok, data}
        _ -> {:ok, %{}}
      end
    end
  end

  # ------------------------------------------------------------------------------------------------- sync

  @doc "State sync of links not synced for 15 min (max `limit`, 1..500)."
  def sync(tenant_id, limit \\ 100) do
    opts = Tenancy.system_opts(tenant_id)
    cutoff = DateTime.add(DateTime.utc_now(), -15 * 60, :second)
    integrations = IssueIntegration |> Ash.Query.filter(enabled == true) |> Ash.read!(opts) |> Map.new(&{&1.id, &1})
    ids = Map.keys(integrations)

    IssueLink
    |> Ash.Query.filter(integration_id in ^ids and (is_nil(last_synced_at) or last_synced_at <= ^cutoff))
    |> Ash.Query.sort(updated_at: :asc)
    |> Ash.Query.limit(limit |> max(1) |> min(500))
    |> Ash.read!(opts)
    |> Enum.reduce(%{checked: 0, changed: 0, failed: 0}, fn link, acc ->
      case sync_link(tenant_id, Map.fetch!(integrations, link.integration_id), link) do
        {:ok, state, url} ->
          link
          |> Ash.Changeset.for_update(:update, %{
            state: state,
            external_url: if(url in [nil, ""], do: link.external_url, else: url),
            last_synced_at: DateTime.utc_now()
          })
          |> Ash.update!(opts)

          %{acc | checked: acc.checked + 1, changed: acc.changed + if(state != link.state, do: 1, else: 0)}

        {:error, _} ->
          link |> Ash.Changeset.for_update(:update, %{last_synced_at: DateTime.utc_now()}) |> Ash.update!(opts)
          %{acc | failed: acc.failed + 1}
      end
    end)
  end

  defp sync_link(tenant_id, %{provider: "github"} = i, link) do
    with :ok <- present(i.repo, "GitHub repo missing"),
         {:ok, token} <- GithubApp.auth_token(tenant_id, i.repo, i.token_encrypted),
         {:ok, response} <-
           ExternalHTTP.request(
             :get,
             "https://api.github.com/repos/#{i.repo}/issues/#{URI.encode_www_form(to_string(link.external_key))}",
             headers: github_headers(token),
             label: "GitHub API"
           ),
         {:ok, r} <- ok_json(response, "GitHub") do
      {:ok, to_string(r["state"] || "open"), to_string(r["html_url"] || link.external_url || "")}
    end
  end

  defp sync_link(tenant_id, %{provider: "jira"} = i, link) do
    base = String.trim_trailing(to_string(i.base_url), "/")
    key = URI.encode_www_form(to_string(link.external_key))

    with {:ok, response} <-
           ExternalHTTP.request(:get, "#{base}/rest/api/3/issue/#{key}?fields=status",
             headers: [{"authorization", auth_header(token(tenant_id, i))}, {"accept", "application/json"}],
             label: "Jira API"
           ),
         {:ok, r} <- ok_json(response, "Jira") do
      {:ok, to_string(get_in(r, ["fields", "status", "name"]) || link.state || "open"), "#{base}/browse/#{key}"}
    end
  end

  defp sync_link(tenant_id, i, link) do
    with {:ok, data} <-
           linear(tenant_id, i, "query Issue($id:String!){issue(id:$id){id identifier url state{name type}}}", %{
             id: link.external_id
           }) do
      {:ok, to_string(get_in(data, ["issue", "state", "name"]) || link.state || "open"),
       to_string(get_in(data, ["issue", "url"]) || link.external_url || "")}
    end
  end

  @doc "Issue links of a review with integration name and provider."
  def links_for_review(tenant_id, review_id) do
    opts = Tenancy.system_opts(tenant_id)
    integrations = IssueIntegration |> Ash.read!(opts) |> Map.new(&{&1.id, &1})

    IssueLink
    |> Ash.Query.filter(review_id == ^review_id)
    |> Ash.Query.sort(created_at: :desc)
    |> Ash.read!(opts)
    |> Enum.map(fn link ->
      i = Map.get(integrations, link.integration_id)
      link |> Map.from_struct() |> Map.merge(%{integration_name: i && i.name, provider: i && i.provider})
    end)
  end

  # ------------------------------------------------------------------------------------------------- helpers

  defp token(tenant_id, i), do: Crypto.decrypt_secret_or_nil(tenant_id, i.token_encrypted) || ""

  defp auth_header(token) do
    if Regex.match?(~r/^(Bearer|Basic|token)\s/i, token), do: token, else: "Bearer " <> token
  end

  defp github_headers(token) do
    [{"authorization", auth_header(token)} | GithubApp.headers(nil)]
  end

  defp ok_json(%{status: status} = response, label) when status in 200..299 do
    case ExternalHTTP.json(response, "#{label} response") do
      {:ok, %{} = map} -> {:ok, map}
      {:ok, _} -> {:ok, %{}}
      error -> error
    end
  end

  defp ok_json(response, label) do
    detail = ExternalHTTP.upstream_error_detail(response)
    {:error, plain("#{label} #{response.status}: " <> if(detail == "", do: "-", else: detail))}
  end

  defp present(value, _message) when value not in [nil, "", false], do: :ok
  defp present(_, message), do: {:error, plain(message)}

  defp plain(text), do: UserError.new(text, text)

  defp load_review(tenant_id, %Review{id: id}), do: load_review(tenant_id, id)

  defp load_review(tenant_id, id) when is_binary(id) do
    case Ash.get(Review, id, Tenancy.system_opts(tenant_id, not_found_error?: false)) do
      {:ok, review} -> review
      _ -> nil
    end
  end

  defp load_review(_, _), do: nil

  defp can_access(nil, _), do: :ok
  defp can_access(%ReviewRelay.Actor{kind: :system}, _), do: :ok

  defp can_access(actor, app_id) do
    if ReviewRelay.Actor.can_access_app?(actor, app_id),
      do: :ok,
      else: {:error, UserError.new("Kein Zugriff auf diese App.", "No access to this app.")}
  end

  defp blank(nil), do: nil

  defp blank(value) do
    case String.trim(to_string(value)) do
      "" -> nil
      v -> v
    end
  end
end
