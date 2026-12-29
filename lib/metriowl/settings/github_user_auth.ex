defmodule MetriOwl.Settings.GithubUserAuth do
  @moduledoc """
  A member's GitHub account, connected through the GitHub App of the tenant (user authorization of GitHub Apps,
  change `add-github-issues-inbox`, spec `settings/github-app`). Replies, closing and reopening of GitHub
  conversations run with the member's user access token, so they appear under the member's GitHub name.

  * `authorize_url/3` – the address at GitHub with a signed, single-use state (`github-user-oauth:v1`: tenant, user,
    return path, expiry 10 minutes, nonce).
  * `complete/3` – the callback: checks and consumes the state, exchanges the code (`POST
    github.com/login/oauth/access_token` with client id and secret), reads `GET /user` and stores the connection
    (`MetriOwl.Settings.GithubUserConnection`, tokens encrypted). Audit `settings.github_account_connected`.
  * `token/2` – a valid access token of a member: renews an expiring token with the refresh token inside a
    transaction that holds `SELECT … FOR UPDATE` on the row, because GitHub accepts a refresh token once. When GitHub
    refuses the renewal the connection is deleted (the member connects again).
  * `connection/2`, `disconnect/1`, `delete_all/1`, `team_accounts/1`, `team_logins/1`.

  Tokens never leave this module except as the return value of `token/2`; errors are in the user's words.
  """

  require Ash.Query

  alias MetriOwl.{Actor, Audit, Crypto, ExternalHTTP, Repo, Tenancy, UserError}
  alias MetriOwl.Insights.SQL
  alias MetriOwl.Settings.{GithubUserConnection, GithubWebhookSetup}
  alias MetriOwl.Support.GitHubIssues

  @state_ttl_ms 10 * 60_000
  @renew_margin_s 120

  # ------------------------------------------------------------------------------------------------ authorize

  @doc """
  Address of GitHub's authorization page for the member behind `actor`, returning to `return_to` (a local path) after
  the callback. `{:ok, url}` or `{:error, UserError}` (no app, no client secret, no user behind the actor).
  """
  def authorize_url(actor, return_to, origin \\ GithubWebhookSetup.origin())

  def authorize_url(%Actor{kind: :user, user_id: user_id} = actor, return_to, origin) when is_binary(user_id) do
    with {:ok, %{client_id: client_id}} <- GithubWebhookSetup.client_credentials(actor.tenant_id) do
      state = create_state(actor.tenant_id, user_id, safe_return(return_to))

      query =
        URI.encode_query(%{
          "client_id" => client_id,
          "redirect_uri" => GithubWebhookSetup.callback_url(origin),
          "state" => state
        })

      {:ok, "https://github.com/login/oauth/authorize?" <> query}
    end
  end

  def authorize_url(_actor, _return_to, _origin),
    do:
      {:error,
       UserError.new("Nur angemeldete Personen können GitHub verbinden.", "Only signed-in people can connect GitHub.")}

  @doc "A local path to return to (`/…`, never `//…` or an absolute address); `/security` otherwise."
  def safe_return(path) when is_binary(path) do
    if Regex.match?(~r{^/(?![/\\])[A-Za-z0-9/_\-?=&.%]*$}, path), do: path, else: "/security"
  end

  def safe_return(_), do: "/security"

  @doc false
  def create_state(tenant_id, user_id, return_to, now_ms \\ System.system_time(:millisecond)) do
    payload =
      %{
        tenantId: tenant_id,
        userId: user_id,
        returnTo: return_to,
        exp: now_ms + @state_ttl_ms,
        nonce: Crypto.random_token(16)
      }
      |> Jason.encode!()
      |> Base.url_encode64(padding: false)

    payload <> "." <> signature(payload)
  end

  defp signature(payload),
    do: Crypto.session_hmac("github-user-oauth:v1:" <> payload) |> Base.url_encode64(padding: false)

  @doc """
  Checks the state for `tenant_id`/`user_id` and consumes it (accepted once). Returns `{:ok, return_to}` or
  `:error`.
  """
  def consume_state(token, tenant_id, user_id, now_ms \\ System.system_time(:millisecond))

  def consume_state(token, tenant_id, user_id, now_ms) when is_binary(token) do
    with [payload, supplied] <- String.split(token, ".", parts: 2),
         true <- Crypto.secure_compare(signature(payload), supplied),
         {:ok, json} <- Base.url_decode64(payload, padding: false),
         {:ok, %{"tenantId" => ^tenant_id, "userId" => ^user_id, "exp" => exp, "nonce" => nonce} = data} <-
           Jason.decode(json),
         true <- is_integer(exp) and exp > now_ms and is_binary(nonce) and nonce != "",
         {:ok, _} <-
           MetriOwl.Control.RevokedSession
           |> Ash.Changeset.for_create(:create, %{
             jti_hash: Crypto.sha256_hex("metriowl-github-user-state:" <> nonce),
             expires_at: DateTime.from_unix!(exp, :millisecond)
           })
           |> Ash.create(actor: Actor.system()) do
      {:ok, safe_return(data["returnTo"])}
    else
      _ -> :error
    end
  end

  def consume_state(_token, _tenant_id, _user_id, _now_ms), do: :error

  # ------------------------------------------------------------------------------------------------ callback

  @doc """
  Completes the authorization of the member behind `actor` with GitHub's `code` (the state was consumed by the
  caller). Stores or replaces the connection. `{:ok, connection}` or `{:error, UserError}`.
  """
  def complete(
        %Actor{kind: :user, user_id: user_id, tenant_id: tenant_id} = actor,
        code,
        origin \\ GithubWebhookSetup.origin()
      ) do
    with {:ok, credentials} <- GithubWebhookSetup.client_credentials(tenant_id),
         {:ok, tokens} <-
           token_request(credentials, %{
             "code" => to_string(code),
             "redirect_uri" => GithubWebhookSetup.callback_url(origin)
           }),
         {:ok, %{"id" => github_id, "login" => login}} when is_integer(github_id) and is_binary(login) <-
           github_user(tokens.access_token),
         {:ok, connection} <- store(tenant_id, user_id, github_id, login, tokens) do
      Audit.log(tenant_id, "settings.github_account_connected",
        entity_type: "user",
        entity_id: user_id,
        actor: actor,
        detail: %{github_login: login}
      )

      # Comments taken over before the account was connected count as messages of a user until now.
      GitHubIssues.adopt_member_messages(tenant_id, %{login => user_id})
      {:ok, connection}
    else
      {:error, %UserError{}} = error -> error
      _ -> {:error, connect_failed()}
    end
  end

  # Inside the renewal transaction (`quiet: true`) the notifications are dropped: the resource has no notifiers, and
  # Ash would otherwise warn about notifications missed in a transaction.
  defp store(tenant_id, user_id, github_id, login, tokens, quiet \\ false) do
    opts = Tenancy.system_opts(tenant_id, if(quiet, do: [return_notifications?: true], else: []))

    attrs = %{
      user_id: user_id,
      github_user_id: github_id,
      github_login: login,
      access_token_encrypted: Crypto.encrypt_secret(tenant_id, tokens.access_token),
      access_expires_at: tokens.access_expires_at,
      refresh_token_encrypted: tokens.refresh_token && Crypto.encrypt_secret(tenant_id, tokens.refresh_token),
      refresh_expires_at: tokens.refresh_expires_at
    }

    result =
      case connection_row(tenant_id, user_id) do
        nil -> GithubUserConnection |> Ash.Changeset.for_create(:create, attrs) |> Ash.create(opts)
        row -> row |> Ash.Changeset.for_update(:update, attrs) |> Ash.update(opts)
      end

    case result do
      {:ok, record, _notifications} -> {:ok, record}
      other -> other
    end
  end

  # POST github.com/login/oauth/access_token. GitHub answers 200 with `error` for a bad code or refresh token.
  defp token_request(credentials, params) do
    body =
      URI.encode_query(
        Map.merge(params, %{"client_id" => credentials.client_id, "client_secret" => credentials.client_secret})
      )

    with {:ok, %{status: status} = response} when status in 200..299 <-
           ExternalHTTP.vendor_request(:post, "https://github.com/login/oauth/access_token",
             headers: [
               {"accept", "application/json"},
               {"content-type", "application/x-www-form-urlencoded"},
               {"user-agent", "MetriOwl"}
             ],
             body: body,
             max_body: 64 * 1024,
             label: "GitHub"
           ),
         {:ok, %{"access_token" => access} = json} when is_binary(access) and access != "" <-
           ExternalHTTP.json(response, "GitHub response") do
      now = DateTime.utc_now()

      {:ok,
       %{
         access_token: access,
         access_expires_at: expires(now, json["expires_in"]),
         refresh_token: if(is_binary(json["refresh_token"]) and json["refresh_token"] != "", do: json["refresh_token"]),
         refresh_expires_at: expires(now, json["refresh_token_expires_in"])
       }}
    else
      _ -> :error
    end
  end

  defp expires(now, seconds) when is_integer(seconds) and seconds > 0, do: DateTime.add(now, seconds, :second)
  defp expires(_now, _), do: nil

  defp github_user(token) do
    case ExternalHTTP.vendor_request(:get, "https://api.github.com/user",
           headers: MetriOwl.Settings.GithubApp.headers(token),
           max_body: 256 * 1024,
           label: "GitHub"
         ) do
      {:ok, %{status: status} = response} when status in 200..299 -> ExternalHTTP.json(response, "GitHub response")
      _ -> :error
    end
  end

  # ------------------------------------------------------------------------------------------------ tokens

  @doc """
  A valid access token of `user_id`: `{:ok, %{token, login, github_user_id}}`, `{:error, :not_connected}` or
  `{:error, :reconnect}` (GitHub refused the renewal; the connection was deleted).
  """
  @spec token(String.t(), String.t() | nil) :: {:ok, map()} | {:error, :not_connected | :reconnect}
  def token(_tenant_id, nil), do: {:error, :not_connected}

  def token(tenant_id, user_id) when is_binary(tenant_id) and is_binary(user_id) do
    case connection_row(tenant_id, user_id) do
      nil ->
        {:error, :not_connected}

      row ->
        if fresh?(row.access_expires_at), do: {:ok, present(tenant_id, row)}, else: renew(tenant_id, user_id)
    end
  end

  defp fresh?(nil), do: true
  defp fresh?(at), do: DateTime.compare(at, DateTime.add(DateTime.utc_now(), @renew_margin_s, :second)) == :gt

  defp present(tenant_id, row) do
    {:ok, token} = Crypto.decrypt_secret(tenant_id, row.access_token_encrypted)
    %{token: token, login: row.github_login, github_user_id: row.github_user_id}
  end

  # Renewal under a row lock: a second caller waits, then finds the fresh token and does not renew again.
  defp renew(tenant_id, user_id) do
    SQL.run(tenant_id, fn ->
      %{rows: rows} =
        Repo.query!("SELECT id FROM github_user_connections WHERE user_id = $1 FOR UPDATE", [user_id])

      case rows do
        [] -> {:error, :not_connected}
        [[_id]] -> renew_locked(tenant_id, user_id)
      end
    end)
  end

  defp renew_locked(tenant_id, user_id) do
    row = connection_row(tenant_id, user_id)

    cond do
      fresh?(row.access_expires_at) ->
        {:ok, present(tenant_id, row)}

      is_nil(row.refresh_token_encrypted) or expired?(row.refresh_expires_at) ->
        drop(tenant_id, row)

      true ->
        with {:ok, credentials} <- GithubWebhookSetup.client_credentials(tenant_id),
             {:ok, refresh} <- Crypto.decrypt_secret(tenant_id, row.refresh_token_encrypted),
             {:ok, tokens} <-
               token_request(credentials, %{"grant_type" => "refresh_token", "refresh_token" => refresh}),
             {:ok, updated} <- store(tenant_id, user_id, row.github_user_id, row.github_login, tokens, true) do
          {:ok, present(tenant_id, updated)}
        else
          _ -> drop(tenant_id, row)
        end
    end
  end

  defp expired?(nil), do: false
  defp expired?(at), do: DateTime.compare(at, DateTime.utc_now()) != :gt

  defp drop(tenant_id, row) do
    Ash.destroy!(row, Tenancy.system_opts(tenant_id, return_notifications?: true))
    {:error, :reconnect}
  end

  # ------------------------------------------------------------------------------------------------ reads

  @doc "The connection of `user_id` (without tokens for anybody but the system actor), or nil."
  def connection(tenant_id, user_id) when is_binary(user_id) do
    case connection_row(tenant_id, user_id) do
      nil -> nil
      row -> %{github_login: row.github_login, github_user_id: row.github_user_id, connected_at: row.created_at}
    end
  end

  def connection(_tenant_id, _user_id), do: nil

  defp connection_row(tenant_id, user_id) do
    GithubUserConnection
    |> Ash.Query.filter(user_id == ^user_id)
    |> Ash.read_one!(Tenancy.system_opts(tenant_id))
  end

  @doc "`%{github_user_id => user_id}` of every connected member of the tenant (team comments written on GitHub)."
  def team_accounts(tenant_id) do
    GithubUserConnection
    |> Ash.read!(Tenancy.system_opts(tenant_id))
    |> Map.new(&{&1.github_user_id, &1.user_id})
  end

  @doc "`%{github_login => user_id}` of every connected member of the tenant (`GitHubIssues.adopt_member_messages/2`)."
  def team_logins(tenant_id) do
    GithubUserConnection
    |> Ash.read!(Tenancy.system_opts(tenant_id))
    |> Map.new(&{&1.github_login, &1.user_id})
  end

  @doc "Removes the connection of the member behind `actor`. Audit `settings.github_account_disconnected`."
  def disconnect(%Actor{kind: kind, user_id: user_id, tenant_id: tenant_id} = actor)
      when kind in [:user, :api_token] and is_binary(user_id) do
    case connection_row(tenant_id, user_id) do
      nil ->
        :ok

      row ->
        :ok = Ash.destroy(row, Tenancy.opts(actor))

        Audit.log(tenant_id, "settings.github_account_disconnected",
          entity_type: "user",
          entity_id: user_id,
          actor: actor,
          detail: %{github_login: row.github_login}
        )

        :ok
    end
  end

  def disconnect(_actor), do: :ok

  @doc "Deletes every connection of the tenant (the GitHub App was removed)."
  def delete_all(tenant_id) do
    SQL.run(tenant_id, fn -> Repo.query!("DELETE FROM github_user_connections", []) end)
    :ok
  end

  defp connect_failed,
    do:
      UserError.new(
        "Die Verbindung mit GitHub hat nicht geklappt. Bitte erneut versuchen.",
        "Connecting GitHub did not work. Please try again."
      )
end
