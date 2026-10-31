ExUnit.start(exclude: [:external])
ReviewRelay.SettingsFixtures.warm_tenant_migrations!()
ReviewRelay.TestTenants.ensure!()
Ecto.Adapters.SQL.Sandbox.mode(ReviewRelay.Repo, :manual)
