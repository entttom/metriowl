defmodule MetriOwl.Settings.GithubApp do
  @moduledoc """
  GitHub App per tenant (port of `src/lib/github-app.ts`).

  * Registration via GitHub's App Manifest flow: the manifest form carries a signed state
    `b64url(JSON{tenantId, userId, exp: +60 min, nonce})` "." `b64url(HMAC-SHA256(session secret,
    "github-app-manifest:v1:" <> payload))` (`MetriOwl.Crypto.session_hmac/1`).
  * The callback converts the code (`POST /app-manifests/{code}/conversions`) and stores app id, client id, slug,
    name, owner and the private key (encrypted, `v2t.`).
  * Installation tokens: RS256 JWT (iat −60 s, exp +9 min, iss = client id) → `/repos/{owner}/{repo}/installation`
    → `/app/installations/{id}/access_tokens` (repository-scoped, `issues: write`), cached until 60 s before expiry.
  * A personal access token per app or issue integration is the fallback (`"github-app"` is the sentinel for
    "use the GitHub App").
  * Change `add-github-issues-inbox`: the manifest carries the webhook (`/api/github-app/webhook/<tenant>`, events
    `issues` and `issue_comment`) and the callback address of the user authorization; the conversion keeps the client
    secret and the webhook secret (encrypted). Retrofitting an existing app: `MetriOwl.Settings.GithubWebhookSetup`.
  """

  alias MetriOwl.{Crypto, ExternalHTTP, Tenancy, UserError}
  alias MetriOwl.Settings.{GithubAppConfig, GithubWebhookSetup, TokenCache}

  @api_version "2026-03-10"
  @sentinel "github-app"

  def api_version, do: @api_version
  def token_sentinel, do: @sentinel

  def get_config(tenant_id) do
    case Ash.get(GithubAppConfig, 1, Tenancy.system_opts(tenant_id, not_found_error?: false)) do
      {:ok, config} -> config
      _ -> nil
    end
  end

  def save_config(tenant_id, input) do
    now = DateTime.utc_now()

    attrs = %{
      app_id: input.app_id,
      client_id: input.client_id,
      slug: input.slug,
      name: input[:name],
      owner_login: input[:owner_login],
      private_key_encrypted: Crypto.encrypt_secret(tenant_id, input.private_key_pem),
      updated_at: now
    }

    attrs =
      Enum.reduce([client_secret: :client_secret_encrypted, webhook_secret: :webhook_secret_encrypted], attrs, fn
        {key, column}, acc ->
          case input[key] do
            value when is_binary(value) and value != "" -> Map.put(acc, column, Crypto.encrypt_secret(tenant_id, value))
            _ -> acc
          end
      end)

    result =
      case get_config(tenant_id) do
        nil ->
          GithubAppConfig
          |> Ash.Changeset.for_create(:create, Map.merge(attrs, %{id: 1, created_at: now}))
          |> Ash.create(Tenancy.system_opts(tenant_id))

        existing ->
          existing |> Ash.Changeset.for_update(:update, attrs) |> Ash.update(Tenancy.system_opts(tenant_id))
      end

    TokenCache.clear(tenant_id)
    result
  end

  def remove_config(tenant_id, actor) do
    case get_config(tenant_id) do
      nil -> :ok
      config -> Ash.destroy!(config, Tenancy.opts(actor))
    end

    TokenCache.clear(tenant_id)
    # The user connections were granted to this app; they are worthless (and secrets) without it.
    MetriOwl.Settings.GithubUserAuth.delete_all(tenant_id)

    MetriOwl.Audit.log(tenant_id, "github_app.disconnected",
      entity_type: "github_app",
      entity_id: "tenant",
      actor: actor
    )

    :ok
  end

  def install_url(nil), do: nil
  def install_url(%{slug: slug}), do: "https://github.com/apps/#{URI.encode_www_form(slug)}/installations/new"

  @doc "Valid `owner/repo` (no `.`/`..` segments, which URL parsing would resolve as path traversal)."
  def valid_repo?(repo) when is_binary(repo) do
    Regex.match?(~r/^[A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+$/, repo) and
      not Enum.any?(String.split(repo, "/"), &(&1 in [".", ".."]))
  end

  def valid_repo?(_), do: false

  # ------------------------------------------------------------------------------------------------- manifest

  @doc """
  App manifest for the registration form. With an `https` origin it carries the webhook of the tenant (events
  `issues`, `issue_comment`) and the callback address of the user authorization (change `add-github-issues-inbox`);
  GitHub refuses webhook addresses it cannot reach, so a plain-HTTP development origin leaves them out.
  """
  def manifest(tenant_id, origin) do
    suffix = tenant_id |> String.replace("-", "") |> String.slice(0, 8) |> String.downcase()

    hooks =
      if String.starts_with?(origin, "https://") do
        %{
          hook_attributes: %{url: GithubWebhookSetup.webhook_url(tenant_id, origin), active: true},
          default_events: GithubWebhookSetup.events(),
          callback_urls: [GithubWebhookSetup.callback_url(origin)]
        }
      else
        %{default_events: []}
      end

    Map.merge(
      %{
        name: "MetriOwl-#{suffix}",
        url: origin,
        redirect_url: "#{origin}/api/github-app/manifest/callback",
        setup_url: "#{origin}/github?github_setup=1",
        setup_on_update: true,
        description: "MetriOwl GitHub integration for creating and tracking issues from app reviews.",
        public: true,
        request_oauth_on_install: false,
        default_permissions: %{issues: "write"}
      },
      hooks
    )
  end

  def create_state(tenant_id, user_id, now_ms \\ System.system_time(:millisecond)) do
    payload =
      %{tenantId: tenant_id, userId: user_id, exp: now_ms + 60 * 60_000, nonce: Crypto.random_token(16)}
      |> Jason.encode!()
      |> Base.url_encode64(padding: false)

    payload <> "." <> signature(payload)
  end

  def verify_state(token, tenant_id, user_id, now_ms \\ System.system_time(:millisecond))

  def verify_state(token, tenant_id, user_id, now_ms) when is_binary(token) do
    with [payload, supplied] <- String.split(token, ".", parts: 2),
         true <- Crypto.secure_compare(signature(payload), supplied),
         {:ok, json} <- Base.url_decode64(payload, padding: false),
         {:ok, %{"tenantId" => ^tenant_id, "userId" => ^user_id, "exp" => exp, "nonce" => nonce}} <- Jason.decode(json),
         true <- is_integer(exp) and exp > now_ms and is_binary(nonce) and nonce != "" do
      true
    else
      _ -> false
    end
  end

  def verify_state(_, _, _, _), do: false

  @doc """
  Verifies the state and marks it as used (security review finding 13): a state is accepted once. The used nonce is
  remembered in `revoked_sessions` (hashed, until the state would expire anyway); a second insert of the same key
  fails on the primary key, so parallel callbacks cannot both pass.
  """
  def consume_state(token, tenant_id, user_id, now_ms \\ System.system_time(:millisecond)) do
    with true <- verify_state(token, tenant_id, user_id, now_ms),
         [payload, _] <- String.split(token, ".", parts: 2),
         {:ok, json} <- Base.url_decode64(payload, padding: false),
         {:ok, %{"nonce" => nonce, "exp" => exp}} <- Jason.decode(json),
         {:ok, _} <-
           MetriOwl.Control.RevokedSession
           |> Ash.Changeset.for_create(:create, %{
             jti_hash: Crypto.sha256_hex("metriowl-github-state:" <> nonce),
             expires_at: DateTime.from_unix!(exp, :millisecond)
           })
           |> Ash.create(actor: MetriOwl.Actor.system()) do
      true
    else
      _ -> false
    end
  end

  defp signature(payload),
    do: Crypto.session_hmac("github-app-manifest:v1:" <> payload) |> Base.url_encode64(padding: false)

  @doc "Exchanges the manifest code for the app credentials and stores them."
  def convert_manifest(tenant_id, code) do
    url = "https://api.github.com/app-manifests/#{URI.encode_www_form(code)}/conversions"

    with {:ok, %{status: status} = response} <-
           ExternalHTTP.vendor_request(:post, url, headers: headers(nil), max_body: 1024 * 1024),
         :ok <- ok_status(status, response, "GitHub"),
         {:ok, %{"id" => id, "client_id" => client_id, "slug" => slug, "pem" => pem} = result}
         when is_integer(id) and is_binary(client_id) and is_binary(slug) and is_binary(pem) <-
           ExternalHTTP.json(response, "GitHub response") do
      save_config(tenant_id, %{
        app_id: id,
        client_id: client_id,
        slug: slug,
        name: result["name"] || slug,
        owner_login: get_in(result, ["owner", "login"]),
        private_key_pem: pem,
        client_secret: result["client_secret"],
        webhook_secret: result["webhook_secret"]
      })
    else
      {:error, %UserError{}} = error ->
        error

      _ ->
        {:error,
         UserError.new(
           "GitHub hat unvollständige App-Zugangsdaten zurückgegeben.",
           "GitHub returned incomplete app credentials."
         )}
    end
  end

  # ------------------------------------------------------------------------------------------------- tokens

  @doc "RS256 JWT of the app (iat −60 s, exp +9 min)."
  def app_jwt(tenant_id, config, now \\ System.system_time(:second)) do
    with {:ok, pem} <- Crypto.decrypt_secret(tenant_id, config.private_key_encrypted),
         [entry | _] <- :public_key.pem_decode(pem) do
      key = :public_key.pem_entry_decode(entry)
      header = Base.url_encode64(Jason.encode!(%{alg: "RS256", typ: "JWT"}), padding: false)

      payload =
        Base.url_encode64(
          Jason.encode!(%{iat: now - 60, exp: now + 9 * 60, iss: config.client_id || to_string(config.app_id)}),
          padding: false
        )

      unsigned = header <> "." <> payload
      signature = :public_key.sign(unsigned, :sha256, key)
      {:ok, unsigned <> "." <> Base.url_encode64(signature, padding: false)}
    else
      _ ->
        {:error,
         UserError.new(
           "Der private Schlüssel der GitHub App ist ungültig.",
           "The private key of the GitHub App is invalid."
         )}
    end
  end

  @doc "Installation token for `owner/repo`. Returns `{:ok, token}` or `{:error, %UserError{}}`."
  def installation_token(tenant_id, repo) do
    config = get_config(tenant_id)

    cond do
      not valid_repo?(repo) ->
        {:error,
         UserError.new(
           "Ungültiges GitHub-Repository. Erwartet wird owner/repository.",
           "Invalid GitHub repository. Expected owner/repository."
         )}

      is_nil(config) ->
        {:error,
         UserError.new(
           "In MetriOwl ist noch keine GitHub App eingerichtet.",
           "No GitHub App has been set up in MetriOwl yet."
         )}

      true ->
        version = to_string(config.updated_at)

        case TokenCache.get(tenant_id, repo, version) do
          {:ok, token} -> {:ok, token}
          :miss -> fetch_installation_token(tenant_id, config, repo, version)
        end
    end
  end

  defp fetch_installation_token(tenant_id, config, repo, version) do
    [owner, name] = String.split(repo, "/")

    with {:ok, jwt} <- app_jwt(tenant_id, config),
         {:ok, installation} <- installation(jwt, owner, name, repo),
         {:ok, %{status: status} = response} <-
           ExternalHTTP.vendor_request(
             :post,
             "https://api.github.com/app/installations/#{URI.encode_www_form(to_string(installation))}/access_tokens",
             headers: headers(jwt),
             json: %{repositories: [name], permissions: %{issues: "write"}},
             max_body: 1024 * 1024
           ),
         :ok <- ok_status(status, response, "GitHub Installation-Token"),
         {:ok, %{"token" => token} = result} when is_binary(token) <- ExternalHTTP.json(response, "GitHub response") do
      expires_ms =
        case DateTime.from_iso8601(to_string(result["expires_at"])) do
          {:ok, dt, _} -> DateTime.to_unix(dt, :millisecond)
          _ -> System.system_time(:millisecond) + 50 * 60_000
        end

      TokenCache.put(tenant_id, repo, version, token, expires_ms)
      {:ok, token}
    else
      {:error, %UserError{}} = error ->
        error

      _ ->
        {:error,
         UserError.new(
           "GitHub hat kein Installation-Token zurückgegeben.",
           "GitHub did not return an installation token."
         )}
    end
  end

  defp installation(jwt, owner, name, repo) do
    url = "https://api.github.com/repos/#{URI.encode_www_form(owner)}/#{URI.encode_www_form(name)}/installation"

    case ExternalHTTP.vendor_request(:get, url, headers: headers(jwt), max_body: 1024 * 1024) do
      {:ok, %{status: 404}} ->
        {:error,
         UserError.new(
           "Die MetriOwl GitHub App ist für #{repo} nicht installiert oder hat keinen Zugriff auf dieses Repository.",
           "The MetriOwl GitHub App is not installed for #{repo} or has no access to this repository."
         )}

      {:ok, %{status: status} = response} when status in 200..299 ->
        case ExternalHTTP.json(response, "GitHub response") do
          {:ok, %{"id" => id}} when not is_nil(id) ->
            {:ok, id}

          _ ->
            {:error,
             UserError.new(
               "GitHub hat keine Installation-ID für das Repository zurückgegeben.",
               "GitHub did not return an installation ID for the repository."
             )}
        end

      {:ok, response} ->
        ok_status(response.status, response, "GitHub Installation")

      error ->
        error
    end
  end

  @doc """
  Token for a repository: installation token when a GitHub App is configured, else (or when that fails) the
  personal access token `pat_encrypted` (tenant-encrypted, the sentinel means "no PAT").
  """
  def auth_token(tenant_id, repo, pat_encrypted \\ nil) do
    pat = personal_access_token(tenant_id, pat_encrypted)

    app_result = if get_config(tenant_id), do: installation_token(tenant_id, repo), else: :no_app

    case {app_result, pat} do
      {{:ok, token}, _} ->
        {:ok, token}

      {_, pat} when is_binary(pat) ->
        {:ok, pat}

      {{:error, _} = error, nil} ->
        error

      {:no_app, nil} ->
        {:error,
         UserError.new(
           "Keine GitHub App eingerichtet und kein persönlicher Zugriffstoken (PAT) hinterlegt.",
           "No GitHub App is set up and no Personal Access Token (PAT) is stored."
         )}
    end
  end

  defp personal_access_token(_tenant_id, nil), do: nil

  defp personal_access_token(tenant_id, encrypted) do
    case Crypto.decrypt_secret_or_nil(tenant_id, encrypted) do
      @sentinel -> nil
      token -> token
    end
  end

  @doc "Repository test of the settings page: `{:ok, %{full_name, private?}}`."
  def verify_repo(tenant_id, repo) do
    with {:ok, token} <- installation_token(tenant_id, repo) do
      [owner, name] = String.split(repo, "/")
      url = "https://api.github.com/repos/#{URI.encode_www_form(owner)}/#{URI.encode_www_form(name)}"

      with {:ok, %{status: status} = response} <-
             ExternalHTTP.vendor_request(:get, url, headers: headers(token), max_body: 1024 * 1024),
           :ok <- ok_status(status, response, "GitHub Repository-Test"),
           {:ok, result} <- ExternalHTTP.json(response, "GitHub response") do
        result = if is_map(result), do: result, else: %{}
        {:ok, %{full_name: result["full_name"] || repo, private?: result["private"] == true}}
      end
    end
  end

  @repo_page 100
  @max_repo_pages 10

  @doc """
  Repositories the GitHub App can access, over all its installations (for the repository picker of the settings
  page): `{:ok, [%{full_name, owner, name, private?}]}` sorted by name, at most #{@repo_page * @max_repo_pages} per
  installation. Uses short-lived installation tokens without a repository restriction; nothing is stored.
  """
  def list_repositories(tenant_id) do
    case get_config(tenant_id) do
      nil ->
        {:error,
         UserError.new(
           "In MetriOwl ist noch keine GitHub App eingerichtet.",
           "No GitHub App has been set up in MetriOwl yet."
         )}

      config ->
        with {:ok, jwt} <- app_jwt(tenant_id, config),
             {:ok, installations} <-
               get_json(jwt, "https://api.github.com/app/installations?per_page=100", "GitHub Installations") do
          installations
          |> List.wrap()
          |> Enum.reduce_while({:ok, []}, fn installation, {:ok, acc} ->
            case installation_repositories(jwt, installation["id"]) do
              {:ok, repos} -> {:cont, {:ok, repos ++ acc}}
              error -> {:halt, error}
            end
          end)
          |> case do
            {:ok, repos} -> {:ok, repos |> Enum.uniq_by(& &1.full_name) |> Enum.sort_by(&String.downcase(&1.full_name))}
            error -> error
          end
        end
    end
  end

  defp installation_repositories(_jwt, nil), do: {:ok, []}

  defp installation_repositories(jwt, installation_id) do
    url = "https://api.github.com/app/installations/#{URI.encode_www_form(to_string(installation_id))}/access_tokens"

    with {:ok, %{status: status} = response} <-
           ExternalHTTP.vendor_request(:post, url, headers: headers(jwt), json: %{}, max_body: 1024 * 1024),
         :ok <- ok_status(status, response, "GitHub Installation-Token"),
         {:ok, %{"token" => token}} when is_binary(token) <- ExternalHTTP.json(response, "GitHub response") do
      repository_pages(token, 1, [])
    else
      {:error, %UserError{}} = error ->
        error

      _ ->
        {:error,
         UserError.new(
           "GitHub hat kein Installation-Token zurückgegeben.",
           "GitHub did not return an installation token."
         )}
    end
  end

  defp repository_pages(_token, page, acc) when page > @max_repo_pages, do: {:ok, acc}

  defp repository_pages(token, page, acc) do
    url = "https://api.github.com/installation/repositories?per_page=#{@repo_page}&page=#{page}"

    case get_json(token, url, "GitHub Repositories") do
      {:ok, %{"repositories" => list}} when is_list(list) ->
        repos = for %{"full_name" => full_name} = repo <- list, valid_repo?(full_name), do: repo_entry(full_name, repo)
        if length(list) < @repo_page, do: {:ok, repos ++ acc}, else: repository_pages(token, page + 1, repos ++ acc)

      {:ok, _} ->
        {:ok, acc}

      error ->
        error
    end
  end

  defp repo_entry(full_name, repo) do
    [owner, name] = String.split(full_name, "/", parts: 2)
    %{full_name: full_name, owner: owner, name: name, private?: repo["private"] == true}
  end

  defp get_json(token, url, label) do
    with {:ok, %{status: status} = response} <-
           ExternalHTTP.vendor_request(:get, url, headers: headers(token), max_body: 4 * 1024 * 1024),
         :ok <- ok_status(status, response, label) do
      ExternalHTTP.json(response, "GitHub response")
    end
  end

  @doc "Standard GitHub API headers (Bearer token optional)."
  def headers(nil),
    do: [
      {"accept", "application/vnd.github+json"},
      {"x-github-api-version", @api_version},
      {"user-agent", "MetriOwl"}
    ]

  def headers(token), do: [{"authorization", "Bearer " <> token} | headers(nil)]

  defp ok_status(status, _response, _label) when status in 200..299, do: :ok

  defp ok_status(status, response, label) do
    detail = ExternalHTTP.upstream_error_detail(response)
    text = "#{label} #{status}: " <> if(detail == "", do: "-", else: detail)
    {:error, UserError.new(text, text)}
  end
end
