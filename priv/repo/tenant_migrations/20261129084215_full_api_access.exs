defmodule MetriOwl.Repo.TenantMigrations.FullApiAccess do
  @moduledoc """
  Full API and MCP access: the per-tenant API permission matrix (`api_permissions`, deviations from the catalog
  default), idempotency keys of the REST API (`api_idempotency_keys`) and `api_tokens.created_via`.

  Generated with `mix ash_postgres.generate_migrations --name full_api_access`.
  """

  use Ecto.Migration

  def up do
    create table(:api_idempotency_keys, primary_key: false, prefix: prefix()) do
      add :id, :text, null: false, default: fragment("gen_random_uuid()::text"), primary_key: true
      add :credential_id, :text, null: false
      add :key_hash, :text, null: false
      add :request_hash, :text, null: false
      add :status, :bigint, null: false, default: 0
      add :body, :text
      add :expires_at, :utc_datetime_usec, null: false
      add :created_at, :utc_datetime_usec, null: false, default: fragment("(now() AT TIME ZONE 'utc')")
    end

    create unique_index(:api_idempotency_keys, [:credential_id, :key_hash], name: "api_idempotency_keys_unique")

    create index(:api_idempotency_keys, ["expires_at"], name: "api_idempotency_keys_expires_idx")

    alter table(:api_tokens, prefix: prefix()) do
      add :created_via, :text, null: false, default: "web"
    end

    create table(:api_permissions, primary_key: false, prefix: prefix()) do
      add :id, :text, null: false, default: fragment("gen_random_uuid()::text"), primary_key: true
      add :permission, :text, null: false
      add :role, :text, null: false
      add :allowed, :boolean, null: false, default: false
      add :updated_by, :text
      add :created_at, :utc_datetime_usec, null: false, default: fragment("(now() AT TIME ZONE 'utc')")
      add :updated_at, :utc_datetime_usec, null: false, default: fragment("(now() AT TIME ZONE 'utc')")
    end

    create unique_index(:api_permissions, [:permission, :role], name: "api_permissions_unique")
  end

  def down do
    drop_if_exists unique_index(:api_permissions, [:permission, :role], name: "api_permissions_unique")

    drop table(:api_permissions, prefix: prefix())

    alter table(:api_tokens, prefix: prefix()) do
      remove :created_via
    end

    drop_if_exists index(:api_idempotency_keys, ["expires_at"], name: "api_idempotency_keys_expires_idx")

    drop_if_exists unique_index(:api_idempotency_keys, [:credential_id, :key_hash], name: "api_idempotency_keys_unique")

    drop table(:api_idempotency_keys, prefix: prefix())
  end
end
