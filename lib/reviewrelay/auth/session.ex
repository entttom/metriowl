defmodule ReviewRelay.Auth.Session do
  @moduledoc """
  Login sessions (semantics of `src/lib/auth.ts` + `src/lib/session-revocation.ts`).

  A session is a small map stored in the encrypted Phoenix session cookie:
  `%{"scope" => "tenant" | "server", "tenant_id", "user_id" | "server_admin_id", "ver", "jti", "iat", "exp"}`.

  * Lifetime is a fixed 7 days (no sliding expiry).
  * `ver` is an HMAC over password hash, role, TOTP flag and `mfa_updated_at`; it is re-checked on every request,
    so changing the password, the role or MFA ends all sessions of that account.
  * Logout stores `sha256("reviewrelay-session-jti:" <> jti)` in `revoked_sessions` until the session would expire.
  * "Sign out everywhere" sets the account's `account_session_epoch.not_before`; older sessions are rejected.
  * Checks fail closed.

  Sessions of the Node.js version are not taken over (everyone signs in once after the migration).
  """

  require Ash.Query
  alias ReviewRelay.Accounts.User
  alias ReviewRelay.Control.{AccountSessionEpoch, RevokedSession, ServerAdmin}
  alias ReviewRelay.{Crypto, Tenancy}

  @session_seconds 7 * 24 * 60 * 60
  @system [actor: ReviewRelay.Actor.system()]

  def session_seconds, do: @session_seconds

  def new_session_id, do: Base.url_encode64(:crypto.strong_rand_bytes(18), padding: false)

  @doc "Version digest of a tenant user (nil when the user is disabled or missing)."
  def tenant_version(tenant_id, user_id) do
    case Ash.get(User, user_id, Tenancy.system_opts(tenant_id, not_found_error?: false)) do
      {:ok, %User{enabled: true} = u} ->
        digest(["tenant", u.id, u.password_hash, u.role, bool(u.totp_enabled), ts(u.mfa_updated_at)])

      _ ->
        nil
    end
  end

  def server_version(server_admin_id) do
    case Ash.get(ServerAdmin, server_admin_id, Keyword.put(@system, :not_found_error?, false)) do
      {:ok, %ServerAdmin{enabled: true} = a} ->
        digest(["server", a.id, a.password_hash, bool(a.totp_enabled), ts(a.mfa_updated_at)])

      _ ->
        nil
    end
  end

  @doc "New tenant session map for a user (raises if the user is disabled)."
  def new_tenant_session(tenant_id, user_id) do
    ver = tenant_version(tenant_id, user_id) || raise "SESSION_USER_NOT_FOUND"
    now = System.system_time(:second)

    %{
      "scope" => "tenant",
      "tenant_id" => tenant_id,
      "user_id" => user_id,
      "ver" => ver,
      "jti" => new_session_id(),
      "iat" => System.system_time(:millisecond),
      "exp" => now + @session_seconds
    }
  end

  def new_server_session(server_admin_id) do
    ver = server_version(server_admin_id) || raise "SESSION_ADMIN_NOT_FOUND"
    now = System.system_time(:second)

    %{
      "scope" => "server",
      "server_admin_id" => server_admin_id,
      "ver" => ver,
      "jti" => new_session_id(),
      "iat" => System.system_time(:millisecond),
      "exp" => now + @session_seconds
    }
  end

  @doc """
  Validates a session map. Returns `{:ok, {:tenant, tenant, user}}`, `{:ok, {:server, admin}}` or `:error`.
  """
  def verify(%{"scope" => "tenant", "tenant_id" => tid, "user_id" => uid, "ver" => ver} = s)
      when is_binary(tid) and is_binary(uid) and is_binary(ver) do
    with true <- fresh?(s),
         %{} = tenant <- ReviewRelay.Tenants.enabled(tid),
         false <- revoked?(s["jti"], s["iat"], "tenant:#{tid}:#{uid}"),
         {:ok, %User{enabled: true} = user} <- Ash.get(User, uid, Tenancy.system_opts(tid, not_found_error?: false)),
         true <-
           Crypto.secure_compare(
             ver,
             digest([
               "tenant",
               user.id,
               user.password_hash,
               user.role,
               bool(user.totp_enabled),
               ts(user.mfa_updated_at)
             ])
           ) do
      {:ok, {:tenant, tenant, user}}
    else
      _ -> :error
    end
  rescue
    _ -> :error
  end

  def verify(%{"scope" => "server", "server_admin_id" => aid, "ver" => ver} = s)
      when is_binary(aid) and is_binary(ver) do
    with true <- fresh?(s),
         false <- revoked?(s["jti"], s["iat"], "server:#{aid}"),
         {:ok, %ServerAdmin{enabled: true} = admin} <-
           Ash.get(ServerAdmin, aid, Keyword.put(@system, :not_found_error?, false)),
         true <-
           Crypto.secure_compare(
             ver,
             digest(["server", admin.id, admin.password_hash, bool(admin.totp_enabled), ts(admin.mfa_updated_at)])
           ) do
      {:ok, {:server, admin}}
    else
      _ -> :error
    end
  rescue
    _ -> :error
  end

  def verify(_), do: :error

  defp fresh?(%{"exp" => exp, "jti" => jti, "iat" => iat})
       when is_integer(exp) and is_binary(jti) and jti != "" and byte_size(jti) <= 64 and is_integer(iat),
       do: exp > System.system_time(:second)

  defp fresh?(_), do: false

  @doc "Account key used for the session epoch (`tenant:<tid>:<uid>` / `server:<id>`)."
  def account_key(%{"scope" => "tenant", "tenant_id" => t, "user_id" => u}), do: "tenant:#{t}:#{u}"
  def account_key(%{"scope" => "server", "server_admin_id" => a}), do: "server:#{a}"

  @doc "Logout: remember the jti until the session would have expired anyway. Expired rows are pruned."
  def revoke(%{"jti" => jti, "exp" => exp}) when is_binary(jti) do
    now = DateTime.utc_now()

    RevokedSession
    |> Ash.Query.filter(expires_at < ^now)
    |> Ash.bulk_destroy(:destroy, %{}, Keyword.merge(@system, strategy: [:atomic, :stream], return_errors?: false))

    expires = DateTime.from_unix!(exp)

    if DateTime.compare(expires, now) == :gt do
      RevokedSession
      |> Ash.Changeset.for_create(:create, %{jti_hash: jti_hash(jti), expires_at: expires})
      |> Ash.create(Keyword.merge(@system, upsert?: true, upsert_fields: []))
    end

    :ok
  end

  def revoke(_), do: :ok

  @doc "Sign out everywhere: every session of the account issued before now is rejected."
  def bump_epoch(account_key) do
    now = DateTime.utc_now()

    AccountSessionEpoch
    |> Ash.Changeset.for_create(:create, %{account_key: account_key, not_before: now})
    |> Ash.create(Keyword.merge(@system, upsert?: true, upsert_fields: [:not_before, :updated_at]))

    Phoenix.PubSub.broadcast(ReviewRelay.PubSub, "account:" <> account_key, :sessions_revoked)
    :ok
  end

  @doc "True when the session must be rejected (revoked jti or issued before the account epoch). Fails closed."
  def revoked?(jti, iat_ms, account_key) do
    hash = jti_hash(jti)

    revoked =
      RevokedSession |> Ash.Query.filter(jti_hash == ^hash) |> Ash.exists?(@system)

    epoch =
      AccountSessionEpoch
      |> Ash.Query.filter(account_key == ^account_key)
      |> Ash.read_one!(@system)

    revoked or (epoch != nil and iat_ms < DateTime.to_unix(epoch.not_before, :millisecond))
  rescue
    _ -> true
  end

  @doc "LiveView socket id of a session; broadcasting `disconnect` to it closes its live connections."
  def live_socket_id(%{"jti" => jti}), do: "sessions:" <> jti

  defp jti_hash(jti),
    do: :crypto.hash(:sha256, "reviewrelay-session-jti:" <> jti) |> Base.url_encode64(padding: false)

  defp digest(parts) do
    data = Enum.map_join(parts, "\x1f", &to_string(&1 || ""))
    :crypto.mac(:hmac, :sha256, Crypto.session_secret(), data) |> Base.url_encode64(padding: false)
  end

  defp bool(true), do: 1
  defp bool(_), do: 0
  defp ts(nil), do: ""
  defp ts(%DateTime{} = dt), do: DateTime.to_iso8601(dt)
  defp ts(other), do: to_string(other)
end
