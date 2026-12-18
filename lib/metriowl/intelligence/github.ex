defmodule MetriOwl.Intelligence.GitHub do
  @moduledoc """
  GitHub REST calls for one repository of an app (incidents, known issues, feature requests). The repository is
  chosen by the caller: for a new issue `target/3` (the requested repository of the app or its default), for an
  existing issue the repository stored on the record (change `add-multiple-github-repos`). Auth: the installation
  token / PAT from `MetriOwl.Settings.Integrations.github_token/4` first, the PAT of the app's entry for the
  repository only as fallback. HTTP only through `MetriOwl.ExternalHTTP.vendor_request/3`.
  """

  alias MetriOwl.{ExternalHTTP, UserError}
  alias MetriOwl.Reviews.Repositories

  @doc """
  Repository for a new issue of `app`: `requested` (must be one of the app's repositories) or the default one.
  Returns `{:ok, "owner/name"}` or `{:error, %UserError{}}`.
  """
  def target(tenant_id, app, requested \\ nil), do: Repositories.resolve(tenant_id, app.id, requested)

  @doc """
  Repository of an existing issue: the stored `github_repo` of the record, for older records without one the
  app's default repository. Returns `{:ok, repo}` or `{:error, %UserError{}}`.
  """
  def stored_target(tenant_id, app, %{github_repo: repo}) when is_binary(repo) and repo != "" do
    if Repositories.valid_repo?(repo), do: {:ok, repo}, else: target(tenant_id, app)
  end

  def stored_target(tenant_id, app, _record), do: target(tenant_id, app)

  @doc """
  JSON request against `https://api.github.com/repos/<repo><path>` for `repo` of `app`. Returns `{:ok, map}` or
  `{:error, %UserError{}}`.
  """
  def request(tenant_id, app, repo, method, path, body \\ nil, api_version \\ "2026-03-10") do
    with {:ok, repo} <- repo(repo),
         {:ok, token} <- token(tenant_id, app, repo) do
      headers = [
        {"authorization", "Bearer " <> token},
        {"accept", "application/vnd.github+json"},
        {"x-github-api-version", api_version},
        {"user-agent", "MetriOwl"}
      ]

      opts = [headers: headers, label: "GitHub", max_body: 2 * 1024 * 1024]
      opts = if body, do: Keyword.put(opts, :json, body), else: opts

      case ExternalHTTP.vendor_request(method, "https://api.github.com/repos/#{repo}#{path}", opts) do
        {:ok, %{status: status} = response} when status in 200..299 ->
          ExternalHTTP.json(response, "GitHub")

        {:ok, %{status: status} = response} ->
          detail = ExternalHTTP.upstream_error_detail(response)
          suffix = if detail == "", do: "", else: ": " <> detail

          {:error,
           UserError.new(
             "GitHub-Anfrage fehlgeschlagen (HTTP #{status})#{suffix}",
             "GitHub request failed (HTTP #{status})#{suffix}"
           )}

        {:error, _} = error ->
          error
      end
    end
  end

  defp repo(repo) do
    if Repositories.valid_repo?(repo), do: {:ok, repo}, else: {:error, Repositories.no_repository()}
  end

  defp token(tenant_id, app, repo) do
    [owner, name] = String.split(repo, "/", parts: 2)
    pat = Repositories.personal_access_token(tenant_id, app.id, repo)

    case MetriOwl.Intelligence.Util.contract(MetriOwl.Settings.Integrations).github_token(
           tenant_id,
           owner,
           name,
           app.id
         ) do
      {:ok, token} when is_binary(token) and token != "" -> {:ok, token}
      {:error, %UserError{}} = error when is_nil(pat) -> error
      _ when is_binary(pat) -> {:ok, pat}
      _ -> {:error, no_token()}
    end
  end

  defp no_token,
    do:
      UserError.new(
        "Keine GitHub App eingerichtet und kein persönlicher Zugriffstoken (PAT) hinterlegt.",
        "No GitHub App is set up and no Personal Access Token (PAT) is stored."
      )
end
