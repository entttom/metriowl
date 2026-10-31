defmodule ReviewRelay.Auth.ServerPasskeys do
  @moduledoc """
  Passkeys of server administrators (`src/lib/server-passkeys.ts`, control tables
  `server_webauthn_credentials` / `server_webauthn_challenges`). Same rules as tenant passkeys.
  """

  require Ash.Query
  alias ReviewRelay.Auth.{ServerAdmins, WebAuthn}
  alias ReviewRelay.Control.{ServerWebauthnChallenge, ServerWebauthnCredential}

  @rp_name "ReviewRelay Server Administration"
  @max_active 5
  @system [actor: ReviewRelay.Actor.system()]

  @doc "Passkeys of the server-admin actor (newest first)."
  def list(%ReviewRelay.Actor{server_admin_id: admin_id} = actor) do
    ServerWebauthnCredential
    |> Ash.Query.filter(server_admin_id == ^admin_id)
    |> Ash.Query.sort(created_at: :desc)
    |> Ash.read!(actor: actor)
  end

  def count(admin_id) do
    ServerWebauthnCredential |> Ash.Query.filter(server_admin_id == ^admin_id) |> Ash.count!(@system)
  end

  def delete(%ReviewRelay.Actor{server_admin_id: admin_id} = actor, passkey_id) when is_binary(passkey_id) do
    ServerWebauthnCredential
    |> Ash.Query.filter(id == ^passkey_id and server_admin_id == ^admin_id)
    |> Ash.bulk_destroy(:destroy, %{}, actor: actor, strategy: [:atomic, :stream], return_records?: true)
    |> case do
      %Ash.BulkResult{status: :success, records: [_ | _]} -> true
      _ -> false
    end
  end

  def delete(_, _), do: false

  def registration_options(admin_id, rp) do
    case ServerAdmins.get(admin_id) do
      %{enabled: true} = admin ->
        username = to_string(admin.username)

        {options, stored} =
          WebAuthn.registration_options(
            rp,
            %{
              rp_name: @rp_name,
              user_handle: WebAuthn.user_handle("reviewrelay-server-admin:", admin.id),
              name: username,
              display_name: if(admin.display_name in [nil, ""], do: username, else: admin.display_name)
            },
            credentials(admin_id)
          )

        {:ok, %{options: options, challenge_id: create_challenge(admin_id, "register", stored)}}

      _ ->
        {:error, :server_admin_not_found}
    end
  end

  def verify_registration(admin_id, challenge_id, response, device_name) do
    with {:ok, challenge} <- consume_challenge(admin_id, challenge_id, "register"),
         {:ok, cred} <- WebAuthn.verify_registration(challenge, response) do
      existing =
        ServerWebauthnCredential
        |> Ash.Query.filter(credential_id == ^cred.credential_id)
        |> Ash.read_one!(@system)

      attrs = %{
        public_key: cred.public_key,
        counter: cred.counter,
        transports: cred.transports && Jason.encode!(cred.transports),
        device_name: WebAuthn.device_name(device_name)
      }

      cond do
        existing && existing.server_admin_id != admin_id ->
          {:error, :credential_already_registered}

        existing ->
          record =
            existing
            |> Ash.Changeset.for_update(:update, Map.put(attrs, :last_used_at, DateTime.utc_now()))
            |> Ash.update!(@system)

          {:ok, %{id: record.id, credential_id: record.credential_id}}

        true ->
          record =
            ServerWebauthnCredential
            |> Ash.Changeset.for_create(
              :create,
              Map.merge(attrs, %{server_admin_id: admin_id, credential_id: cred.credential_id})
            )
            |> Ash.create!(@system)

          {:ok, %{id: record.id, credential_id: record.credential_id}}
      end
    end
  end

  def authentication_options(admin_id, rp) do
    case {ServerAdmins.get(admin_id), credentials(admin_id)} do
      {%{enabled: true}, [_ | _] = credentials} ->
        {options, stored} = WebAuthn.authentication_options(rp, credentials)
        {:ok, %{options: options, challenge_id: create_challenge(admin_id, "authenticate", stored)}}

      {%{enabled: true}, []} ->
        {:error, :no_passkeys}

      _ ->
        {:error, :server_admin_not_found}
    end
  end

  def verify_authentication(admin_id, challenge_id, response) do
    with {:ok, challenge} <- consume_challenge(admin_id, challenge_id, "authenticate"),
         id when is_binary(id) <- response["id"] || {:error, :passkey_not_found},
         %ServerWebauthnCredential{} = credential <-
           ServerWebauthnCredential
           |> Ash.Query.filter(server_admin_id == ^admin_id and credential_id == ^id)
           |> Ash.read_one!(@system) || {:error, :passkey_not_found},
         {:ok, counter} <- WebAuthn.verify_authentication(challenge, response, credential) do
      credential
      |> Ash.Changeset.for_update(:update, %{counter: counter, last_used_at: DateTime.utc_now()})
      |> Ash.update!(@system)

      {:ok, credential.credential_id}
    end
  end

  defp credentials(admin_id) do
    ServerWebauthnCredential
    |> Ash.Query.filter(server_admin_id == ^admin_id)
    |> Ash.Query.sort(created_at: :asc)
    |> Ash.read!(@system)
  end

  defp create_challenge(admin_id, purpose, stored) do
    now = DateTime.utc_now()

    ReviewRelay.KeyLock.with_lock("server-webauthn-challenge:#{admin_id}", fn ->
      ServerWebauthnChallenge
      |> Ash.Query.filter(server_admin_id == ^admin_id and expires_at < ^now)
      |> Ash.bulk_destroy!(:destroy, %{}, Keyword.merge(@system, strategy: [:atomic, :stream], return_errors?: true))

      record =
        ServerWebauthnChallenge
        |> Ash.Changeset.for_create(:create, %{
          server_admin_id: admin_id,
          challenge: stored,
          purpose: purpose,
          expires_at: DateTime.add(now, WebAuthn.challenge_ttl_ms(), :millisecond),
          created_at: now
        })
        |> Ash.create!(@system)

      stale =
        ServerWebauthnChallenge
        |> Ash.Query.filter(server_admin_id == ^admin_id and purpose == ^purpose)
        |> Ash.Query.sort(created_at: :desc)
        |> Ash.Query.offset(@max_active)
        |> Ash.read!(@system)
        |> Enum.map(& &1.id)

      if stale != [] do
        ServerWebauthnChallenge
        |> Ash.Query.filter(id in ^stale)
        |> Ash.bulk_destroy!(:destroy, %{}, Keyword.merge(@system, strategy: [:atomic, :stream], return_errors?: true))
      end

      record.id
    end)
  end

  defp consume_challenge(admin_id, id, purpose) when is_binary(id) do
    row =
      ServerWebauthnChallenge
      |> Ash.Query.filter(id == ^id and server_admin_id == ^admin_id and purpose == ^purpose)
      |> Ash.read_one!(@system)

    ServerWebauthnChallenge
    |> Ash.Query.filter(id == ^id and server_admin_id == ^admin_id)
    |> Ash.bulk_destroy!(:destroy, %{}, Keyword.merge(@system, strategy: [:atomic, :stream], return_errors?: true))

    if row && DateTime.compare(row.expires_at, DateTime.utc_now()) != :lt,
      do: WebAuthn.stored_challenge(row.challenge),
      else: {:error, :challenge_expired}
  end

  defp consume_challenge(_, _, _), do: {:error, :challenge_expired}
end
