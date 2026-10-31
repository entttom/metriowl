defmodule ReviewRelay.Repo.Migrations.ImportHelperFunctions do
  @moduledoc """
  `rr_set_tenant_user_triggers(schema, enabled)`: disables or enables the user triggers of every table of a tenant
  schema (`mix reviewrelay.import_sqlite` disables them while it copies the Node.js data, so the edit-version and
  draft-version triggers do not alter imported rows). Built in SQL so no identifiers are spliced in Elixir.
  """
  use Ecto.Migration

  def up do
    execute("""
    CREATE OR REPLACE FUNCTION public.rr_set_tenant_user_triggers(schema_name text, enabled boolean) RETURNS integer AS $$
    DECLARE
      tbl text;
      changed integer := 0;
    BEGIN
      IF schema_name !~ '^tenant_[a-f0-9_]{16,64}$' THEN
        RAISE EXCEPTION 'invalid tenant schema name';
      END IF;
      FOR tbl IN
        SELECT DISTINCT c.relname
        FROM pg_trigger t
        JOIN pg_class c ON c.oid = t.tgrelid
        JOIN pg_namespace n ON n.oid = c.relnamespace
        WHERE n.nspname = schema_name AND NOT t.tgisinternal
      LOOP
        EXECUTE format('ALTER TABLE %I.%I %s TRIGGER USER', schema_name, tbl,
                       CASE WHEN enabled THEN 'ENABLE' ELSE 'DISABLE' END);
        changed := changed + 1;
      END LOOP;
      RETURN changed;
    END;
    $$ LANGUAGE plpgsql
    """)
  end

  def down,
    do: execute("DROP FUNCTION IF EXISTS public.rr_set_tenant_user_triggers(text, boolean)")
end
