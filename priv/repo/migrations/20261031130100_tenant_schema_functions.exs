defmodule ReviewRelay.Repo.Migrations.TenantSchemaFunctions do
  @moduledoc "Helper to drop a tenant schema without building SQL strings in Elixir."
  use Ecto.Migration

  def up do
    execute("""
    CREATE OR REPLACE FUNCTION public.rr_drop_tenant_schema(schema_name text) RETURNS void AS $$
    BEGIN
      IF schema_name !~ '^tenant_[a-f0-9_]{16,64}$' THEN
        RAISE EXCEPTION 'invalid tenant schema name';
      END IF;
      EXECUTE format('DROP SCHEMA IF EXISTS %I CASCADE', schema_name);
    END;
    $$ LANGUAGE plpgsql
    """)
  end

  def down, do: execute("DROP FUNCTION IF EXISTS public.rr_drop_tenant_schema(text)")
end
