defmodule Revadra.Intelligence.StatusSources do
  @moduledoc """
  Read side of the "Store-Status" tab: service-status sources and active events, release gates (rollout signals)
  and their acknowledgement (`acknowledgeReleaseGate`). The sync/evaluation logic belongs to Settings.
  """

  import Ecto.Query
  alias Revadra.Intelligence.Util
  alias Revadra.UserError

  @doc "Service-status integrations visible for the apps (workspace-wide sources apply to every app)."
  def integrations(tenant_id, app_ids) do
    tenant_id
    |> Util.all(
      from(i in "service_status_integrations",
        order_by: [asc: i.name],
        select: %{id: i.id, app_id: i.app_id, name: i.name, provider: i.provider, enabled: i.enabled}
      )
    )
    |> Enum.filter(&(is_nil(&1.app_id) or &1.app_id in app_ids))
  end

  @doc "Active (unresolved) service events of visible sources, newest first (max 100)."
  def active_events(tenant_id, app_ids) do
    tenant_id
    |> Util.all(
      from(e in "service_status_events",
        join: i in "service_status_integrations",
        on: i.id == e.integration_id,
        where: is_nil(e.resolved_at),
        order_by: [desc: e.updated_at],
        limit: 100,
        select: %{
          id: e.id,
          state: e.state,
          title: e.title,
          started_at: e.started_at,
          source_url: e.source_url,
          integration_name: i.name,
          app_id: i.app_id
        }
      )
    )
    |> Enum.filter(&(is_nil(&1.app_id) or &1.app_id in app_ids))
  end

  @doc "Release gates of the apps (hold, warning, acknowledged, clear; by score)."
  def gates(tenant_id, app_ids) do
    Util.all(
      tenant_id,
      from(g in "release_gates",
        join: a in "apps",
        on: a.id == g.app_id,
        where: g.app_id in ^app_ids,
        order_by: [
          asc:
            fragment("CASE ? WHEN 'hold' THEN 0 WHEN 'warning' THEN 1 WHEN 'acknowledged' THEN 2 ELSE 3 END", g.state),
          desc: g.score,
          desc: g.updated_at
        ],
        select: %{
          id: g.id,
          app_id: g.app_id,
          app_name: a.name,
          app_version: g.app_version,
          state: g.state,
          score: g.score,
          reason: g.reason
        }
      )
    )
  end

  @doc "Acknowledges a gate in state warning/hold (baseline for later re-evaluation)."
  def acknowledge_gate(tenant_id, id, actor) do
    opts = Util.ash_opts(tenant_id, actor)

    case Ash.get(Revadra.Settings.ReleaseGate, id, opts ++ [not_found_error?: false]) do
      {:ok, %{state: state} = gate} when state in ["warning", "hold"] ->
        if Revadra.Intelligence.Apps.accessible?(actor, gate.app_id) do
          now = Util.now()

          with {:ok, _} <-
                 gate
                 |> Ash.Changeset.for_update(:update, %{
                   state: "acknowledged",
                   acknowledged_score: gate.score,
                   acknowledged_at: now
                 })
                 |> Ash.update(opts),
               do: :ok
        else
          not_acknowledgeable()
        end

      _ ->
        not_acknowledgeable()
    end
  end

  defp not_acknowledgeable,
    do: {:error, UserError.new("Release Gate kann nicht bestätigt werden.", "The release gate cannot be acknowledged.")}
end
