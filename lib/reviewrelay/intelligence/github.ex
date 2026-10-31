defmodule ReviewRelay.Intelligence.GitHub do
  @moduledoc """
  GitHub REST calls for an app's configured repository (incidents, known issues, feature requests). Auth like
  `githubAuthTokenForRepo`: the installation token / PAT from `ReviewRelay.Settings.Integrations.github_token/3` first,
  the app's own Personal Access Token only as fallback. HTTP only through `ReviewRelay.ExternalHTTP.vendor_request/3`.
  """

  alias ReviewRelay.{ExternalHTTP, UserError}

  @repo ~r/^[A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+$/
  @sentinel "github-app"

  @doc "JSON request against `https://api.github.com/repos/<repo><path>`. Returns `{:ok, map}` or `{:error, %UserError{}}`."
  def request(tenant_id, app, method, path, body \\ nil, api_version \\ "2026-03-10") do
    with {:ok, repo} <- repo(app),
         {:ok, token} <- token(tenant_id, app, repo) do
      headers = [
        {"authorization", "Bearer " <> token},
        {"accept", "application/vnd.github+json"},
        {"x-github-api-version", api_version},
        {"user-agent", "ReviewRelay"}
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

  defp repo(%{github_repo: repo}) when is_binary(repo) do
    if Regex.match?(@repo, repo), do: {:ok, repo}, else: repo(nil)
  end

  defp repo(_),
    do:
      {:error,
       UserError.new(
         "Für diese App ist kein gültiges GitHub-Repository konfiguriert.",
         "No valid GitHub repository is configured for this app."
       )}

  defp token(tenant_id, app, repo) do
    [owner, name] = String.split(repo, "/", parts: 2)
    pat = personal_access_token(tenant_id, app)

    case ReviewRelay.Intelligence.Util.contract(ReviewRelay.Settings.Integrations).github_token(tenant_id, owner, name) do
      {:ok, token} when is_binary(token) and token != "" -> {:ok, token}
      {:error, %UserError{}} = error when is_nil(pat) -> error
      _ when is_binary(pat) -> {:ok, pat}
      _ -> {:error, no_token()}
    end
  end

  defp personal_access_token(tenant_id, %{github_token_encrypted: encrypted}) when is_binary(encrypted) do
    case ReviewRelay.Crypto.decrypt_secret_or_nil(tenant_id, encrypted) do
      @sentinel -> nil
      value -> value
    end
  end

  defp personal_access_token(_tenant_id, _app), do: nil

  defp no_token,
    do:
      UserError.new(
        "Keine GitHub App eingerichtet und kein persönlicher Zugriffstoken (PAT) hinterlegt.",
        "No GitHub App is set up and no Personal Access Token (PAT) is stored."
      )
end
