ExUnit.start(exclude: [:external])
Revadra.SettingsFixtures.warm_tenant_migrations!()
Revadra.TestTenants.ensure!()
Ecto.Adapters.SQL.Sandbox.mode(Revadra.Repo, :manual)
