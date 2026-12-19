defmodule MetriOwl.Workers.SupportGitHubEvent do
  @moduledoc """
  One webhook event of a GitHub issue or comment for the support inbox (queue `processing`, change
  `add-github-issues-inbox`). Queued by the webhook controller through `MetriOwl.Support.GitHubIssues.enqueue_event/4`
  with the fields of the event; unique per tenant and `X-GitHub-Delivery` for 24 hours, so a delivery GitHub sends
  twice is applied once. The tenant is checked first; the upserts are idempotent, so a retry never doubles anything.
  """
  use Oban.Worker,
    queue: :processing,
    max_attempts: 5,
    unique: [period: 86_400, fields: [:worker, :args], keys: [:tenant_id, :delivery]]

  alias MetriOwl.Support.GitHubIssues
  alias MetriOwl.Workers.TenantJob

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"tenant_id" => tenant_id} = args}) do
    TenantJob.with_enabled_tenant(tenant_id, fn tenant -> GitHubIssues.apply_event(tenant.id, args) end)
  end

  def perform(%Oban.Job{}), do: {:cancel, :invalid_args}
end
