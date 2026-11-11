defmodule ReviewRelay.Repo.TenantMigrations.GooglePackageNameUnique do
  @moduledoc """
  One Google Play package name per tenant (`apps_google_package_name_unique`): a unique index on
  `lower(google_package_name)` for rows with a package name (`NULL` and `''` from imported data mean "none", so they
  never collide).

  Generated with `mix ash_postgres.generate_migrations`, then made robust for existing data: a tenant schema that
  already holds two apps with the same package name (case-insensitive) is not changed. No row is deleted or
  rewritten; the migration logs a warning with the number of duplicate package names and leaves that schema without
  the index (the domain still rejects new duplicates under the `android-app:<tenant>` lock). Once the duplicates
  are resolved, rolling back and re-running this migration (or creating the index by hand) adds it.
  """

  use Ecto.Migration

  import Ecto.Query

  require Logger

  def up do
    duplicates = duplicate_package_names()

    if duplicates == 0 do
      create_if_not_exists index(:apps, ["lower(google_package_name)"],
                             name: "apps_google_package_name_unique",
                             unique: true,
                             where: "google_package_name IS NOT NULL AND google_package_name <> ''"
                           )
    else
      Logger.warning(
        "[migration] #{prefix() || "public"}.apps has #{duplicates} duplicate Google Play package name(s); " <>
          "apps_google_package_name_unique was not created. Resolve the duplicates, then roll back and re-run " <>
          "this migration for the schema (or create the index by hand)."
      )
    end
  end

  def down do
    drop_if_exists index(:apps, ["lower(google_package_name)"], name: "apps_google_package_name_unique")
  end

  # Ecto quotes the schema prefix; no SQL is built by interpolation.
  defp duplicate_package_names do
    query =
      from(a in "apps",
        where: not is_nil(a.google_package_name) and a.google_package_name != "",
        group_by: fragment("lower(?)", a.google_package_name),
        having: count() > 1,
        select: fragment("lower(?)", a.google_package_name)
      )

    query |> repo().all(prefix: prefix(), log: false) |> length()
  end
end
