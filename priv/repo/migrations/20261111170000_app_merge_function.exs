defmodule ReviewRelay.Repo.Migrations.AppMergeFunction do
  @moduledoc """
  `rr_merge_app_rows(schema, source_id, target_id, skip_tables)`: rewrites `app_id` from the source to the target app
  in every table of a tenant schema with a single-column foreign key to `apps` (except `skip_tables`), for
  `ReviewRelay.Reviews.AppMerge`. A source row that would collide with a target row under a unique index containing
  that column is deleted first (the target's row wins; partial indexes only count rows matching their predicate,
  NULLS NOT DISTINCT indexes compare NULLs as equal). Raises for an expression unique index on such a table. Returns
  `{"table": moved_rows}` for the tables with moved rows. Built in SQL so no identifiers are spliced in Elixir.
  """
  use Ecto.Migration

  def up do
    execute("""
    CREATE OR REPLACE FUNCTION public.rr_merge_app_rows(schema_name text, source_id text, target_id text,
                                                        skip_tables text[]) RETURNS jsonb AS $$
    DECLARE
      apps_oid oid;
      fk record;
      idx record;
      cmp text;
      matches text;
      src_pred text;
      dst_pred text;
      moved integer;
      result jsonb := '{}'::jsonb;
    BEGIN
      IF schema_name !~ '^tenant_[a-f0-9_]{16,64}$' THEN
        RAISE EXCEPTION 'invalid tenant schema name';
      END IF;

      apps_oid := to_regclass(format('%I.apps', schema_name));
      IF apps_oid IS NULL THEN
        RAISE EXCEPTION 'apps table missing';
      END IF;

      FOR fk IN
        SELECT c.conrelid AS rel, cl.relname::text AS tbl, a.attname::text AS col
        FROM pg_constraint c
        JOIN pg_class cl ON cl.oid = c.conrelid
        JOIN pg_attribute a ON a.attrelid = c.conrelid AND a.attnum = c.conkey[1]
        WHERE c.contype = 'f' AND c.confrelid = apps_oid AND cardinality(c.conkey) = 1 AND c.conrelid <> apps_oid
          AND NOT (cl.relname::text = ANY(coalesce(skip_tables, '{}')))
        ORDER BY cl.relname, a.attname
      LOOP
        FOR idx IN
          SELECT ic.relname::text AS name, i.indnullsnotdistinct AS nulls_not_distinct,
                 pg_get_expr(i.indpred, i.indrelid) AS pred, i.indexprs IS NOT NULL AS has_exprs,
                 array(SELECT at.attname::text FROM unnest(i.indkey::int2[]) WITH ORDINALITY k(attnum, ord)
                       JOIN pg_attribute at ON at.attrelid = i.indrelid AND at.attnum = k.attnum
                       ORDER BY k.ord) AS cols
          FROM pg_index i JOIN pg_class ic ON ic.oid = i.indexrelid
          WHERE i.indrelid = fk.rel AND i.indisunique
        LOOP
          IF idx.has_exprs THEN
            RAISE EXCEPTION 'unsupported expression index %', idx.name;
          END IF;
          CONTINUE WHEN NOT (fk.col = ANY(idx.cols));

          cmp := CASE WHEN idx.nulls_not_distinct THEN 'IS NOT DISTINCT FROM' ELSE '=' END;
          SELECT coalesce(string_agg(format(' AND dst.%1$I %2$s src.%1$I', k.c, cmp), ''), '') INTO matches
          FROM unnest(idx.cols) AS k(c) WHERE k.c <> fk.col;

          -- The predicate is evaluated on the row through a one-row subquery, where its column names resolve.
          src_pred := CASE WHEN idx.pred IS NULL THEN ''
                      ELSE format(' AND EXISTS (SELECT 1 FROM (SELECT src.*) AS p WHERE %s)', idx.pred) END;
          dst_pred := CASE WHEN idx.pred IS NULL THEN ''
                      ELSE format(' AND EXISTS (SELECT 1 FROM (SELECT dst.*) AS p WHERE %s)', idx.pred) END;

          EXECUTE format(
            'DELETE FROM %1$I.%2$I AS src WHERE src.%3$I = $1%4$s'
            ' AND EXISTS (SELECT 1 FROM %1$I.%2$I AS dst WHERE dst.%3$I = $2%5$s%6$s)',
            schema_name, fk.tbl, fk.col, src_pred, matches, dst_pred)
          USING source_id, target_id;
        END LOOP;

        EXECUTE format('UPDATE %1$I.%2$I SET %3$I = $2 WHERE %3$I = $1', schema_name, fk.tbl, fk.col)
        USING source_id, target_id;
        GET DIAGNOSTICS moved = ROW_COUNT;

        IF moved > 0 THEN
          result := result || jsonb_build_object(fk.tbl, moved);
        END IF;
      END LOOP;

      RETURN result;
    END;
    $$ LANGUAGE plpgsql
    """)
  end

  def down,
    do: execute("DROP FUNCTION IF EXISTS public.rr_merge_app_rows(text, text, text, text[])")
end
