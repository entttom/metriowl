defmodule ReviewRelay.Auth.Passkeys do
  @moduledoc """
  Passkeys of tenant users (`src/lib/passkeys.ts`, tables `webauthn_credentials` / `webauthn_challenges` in the
  tenant schema, so passkeys never cross tenants). At most 5 active challenges per user and purpose; a challenge is
  consumed (deleted) on first use and expires after 5 minutes.
  """

  require Ash.Query
  alias ReviewRelay.Accounts.{User, WebauthnChallenge, WebauthnCredential}
  alias ReviewRelay.Auth.WebAuthn
  alias ReviewRelay.Tenancy

  @rp_name "ReviewRelay"
  @max_active 5

  @doc "Passkeys of the actor (newest first); policies limit the read to the user's own credentials."
  def list(%ReviewRelay.Actor{user_id: user_id} = actor) do
    WebauthnCredential
    |> Ash.Query.filter(user_id == ^user_id)
    |> Ash.Query.sort(created_at: :desc)
    |> Ash.read!(Tenancy.opts(actor))
  end

  def count(tenant_id, user_id) do
    WebauthnCredential
    |> Ash.Query.filter(user_id == ^user_id)
    |> Ash.count!(Tenancy.system_opts(tenant_id))
  end

  @doc "Removes one of the actor's passkeys. Returns true when it existed."
  def delete(%ReviewRelay.Actor{user_id: user_id} = actor, passkey_id) when is_binary(passkey_id) do
    WebauthnCredential
    |> Ash.Query.filter(id == ^passkey_id and user_id == ^user_id)
    |> Ash.bulk_destroy(:destroy, %{}, Tenancy.opts(actor, strategy: [:atomic, :stream], return_records?: true))
    |> case do
      %Ash.BulkResult{status: :success, records: [_ | _]} -> true
      _ -> false
    end
  end

  def delete(_, _), do: false

  @doc "Registration options for a user. Returns `{:ok, %{options, challenge_id}}`."
  def registration_options(tenant_id, %User{} = user, rp) do
    existing = credentials(tenant_id, user.id)

    {options, stored} =
      WebAuthn.registration_options(
        rp,
        %{
          rp_name: @rp_name,
          user_handle: WebAuthn.user_handle("reviewrelay-user:", user.id),
          name: user.username,
          display_name: if(user.display_name in [nil, ""], do: user.username, else: user.display_name)
        },
        existing
      )

    {:ok, %{options: options, challenge_id: create_challenge(tenant_id, user.id, "register", stored)}}
  end

  @doc "Verifies a registration and stores (or refreshes) the credential. Returns `{:ok, %{id, credential_id}}`."
  def verify_registration(tenant_id, user_id, challenge_id, response, device_name) do
    opts = Tenancy.system_opts(tenant_id)

    with {:ok, challenge} <- consume_challenge(tenant_id, user_id, challenge_id, "register"),
         {:ok, cred} <- WebAuthn.verify_registration(challenge, response) do
      existing =
        WebauthnCredential
        |> Ash.Query.filter(credential_id == ^cred.credential_id)
        |> Ash.read_one!(opts)

      attrs = %{
        public_key: cred.public_key,
        counter: cred.counter,
        transports: cred.transports && Jason.encode!(cred.transports),
        device_name: WebAuthn.device_name(device_name)
      }

      cond do
        existing && existing.user_id != user_id ->
          {:error, :credential_already_registered}

        existing ->
          record =
            existing
            |> Ash.Changeset.for_update(:update, Map.put(attrs, :last_used_at, DateTime.utc_now()))
            |> Ash.update!(opts)

          {:ok, %{id: record.id, credential_id: record.credential_id}}

        true ->
          record =
            WebauthnCredential
            |> Ash.Changeset.for_create(
              :create,
              Map.merge(attrs, %{user_id: user_id, credential_id: cred.credential_id})
            )
            |> Ash.create!(opts)

          {:ok, %{id: record.id, credential_id: record.credential_id}}
      end
    end
  end

  @doc "Authentication options for a user with passkeys. Returns `{:ok, %{options, challenge_id}}`."
  def authentication_options(tenant_id, user_id, rp) do
    case credentials(tenant_id, user_id) do
      [] ->
        {:error, :no_passkeys}

      credentials ->
        {options, stored} = WebAuthn.authentication_options(rp, credentials)
        {:ok, %{options: options, challenge_id: create_challenge(tenant_id, user_id, "authenticate", stored)}}
    end
  end

  @doc "Verifies an assertion of one of the user's passkeys. Returns `{:ok, credential_id}`."
  def verify_authentication(tenant_id, user_id, challenge_id, response) do
    opts = Tenancy.system_opts(tenant_id)

    with {:ok, challenge} <- consume_challenge(tenant_id, user_id, challenge_id, "authenticate"),
         id when is_binary(id) <- response["id"] || {:error, :passkey_not_found},
         %WebauthnCredential{} = credential <-
           WebauthnCredential
           |> Ash.Query.filter(user_id == ^user_id and credential_id == ^id)
           |> Ash.read_one!(opts) || {:error, :passkey_not_found},
         {:ok, counter} <- WebAuthn.verify_authentication(challenge, response, credential) do
      credential
      |> Ash.Changeset.for_update(:update, %{counter: counter, last_used_at: DateTime.utc_now()})
      |> Ash.update!(opts)

      {:ok, credential.credential_id}
    end
  end

  defp credentials(tenant_id, user_id) do
    WebauthnCredential
    |> Ash.Query.filter(user_id == ^user_id)
    |> Ash.Query.sort(created_at: :asc)
    |> Ash.read!(Tenancy.system_opts(tenant_id))
  end

  defp create_challenge(tenant_id, user_id, purpose, stored) do
    opts = Tenancy.system_opts(tenant_id)
    now = DateTime.utc_now()

    ReviewRelay.KeyLock.with_lock("webauthn-challenge:#{tenant_id}:#{user_id}", fn ->
      WebauthnChallenge
      |> Ash.Query.filter(user_id == ^user_id and expires_at < ^now)
      |> Ash.bulk_destroy!(:destroy, %{}, Keyword.merge(opts, strategy: [:atomic, :stream], return_errors?: true))

      record =
        WebauthnChallenge
        |> Ash.Changeset.for_create(:create, %{
          user_id: user_id,
          challenge: stored,
          purpose: purpose,
          expires_at: DateTime.add(now, WebAuthn.challenge_ttl_ms(), :millisecond),
          created_at: now
        })
        |> Ash.create!(opts)

      stale =
        WebauthnChallenge
        |> Ash.Query.filter(user_id == ^user_id and purpose == ^purpose)
        |> Ash.Query.sort(created_at: :desc)
        |> Ash.Query.offset(@max_active)
        |> Ash.read!(opts)
        |> Enum.map(& &1.id)

      if stale != [] do
        WebauthnChallenge
        |> Ash.Query.filter(id in ^stale)
        |> Ash.bulk_destroy!(:destroy, %{}, Keyword.merge(opts, strategy: [:atomic, :stream], return_errors?: true))
      end

      record.id
    end)
  end

  defp consume_challenge(tenant_id, user_id, id, purpose) when is_binary(id) do
    opts = Tenancy.system_opts(tenant_id)

    row =
      WebauthnChallenge
      |> Ash.Query.filter(id == ^id and user_id == ^user_id and purpose == ^purpose)
      |> Ash.read_one!(opts)

    WebauthnChallenge
    |> Ash.Query.filter(id == ^id and user_id == ^user_id)
    |> Ash.bulk_destroy!(:destroy, %{}, Keyword.merge(opts, strategy: [:atomic, :stream], return_errors?: true))

    if row && DateTime.compare(row.expires_at, DateTime.utc_now()) != :lt,
      do: WebAuthn.stored_challenge(row.challenge),
      else: {:error, :challenge_expired}
  end

  defp consume_challenge(_, _, _, _), do: {:error, :challenge_expired}
end
