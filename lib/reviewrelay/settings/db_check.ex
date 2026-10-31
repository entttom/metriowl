defmodule ReviewRelay.Settings.DbCheck do
  @moduledoc """
  Database check of the whole server (port of `src/scripts/db-check.ts`, run with `bin/db-check` or
  `ReviewRelay.Release.check/0`).

  * `control`: migrations of the `public` schema (applied vs. shipped).
  * every enabled tenant: `ReviewRelay.Settings.DbStatus.report/1` (tenant migrations, tables, triggers) plus the
    consistency of the login directory with the tenant's users: one entry per user, users without email, entries
    missing or with a stale `enabled` flag, entries of deleted users and enabled users whose email does not resolve
    to them through the directory.
  * disabled tenants are listed as skipped (as in the TS script).

  `run/0` returns `{ok?, reports}`; every report is a JSON-encodable map.
  """

  import Ecto.Query
  require Ash.Query

  alias ReviewRelay.{LoginDirectory, Repo, Tenancy}
  alias ReviewRelay.Settings.DbStatus

  def run do
    control = control_report()

    tenants =
      Enum.map(ReviewRelay.Tenants.list(true), fn tenant ->
        if tenant.enabled,
          do: tenant_report(tenant),
          else: %{
            scope: "tenant",
            tenant: to_string(tenant.slug),
            enabled: false,
            skipped: true,
            reason: "disabled tenant databases are not opened by normal runtime maintenance"
          }
      end)

    reports = [control | tenants]
    {Enum.all?(reports, &(&1[:skipped] == true or &1.ok)), reports}
  end

  @doc "Migration status of the `public` schema."
  def control_report do
    applied = Repo.all(from(m in "schema_migrations", select: m.version, order_by: m.version), prefix: "public")
    expected = migration_versions("priv/repo/migrations")
    pending = expected -- applied
    %{scope: "control", ok: pending == [], applied: length(applied), expected: length(expected), pending: pending}
  end

  @doc "Integrity report and login-directory consistency of one tenant."
  def tenant_report(tenant) do
    report = DbStatus.report(tenant.id)
    directory = login_directory_report(tenant.id)

    Map.merge(report, %{
      scope: "tenant",
      tenant: to_string(tenant.slug),
      enabled: true,
      ok: report.ok and directory.ok,
      login_directory: directory
    })
  end

  @doc "Login directory vs. users of a tenant (`loginDirectory` of db-check.ts)."
  def login_directory_report(tenant_id) do
    users =
      ReviewRelay.Accounts.User
      |> Ash.Query.select([:id, :email, :enabled])
      |> Ash.read!(Tenancy.system_opts(tenant_id))

    entries =
      ReviewRelay.Control.LoginDirectory
      |> Ash.Query.filter(tenant_id == ^tenant_id)
      |> Ash.read!(actor: ReviewRelay.Actor.system())

    by_user = Map.new(entries, &{&1.user_id, &1.enabled})
    user_ids = MapSet.new(users, & &1.id)
    blank? = fn user -> String.trim(to_string(user.email || "")) == "" end

    missing_email = for user <- users, blank?.(user), do: user.id
    missing_or_stale = for user <- users, Map.get(by_user, user.id) != user.enabled, do: user.id
    extra = for entry <- entries, not MapSet.member?(user_ids, entry.user_id), do: entry.user_id

    unresolved =
      for user <- users,
          user.enabled and not blank?.(user),
          not Enum.any?(
            LoginDirectory.candidates(to_string(user.email)),
            &(&1.tenant_id == tenant_id and &1.user_id == user.id)
          ),
          do: user.id

    %{
      ok:
        length(entries) == length(users) and missing_email == [] and missing_or_stale == [] and extra == [] and
          unresolved == [],
      users: length(users),
      entries: length(entries),
      missing_email: missing_email,
      missing_or_stale: missing_or_stale,
      extra: extra,
      unresolved: unresolved
    }
  end

  defp migration_versions(dir) do
    :reviewrelay
    |> Application.app_dir(dir)
    |> Path.join("*.exs")
    |> Path.wildcard()
    |> Enum.map(fn file -> file |> Path.basename() |> String.split("_", parts: 2) |> hd() |> String.to_integer() end)
    |> Enum.sort()
  end
end
