ExUnit.start(exclude: [:external])
Revadra.TestTenants.ensure!()
Ecto.Adapters.SQL.Sandbox.mode(Revadra.Repo, :manual)
