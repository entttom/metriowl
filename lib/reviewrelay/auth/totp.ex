defmodule ReviewRelay.Auth.TOTP do
  @moduledoc """
  TOTP second factor (`src/lib/totp.ts`) for tenant users and server administrators, built on NimbleTOTP.

  * SHA1, 6 digits, 30 s period, ±1 step; secret 20 random bytes, base32 without padding; issuer "ReviewRelay".
  * Replay guard (`mfa_totp_replay_guard`): a time step is accepted at most once per account (login and step-up
    share it); the step must be greater than the last accepted step.
  * 10 recovery codes `XXXX-XXXX-XXXX`: while enrollment is pending they are stored encrypted (`v2t`/`v2c`), after
    confirmation only as sha256 hex of the normalized code; each works once.
  * `begin/1` does not touch `mfa_updated_at` (the current session must reach the confirmation form); `confirm/2`
    and `disable/1` do, which ends every other session through the session version digest.

  Accounts are `{:tenant, tenant_id, user_id}` or `{:server, server_admin_id}`.
  """

  require Ash.Query
  alias ReviewRelay.Accounts.User
  alias ReviewRelay.Control.{MfaTotpReplayGuard, ServerAdmin}
  alias ReviewRelay.{Crypto, Tenancy}

  @issuer "ReviewRelay"
  @system [actor: ReviewRelay.Actor.system()]

  @type account :: {:tenant, String.t(), String.t()} | {:server, String.t()}

  # ------------------------------------------------------------------------------------------- primitives

  def generate_secret, do: Base.encode32(:crypto.strong_rand_bytes(20), padding: false)

  @doc "Code for a base32 secret at a unix time in milliseconds."
  def code_at(secret, time_ms), do: NimbleTOTP.verification_code(decode_secret(secret), time: div(time_ms, 1000))

  @doc "The matching 30 s time step for a supplied code (±`window` steps), or nil."
  def match_step(secret, supplied, window \\ 1, now_ms \\ System.system_time(:millisecond)) do
    code = String.replace(to_string(supplied), ~r/\s+/, "")

    if Regex.match?(~r/^\d{6}$/, code) do
      Enum.find_value(-window..window, fn offset ->
        at = now_ms + offset * 30_000
        if Crypto.secure_compare(code_at(secret, at), code), do: div(at, 30_000)
      end)
    end
  rescue
    _ -> nil
  end

  def generate_recovery_codes(count \\ 10) do
    for _ <- 1..count do
      raw = :crypto.strong_rand_bytes(6) |> Base.encode16(case: :upper)
      "#{String.slice(raw, 0, 4)}-#{String.slice(raw, 4, 4)}-#{String.slice(raw, 8, 4)}"
    end
  end

  def otpauth_uri(account, secret, issuer \\ @issuer) do
    label = URI.encode_www_form("#{issuer}:#{account}") |> String.replace("+", "%20")

    "otpauth://totp/#{label}?secret=#{URI.encode_www_form(secret)}&issuer=#{URI.encode_www_form(issuer)}" <>
      "&algorithm=SHA1&digits=6&period=30"
  end

  def account_key({:tenant, tenant_id, user_id}), do: "tenant:#{tenant_id}:#{user_id}"
  def account_key({:server, admin_id}), do: "server:#{admin_id}"

  # ------------------------------------------------------------------------------------------- enrollment

  @doc "Starts enrollment. Returns `{:ok, %{secret, recovery_codes, uri}}` or `{:error, :already_enabled | :not_found}`."
  def begin(account) do
    case load(account) do
      nil ->
        {:error, :not_found}

      %{totp_enabled: true} ->
        {:error, :already_enabled}

      record ->
        secret = generate_secret()
        codes = generate_recovery_codes()

        {:ok, _} =
          save(account, record, %{
            totp_secret_encrypted: encrypt(account, secret),
            totp_enabled: false,
            recovery_codes_json: Jason.encode!(%{pendingEncrypted: encrypt(account, Jason.encode!(codes))})
          })

        reset_replay_guard(account)
        {:ok, %{secret: secret, recovery_codes: codes, uri: otpauth_uri(label(record), secret)}}
    end
  end

  @doc "Pending enrollment (secret, recovery codes and URI) or nil."
  def pending(account) do
    case load(account) do
      %{totp_enabled: false, totp_secret_encrypted: encrypted} = record when is_binary(encrypted) ->
        case decrypt(account, encrypted) do
          {:ok, secret} ->
            %{
              secret: secret,
              recovery_codes: pending_codes(account, record.recovery_codes_json),
              uri: otpauth_uri(label(record), secret)
            }

          _ ->
            nil
        end

      _ ->
        nil
    end
  end

  @doc "Confirms enrollment with a code from the app. Returns true when 2FA is now enabled."
  def confirm(account, code) do
    with %{totp_enabled: false, totp_secret_encrypted: encrypted} = record when is_binary(encrypted) <- load(account),
         {:ok, secret} <- decrypt(account, encrypted),
         true <- verify_once(account, secret, code) do
      codes = pending_codes(account, record.recovery_codes_json)
      if codes == [], do: raise("RECOVERY_CODES_MISSING")
      now = DateTime.utc_now()

      {:ok, _} =
        save(account, record, %{
          totp_enabled: true,
          recovery_codes_json: Jason.encode!(Enum.map(codes, &hash_recovery_code/1)),
          mfa_updated_at: now
        })

      true
    else
      _ -> false
    end
  end

  @doc """
  Second-factor check at sign-in and for step-up. True when 2FA is not enabled, the TOTP code is valid and unused,
  or a recovery code matches (it is consumed).
  """
  def verify(account, code) do
    case load(account) do
      %{totp_enabled: true, totp_secret_encrypted: encrypted} = record when is_binary(encrypted) ->
        secret_ok =
          case decrypt(account, encrypted) do
            {:ok, secret} -> verify_once(account, secret, code)
            _ -> false
          end

        secret_ok or consume_recovery_code(account, record, code)

      %{} ->
        true

      nil ->
        false
    end
  end

  @doc "Disables 2FA (no-op unless enabled)."
  def disable(account) do
    case load(account) do
      %{totp_enabled: true} = record ->
        {:ok, _} =
          save(account, record, %{
            totp_secret_encrypted: nil,
            totp_enabled: false,
            recovery_codes_json: nil,
            mfa_updated_at: DateTime.utc_now()
          })

        :ok

      _ ->
        :ok
    end
  end

  # ------------------------------------------------------------------------------------------- replay guard

  defp verify_once(account, secret, code) do
    case match_step(secret, code) do
      nil -> false
      step -> claim_step(account_key(account), step)
    end
  end

  @doc false
  def claim_step(key, step) do
    ReviewRelay.KeyLock.with_lock("totp-replay:" <> key, fn ->
      case Ash.get(MfaTotpReplayGuard, key, Keyword.put(@system, :not_found_error?, false)) do
        {:ok, %{last_step: last}} when step <= last ->
          false

        {:ok, _} ->
          MfaTotpReplayGuard
          |> Ash.Changeset.for_create(:create, %{account_key: key, last_step: step, updated_at: DateTime.utc_now()})
          |> Ash.create!(Keyword.merge(@system, upsert?: true, upsert_fields: [:last_step, :updated_at]))

          true

        _ ->
          false
      end
    end) == true
  end

  defp reset_replay_guard(account) do
    key = account_key(account)

    MfaTotpReplayGuard
    |> Ash.Query.filter(account_key == ^key)
    |> Ash.bulk_destroy!(:destroy, %{}, Keyword.merge(@system, strategy: [:atomic, :stream], return_errors?: true))
  end

  # ------------------------------------------------------------------------------------------- recovery codes

  def normalize_recovery_code(value), do: value |> to_string() |> String.upcase() |> String.replace(~r/[^A-Z0-9]/, "")
  def hash_recovery_code(value), do: Crypto.sha256_hex(normalize_recovery_code(value))

  defp pending_codes(account, json) do
    with true <- is_binary(json),
         {:ok, %{"pendingEncrypted" => encrypted}} when is_binary(encrypted) <- Jason.decode(json),
         {:ok, plain} <- decrypt(account, encrypted),
         {:ok, codes} when is_list(codes) <- Jason.decode(plain) do
      Enum.map(codes, &to_string/1)
    else
      _ -> []
    end
  end

  # Security review finding 13: check and removal run under a per-account lock on a freshly loaded row, so two
  # parallel requests cannot both spend the same recovery code.
  defp consume_recovery_code(account, _record, supplied) do
    ReviewRelay.KeyLock.with_lock("mfa-recovery:" <> account_key(account), fn ->
      case load(account) do
        %{totp_enabled: true} = record -> consume_locked(account, record, supplied)
        _ -> false
      end
    end) == true
  end

  defp consume_locked(account, record, supplied) do
    with json when is_binary(json) <- record.recovery_codes_json,
         {:ok, hashes} when is_list(hashes) <- Jason.decode(json),
         hash = hash_recovery_code(supplied),
         true <- normalize_recovery_code(supplied) != "" and hash in hashes do
      {:ok, _} = save(account, record, %{recovery_codes_json: Jason.encode!(List.delete(hashes, hash))})
      true
    else
      _ -> false
    end
  end

  # ------------------------------------------------------------------------------------------- storage

  defp load({:tenant, tenant_id, user_id}) do
    case Ash.get(User, user_id, Tenancy.system_opts(tenant_id, not_found_error?: false)) do
      {:ok, user} -> user
      _ -> nil
    end
  end

  defp load({:server, admin_id}) do
    case Ash.get(ServerAdmin, admin_id, Keyword.put(@system, :not_found_error?, false)) do
      {:ok, admin} -> admin
      _ -> nil
    end
  end

  defp save({:tenant, tenant_id, _}, record, attrs),
    do: record |> Ash.Changeset.for_update(:update_security, attrs) |> Ash.update(Tenancy.system_opts(tenant_id))

  defp save({:server, _}, record, attrs),
    do: record |> Ash.Changeset.for_update(:update_security, attrs) |> Ash.update(@system)

  defp label(record), do: to_string(record.username)

  defp encrypt({:tenant, tenant_id, _}, value), do: Crypto.encrypt_secret(tenant_id, value)
  defp encrypt({:server, _}, value), do: Crypto.encrypt_control_secret(value)

  defp decrypt({:tenant, tenant_id, _}, value), do: Crypto.decrypt_secret(tenant_id, value)
  defp decrypt({:server, _}, value), do: Crypto.decrypt_control_secret(value)

  defp decode_secret(secret) do
    secret
    |> String.upcase()
    |> String.replace(~r/=+$/, "")
    |> String.replace(~r/[^A-Z2-7]/, "")
    |> Base.decode32!(padding: false)
  end
end
