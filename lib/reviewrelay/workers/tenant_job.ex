defmodule ReviewRelay.Workers.TenantJob do
  @moduledoc """
  Helpers for per-tenant jobs: the tenant is re-checked before every pass (a tenant disabled or deleted in the server
  admin stops at once) and every step is guarded, so one failing step never stops the rest of the pass.
  """
  require Logger

  @doc "Runs `fun` when the tenant is still enabled; otherwise cancels the job."
  def with_enabled_tenant(tenant_id, fun) do
    case ReviewRelay.Tenants.enabled(tenant_id) do
      nil -> {:cancel, :tenant_disabled}
      tenant -> fun.(tenant)
    end
  end

  @doc "Runs one step and logs instead of raising."
  def step(tenant, label, fun) do
    fun.()
  rescue
    error ->
      Logger.error("[worker:#{tenant.slug}] #{label} failed: #{Exception.message(error)}")
      {:error, error}
  catch
    kind, reason ->
      Logger.error("[worker:#{tenant.slug}] #{label} failed: #{inspect({kind, reason})}")
      {:error, reason}
  end

  @doc """
  Args of a job in the per-tenant processing lane (`ReviewRelay.Workers.StorePoll`, `ReviewRelay.Workers.Processing`):
  both workers are unique on `[:tenant_id, :lane]` across workers, so only one pass per tenant is queued or running.
  """
  def lane_args(tenant_id, clocks), do: %{tenant_id: tenant_id, lane: "processing", clocks: clocks}

  @doc "Clock map from job args (string keys) to atom keys."
  def clocks(args) do
    args
    |> Map.get("clocks", %{})
    |> Enum.flat_map(fn {key, value} ->
      case Enum.find(Map.keys(ReviewRelay.Workers.Scheduler.clock_intervals()), &(Atom.to_string(&1) == key)) do
        nil -> []
        atom -> [{atom, value == true}]
      end
    end)
    |> Map.new()
  end
end
