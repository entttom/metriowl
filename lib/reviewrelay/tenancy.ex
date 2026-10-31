defmodule ReviewRelay.Tenancy do
  @moduledoc """
  Schema-per-tenant isolation. Every tenant lives in its own Postgres schema `tenant_<id>` (hyphens of the tenant
  UUID become underscores), control data lives in `public`. This mirrors "one SQLite file per tenant" of the
  Node.js version.

  Ash resources of tenant data use `multitenancy strategy: :context`; a query without a tenant raises instead of
  reading globally (like `requireTenantId` did).
  """

  @tenant_id ~r/^[a-f0-9-]{16,64}$/i

  @doc "Postgres schema name for a tenant id. Raises for anything that is not a tenant id."
  def prefix(tenant_id) when is_binary(tenant_id) do
    if Regex.match?(@tenant_id, tenant_id) do
      "tenant_" <> String.replace(String.downcase(tenant_id), "-", "_")
    else
      raise ArgumentError, "INVALID_TENANT_ID"
    end
  end

  def prefix(_), do: raise(ArgumentError, "TENANT_ID_REQUIRED")

  @doc "Tenant id for a schema name created by `prefix/1`."
  def tenant_id_from_prefix("tenant_" <> rest) do
    case String.split(rest, "_") do
      [a, b, c, d, e] -> Enum.join([a, b, c, d, e], "-")
      _ -> rest
    end
  end

  @doc "Creates the schema and runs all tenant migrations."
  def create_schema!(tenant_id) do
    AshPostgres.MultiTenancy.create_tenant!(prefix(tenant_id), ReviewRelay.Repo)
  end

  @doc "True if the tenant schema exists."
  def schema_exists?(tenant_id) do
    %{rows: rows} =
      ReviewRelay.Repo.query!(
        "SELECT 1 FROM information_schema.schemata WHERE schema_name = $1",
        [prefix(tenant_id)]
      )

    rows != []
  end

  @doc "Drops a tenant schema (tests and failed provisioning only)."
  def drop_schema!(tenant_id) do
    # rr_drop_tenant_schema() only accepts tenant_<uuid> names and quotes the identifier itself.
    ReviewRelay.Repo.query!("SELECT rr_drop_tenant_schema($1)", [prefix(tenant_id)])
    :ok
  end

  @doc "Tenant-scoped options for Ash calls: `Ash.read!(query, ReviewRelay.Tenancy.opts(actor))`."
  def opts(%ReviewRelay.Actor{tenant_id: tenant_id} = actor, extra \\ []) do
    Keyword.merge([actor: actor, tenant: prefix(tenant_id)], extra)
  end

  @doc "Options for system work inside a tenant (workers, provisioning, importer)."
  def system_opts(tenant_id, extra \\ []) do
    Keyword.merge([actor: ReviewRelay.Actor.system(), tenant: prefix(tenant_id)], extra)
  end
end
