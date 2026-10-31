defmodule ReviewRelay.Release do
  @moduledoc """
  Release tasks (`bin/reviewrelay eval "ReviewRelay.Release.migrate()"`): migrates the public schema and every tenant schema.
  The Docker entrypoint runs this before starting the app.
  """
  @app :reviewrelay

  def migrate do
    load_app()

    for repo <- repos() do
      {:ok, _, _} = Ecto.Migrator.with_repo(repo, &Ecto.Migrator.run(&1, :up, all: true))

      {:ok, _, _} =
        Ecto.Migrator.with_repo(repo, fn repo ->
          for prefix <- repo.all_tenants() do
            Ecto.Migrator.run(repo, tenant_migrations_path(repo), :up, all: true, prefix: prefix)
          end
        end)
    end

    :ok
  end

  def rollback(repo, version) do
    load_app()
    {:ok, _, _} = Ecto.Migrator.with_repo(repo, &Ecto.Migrator.run(&1, :down, to: version))
  end

  defp tenant_migrations_path(repo) do
    priv = :code.priv_dir(@app) |> to_string()
    _ = repo
    Path.join([priv, "repo", "tenant_migrations"])
  end

  defp repos, do: Application.fetch_env!(@app, :ecto_repos)

  defp load_app do
    Application.ensure_all_started(:ssl)
    Application.load(@app)
  end
end
