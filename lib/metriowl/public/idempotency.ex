defmodule MetriOwl.Public.Idempotency do
  @moduledoc """
  `Idempotency-Key` for `POST` requests of the REST API (`MetriOwl.Public.IdempotencyKey`, 24 hours per credential).

  `run/5` writes a pending row first; the unique index on `(credential_id, key_hash)` lets exactly one of several
  parallel requests run. A repeat with the same key and body gets the stored answer; a different body answers 409
  `idempotency_conflict`, a repeat while the first is still running 409 `idempotency_in_progress`. Only answers up to
  64 KB are stored; larger ones are not replayed (the row is removed). Stored answers are encrypted with the tenant key
  (`MetriOwl.Crypto.encrypt_secret/2`), because some contain a secret shown once (a new token or app key).
  """

  require Ash.Query

  alias MetriOwl.Crypto
  alias MetriOwl.Public.IdempotencyKey
  alias MetriOwl.Tenancy

  @ttl_seconds 24 * 3600
  @max_body 64_000

  @doc """
  Runs `fun` (returning `{status, body_map}`) at most once for the key. Returns `{:run, status, body}`,
  `{:replay, status, body}` or `{:conflict, code}`.
  """
  def run(tenant_id, credential_id, key, request_fingerprint, fun) when is_function(fun, 0) do
    opts = Tenancy.system_opts(tenant_id)
    key_hash = Crypto.sha256_hex(key)
    request_hash = Crypto.sha256_hex(request_fingerprint)
    now = DateTime.utc_now()

    purge_expired(tenant_id, credential_id, key_hash, now)

    changeset =
      Ash.Changeset.for_create(IdempotencyKey, :create, %{
        credential_id: credential_id,
        key_hash: key_hash,
        request_hash: request_hash,
        status: 0,
        expires_at: DateTime.add(now, @ttl_seconds, :second)
      })

    case Ash.create(changeset, opts) do
      {:ok, row} ->
        {status, body} = fun.()
        store(tenant_id, row, status, body, opts)
        {:run, status, body}

      {:error, _} ->
        existing(tenant_id, credential_id, key_hash, request_hash)
    end
  end

  defp existing(tenant_id, credential_id, key_hash, request_hash) do
    case find(tenant_id, credential_id, key_hash) do
      %{request_hash: ^request_hash, status: 0} -> {:conflict, "idempotency_in_progress"}
      %{request_hash: ^request_hash, status: status, body: body} -> {:replay, status, decode(tenant_id, body)}
      %{} -> {:conflict, "idempotency_conflict"}
      nil -> {:conflict, "idempotency_in_progress"}
    end
  end

  defp decode(tenant_id, body) do
    case Crypto.decrypt_secret_or_nil(tenant_id, body) do
      json when is_binary(json) -> Jason.decode!(json)
      _ -> %{}
    end
  end

  defp store(tenant_id, row, status, body, opts) do
    encoded = Jason.encode!(body)

    if byte_size(encoded) <= @max_body and status < 500 do
      sealed = Crypto.encrypt_secret(tenant_id, encoded)
      row |> Ash.Changeset.for_update(:update, %{status: status, body: sealed}) |> Ash.update!(opts)
    else
      Ash.destroy!(row, opts)
    end
  end

  defp find(tenant_id, credential_id, key_hash) do
    IdempotencyKey
    |> Ash.Query.filter(credential_id == ^credential_id and key_hash == ^key_hash)
    |> Ash.read_one!(Tenancy.system_opts(tenant_id))
  end

  defp purge_expired(tenant_id, credential_id, key_hash, now) do
    IdempotencyKey
    |> Ash.Query.filter(credential_id == ^credential_id and key_hash == ^key_hash and expires_at <= ^now)
    |> Ash.bulk_destroy!(:destroy, %{}, Tenancy.system_opts(tenant_id, return_errors?: true))
  end

  @doc "Removes every expired key of a tenant (maintenance job). Returns the number removed."
  def purge(tenant_id) do
    now = DateTime.utc_now()

    %{records: records} =
      IdempotencyKey
      |> Ash.Query.filter(expires_at <= ^now)
      |> Ash.bulk_destroy!(:destroy, %{}, Tenancy.system_opts(tenant_id, return_records?: true, return_errors?: true))

    length(records || [])
  end
end
