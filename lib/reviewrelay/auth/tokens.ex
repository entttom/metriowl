defmodule ReviewRelay.Auth.Tokens do
  @moduledoc """
  Signed, short-lived values of the sign-in flows (`src/lib/auth.ts`): `b64url(JSON) <> "." <> b64url(HMAC-SHA256)`
  with the session secret.

  * pending MFA login (`purpose: "login_pending"`, 10 minutes, bound to the account's session version digest)
  * passkey login handles (`purpose: "passkey_login"` / `"server_passkey_login"`, 5 minutes): the options endpoint
    returns an opaque handle instead of tenant/user ids, so it never reveals which account exists. Unknown, throttled
    and passkey-less accounts get a decoy handle of the same shape.
  """

  alias ReviewRelay.Auth.Session
  alias ReviewRelay.Crypto

  @pending_ms 10 * 60 * 1000
  @handle_ms 5 * 60 * 1000
  @max_handle 2048

  def pending_seconds, do: div(@pending_ms, 1000)

  def encode(payload) when is_map(payload) do
    encoded = payload |> Jason.encode!() |> Base.url_encode64(padding: false)
    encoded <> "." <> signature(encoded)
  end

  def decode(token) when is_binary(token) do
    with [payload, supplied] <- String.split(token, ".", parts: 2),
         true <- payload != "" and supplied != "",
         true <- Crypto.secure_compare(signature(payload), supplied),
         {:ok, json} <- Base.url_decode64(payload, padding: false),
         {:ok, %{} = map} <- Jason.decode(json) do
      map
    else
      _ -> nil
    end
  end

  def decode(_), do: nil

  defp signature(payload), do: payload |> Crypto.session_hmac() |> Base.url_encode64(padding: false)

  defp now_ms, do: System.system_time(:millisecond)

  # ------------------------------------------------------------------------------------------- pending MFA login

  @doc "Pending tenant login (after password, before 2FA)."
  def tenant_pending_login(tenant_id, user_id) do
    ver = Session.tenant_version(tenant_id, user_id) || raise "SESSION_USER_NOT_FOUND"

    encode(%{
      purpose: "login_pending",
      scope: "tenant",
      userId: user_id,
      tenantId: tenant_id,
      ver: ver,
      exp: now_ms() + @pending_ms
    })
  end

  def server_pending_login(admin_id) do
    ver = Session.server_version(admin_id) || raise "SESSION_ADMIN_NOT_FOUND"
    encode(%{purpose: "login_pending", scope: "server", serverAdminId: admin_id, ver: ver, exp: now_ms() + @pending_ms})
  end

  @doc """
  Decodes a pending login and re-checks it against the account's current version digest (tenant enabled, user
  enabled, unchanged password/role/MFA). Returns `{:tenant, tenant_id, user_id}`, `{:server, admin_id}` or nil.
  """
  def pending_login(token) do
    case decode(token) do
      %{"purpose" => "login_pending", "exp" => exp, "ver" => ver} = map
      when is_integer(exp) and is_binary(ver) and ver != "" ->
        if exp >= now_ms(), do: pending_account(map, ver)

      _ ->
        nil
    end
  end

  defp pending_account(%{"scope" => "tenant", "tenantId" => tid, "userId" => uid}, ver)
       when is_binary(tid) and tid != "" and is_binary(uid) and uid != "" do
    with %{} <- ReviewRelay.Tenants.enabled(tid),
         current when is_binary(current) <- Session.tenant_version(tid, uid),
         true <- Crypto.secure_compare(current, ver) do
      {:tenant, tid, uid}
    else
      _ -> nil
    end
  rescue
    _ -> nil
  end

  defp pending_account(%{"scope" => "server", "serverAdminId" => aid}, ver) when is_binary(aid) and aid != "" do
    with current when is_binary(current) <- Session.server_version(aid),
         true <- Crypto.secure_compare(current, ver) do
      {:server, aid}
    else
      _ -> nil
    end
  end

  defp pending_account(_, _), do: nil

  # ------------------------------------------------------------------------------------------- passkey handles

  def passkey_login_handle(nil),
    do: encode(%{purpose: "passkey_login", decoy: true, nonce: Crypto.random_token(16), exp: now_ms() + @handle_ms})

  def passkey_login_handle(%{tenant_id: tid, user_id: uid, challenge_id: cid}) do
    encode(%{
      purpose: "passkey_login",
      decoy: false,
      tenantId: tid,
      userId: uid,
      challengeId: cid,
      exp: now_ms() + @handle_ms
    })
  end

  @doc "`{:ok, %{tenant_id, user_id, challenge_id}}`, `:decoy` or nil."
  def decode_passkey_login_handle(token) when is_binary(token) and byte_size(token) <= @max_handle do
    case decode(token) do
      %{"purpose" => "passkey_login", "exp" => exp} = map when is_integer(exp) ->
        cond do
          exp < now_ms() -> nil
          map["decoy"] == true -> :decoy
          map["decoy"] == false -> ids(map, ["tenantId", "userId", "challengeId"])
          true -> nil
        end

      _ ->
        nil
    end
  end

  def decode_passkey_login_handle(_), do: nil

  def server_passkey_login_handle(nil),
    do:
      encode(%{
        purpose: "server_passkey_login",
        decoy: true,
        nonce: Crypto.random_token(16),
        exp: now_ms() + @handle_ms
      })

  def server_passkey_login_handle(%{admin_id: aid, challenge_id: cid}) do
    encode(%{purpose: "server_passkey_login", decoy: false, adminId: aid, challengeId: cid, exp: now_ms() + @handle_ms})
  end

  def decode_server_passkey_login_handle(token) when is_binary(token) and byte_size(token) <= @max_handle do
    case decode(token) do
      %{"purpose" => "server_passkey_login", "exp" => exp} = map when is_integer(exp) ->
        cond do
          exp < now_ms() -> nil
          map["decoy"] == true -> :decoy
          map["decoy"] == false -> ids(map, ["adminId", "challengeId"])
          true -> nil
        end

      _ ->
        nil
    end
  end

  def decode_server_passkey_login_handle(_), do: nil

  defp ids(map, keys) do
    values = Enum.map(keys, &map[&1])

    if Enum.all?(values, &(is_binary(&1) and &1 != "")) do
      result =
        keys
        |> Enum.zip(values)
        |> Map.new(fn {key, value} -> {key_atom(key), value} end)

      {:ok, result}
    end
  end

  defp key_atom("tenantId"), do: :tenant_id
  defp key_atom("userId"), do: :user_id
  defp key_atom("challengeId"), do: :challenge_id
  defp key_atom("adminId"), do: :admin_id
end
