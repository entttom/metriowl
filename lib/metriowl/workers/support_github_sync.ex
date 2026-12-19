defmodule MetriOwl.Workers.SupportGitHubSync do
  @moduledoc """
  Abgleich of the GitHub issues in the support inbox of one tenant (queue `polling`, change `add-github-issues-inbox`):
  backfill of newly switched-on repositories and missed events of the others (`MetriOwl.Support.GitHubIssues.sync_tenant/1`).
  Hourly from `MetriOwl.Workers.Scheduler`, at once after switching a repository on (`enqueue/1`); while a backfill has
  further pages the job queues itself again in 15 seconds. Unique per tenant while queued or running.
  """
  use Oban.Worker,
    queue: :polling,
    max_attempts: 3,
    unique: [period: :infinity, keys: [:tenant_id], states: [:available, :scheduled, :executing, :retryable]]

  alias MetriOwl.Support.GitHubIssues
  alias MetriOwl.Workers.TenantJob

  @doc "Queues a run for the tenant now (no-op while one is queued)."
  def enqueue(tenant_id) do
    if MetriOwl.DemoMode.outbound_allowed?(), do: %{tenant_id: tenant_id} |> new() |> Oban.insert()
    :ok
  end

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"tenant_id" => tenant_id}}) do
    TenantJob.with_enabled_tenant(tenant_id, fn tenant ->
      case GitHubIssues.sync_tenant(tenant.id) do
        %{more: true} -> {:snooze, 15}
        _ -> :ok
      end
    end)
  end

  def perform(%Oban.Job{}), do: {:cancel, :invalid_args}
end
