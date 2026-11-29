defmodule MetriOwl.Insights.AnalystData do
  @moduledoc """
  Read side of the analyst page (`/intelligence/analyst`), shared by the LiveView and the public API: the apps the
  actor may analyse, knowledge facts, evidence packs (admins) and simulation runs (admins). Ash policies apply.
  """

  require Ash.Query

  alias MetriOwl.Insights.{Analyst, KnowledgeFact, SimulationRun, SQL}

  @doc "Apps the actor may access (`%{id, name}`, by name)."
  def apps(tenant_id, actor) do
    ids = Analyst.allowed_app_ids(tenant_id, actor)

    SQL.run(tenant_id, fn ->
      MetriOwl.Repo.query!("SELECT id,name FROM apps WHERE id=ANY($1) ORDER BY name,id", [ids])
      |> SQL.rows()
      |> Enum.map(&%{id: &1["id"], name: &1["name"]})
    end)
  end

  @doc "Active and proposed facts (max. 80) of the given apps (`apps/2` rows) and workspace-wide facts, with app name."
  def facts(_actor, []), do: []

  def facts(actor, allowed) do
    names = Map.new(allowed, &{&1.id, &1.name})

    KnowledgeFact
    |> Ash.Query.filter(status != "rejected")
    |> Ash.Query.sort(status: :asc, confidence: :desc, updated_at: :desc)
    |> Ash.Query.limit(80)
    |> Ash.read!(MetriOwl.Tenancy.opts(actor))
    |> Enum.filter(&(is_nil(&1.app_id) or Map.has_key?(names, &1.app_id)))
    |> Enum.map(&Map.put(Map.from_struct(&1), :app_name, Map.get(names, &1.app_id)))
  end

  @doc "Latest 50 evidence packs of the given apps (`apps/2` rows) and workspace-wide packs."
  def packs(_actor, []), do: []

  def packs(actor, allowed) do
    names = Map.new(allowed, &{&1.id, &1.name})
    ids = Enum.map(allowed, & &1.id)

    MetriOwl.Intelligence.EvidencePack
    |> Ash.Query.filter(is_nil(app_id) or app_id in ^ids)
    |> Ash.Query.sort(created_at: :desc)
    |> Ash.Query.limit(50)
    |> Ash.read!(MetriOwl.Tenancy.opts(actor))
    |> Enum.map(&%{id: &1.id, title: &1.title, created_at: &1.created_at, app_name: Map.get(names, &1.app_id)})
  end

  @doc "Latest 20 simulation runs (admins; the Ash policy hides them from everybody else)."
  def simulations(actor) do
    SimulationRun
    |> Ash.Query.sort(created_at: :desc)
    |> Ash.Query.limit(20)
    |> Ash.read!(MetriOwl.Tenancy.opts(actor))
  end
end
