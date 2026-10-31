defmodule ReviewRelay.Settings.DbStatus do
  @moduledoc """
  Database status of a tenant for the diagnostics page (replaces `databaseIntegrityReport` of
  `src/lib/db/integrity.ts`): applied vs. shipped tenant migrations, missing tables (compared with the Ash
  resources of the tenant schema) and missing triggers.
  """

  import Ecto.Query
  alias ReviewRelay.{Repo, Tenancy}

  @triggers ~w(reviews_auto_edit_version review_drafts_auto_version_and_source incident_github_closed_reopen_reviews)

  def report(tenant_id) do
    prefix = Tenancy.prefix(tenant_id)
    applied = applied_migrations(prefix)
    expected = expected_migrations()
    tables = MapSet.new(ReviewRelay.Settings.TenantExport.tables(prefix))

    missing_tables =
      tenant_tables()
      |> Enum.reject(&MapSet.member?(tables, &1))
      |> Enum.sort()

    missing_triggers = @triggers -- triggers(prefix)
    pending = expected -- applied

    %{
      ok: pending == [] and missing_tables == [] and missing_triggers == [],
      applied: length(applied),
      expected: length(expected),
      pending: pending,
      tables: MapSet.size(tables),
      missing_tables: missing_tables,
      missing_triggers: missing_triggers,
      server_version: server_version()
    }
  end

  defp applied_migrations(prefix) do
    case Repo.query(
           "SELECT 1 FROM information_schema.tables WHERE table_schema = $1 AND table_name = 'schema_migrations'",
           [prefix]
         ) do
      {:ok, %{rows: [_ | _]}} ->
        Repo.all(from(m in "schema_migrations", select: m.version, order_by: m.version), prefix: prefix)

      _ ->
        []
    end
  end

  defp expected_migrations do
    :reviewrelay
    |> Application.app_dir("priv/repo/tenant_migrations")
    |> Path.join("*.exs")
    |> Path.wildcard()
    |> Enum.map(fn file -> file |> Path.basename() |> String.split("_", parts: 2) |> hd() |> String.to_integer() end)
    |> Enum.sort()
  end

  defp triggers(prefix) do
    %{rows: rows} =
      Repo.query!(
        "SELECT DISTINCT trigger_name FROM information_schema.triggers WHERE trigger_schema = $1",
        [prefix]
      )

    List.flatten(rows)
  end

  defp tenant_tables do
    for domain <- Application.get_env(:reviewrelay, :ash_domains, []),
        resource <- Ash.Domain.Info.resources(domain),
        Ash.Resource.Info.multitenancy_strategy(resource) == :context,
        uniq: true,
        do: AshPostgres.DataLayer.Info.table(resource)
  end

  defp server_version do
    case Repo.query("SHOW server_version", []) do
      {:ok, %{rows: [[version]]}} -> version
      _ -> "?"
    end
  end
end
