ExUnit.start(exclude: [:external])
MetriOwl.SettingsFixtures.warm_tenant_migrations!()
MetriOwl.TestTenants.ensure!()
Ecto.Adapters.SQL.Sandbox.mode(MetriOwl.Repo, :manual)
