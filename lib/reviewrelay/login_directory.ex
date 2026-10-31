defmodule ReviewRelay.LoginDirectory do
  @moduledoc """
  Server-wide email → (tenant, user) directory (`login_directory`). Only an HMAC digest of the email is stored,
  never the address. A login email is unique across all tenants.
  """

  require Ash.Query
  alias ReviewRelay.Control.{LoginDirectory, Tenant}

  @system [actor: ReviewRelay.Actor.system()]

  def digest(email) do
    case email |> to_string() |> String.trim() do
      "" -> nil
      _ -> ReviewRelay.Crypto.login_email_digest(email)
    end
  end

  @doc "`:ok` if no other account (other than `except` = {tenant_id, user_id}) uses the email."
  def ensure_available(email, except \\ nil) do
    with digest when is_binary(digest) <- digest(email) || {:error, :login_email_required} do
      LoginDirectory
      |> Ash.Query.filter(email_digest == ^digest)
      |> Ash.read_one(@system)
      |> case do
        {:ok, nil} -> :ok
        {:ok, %{tenant_id: t, user_id: u}} when {t, u} == except -> :ok
        {:ok, _} -> {:error, :login_email_already_exists}
        error -> error
      end
    end
  end

  @doc "Inserts or updates the directory row of a tenant user."
  def upsert(tenant_id, user_id, email, enabled) do
    with :ok <- ensure_available(email, {tenant_id, user_id}) do
      LoginDirectory
      |> Ash.Changeset.for_create(:create, %{
        tenant_id: tenant_id,
        user_id: user_id,
        email_digest: digest(email),
        enabled: enabled
      })
      |> Ash.create(
        Keyword.merge(@system,
          upsert?: true,
          upsert_identity: nil,
          upsert_fields: [:email_digest, :enabled, :updated_at]
        )
      )
      |> case do
        {:ok, row} -> {:ok, row}
        {:error, %Ash.Error.Invalid{}} -> {:error, :login_email_already_exists}
        error -> error
      end
    end
  end

  def remove(tenant_id, user_id) do
    LoginDirectory
    |> Ash.Query.filter(tenant_id == ^tenant_id and user_id == ^user_id)
    |> Ash.bulk_destroy!(:destroy, %{}, Keyword.merge(@system, strategy: [:atomic, :stream]))

    :ok
  end

  @doc "Enabled directory rows of enabled tenants for an email."
  def candidates(email) do
    case digest(email) do
      nil ->
        []

      digest ->
        enabled_tenants =
          Tenant
          |> Ash.Query.filter(enabled == true)
          |> Ash.Query.select([:id])
          |> Ash.read!(@system)
          |> Enum.map(& &1.id)

        LoginDirectory
        |> Ash.Query.filter(enabled == true and email_digest == ^digest and tenant_id in ^enabled_tenants)
        |> Ash.read!(@system)
    end
  end
end
