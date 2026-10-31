defmodule ReviewRelay.Workers.Delivery do
  @moduledoc """
  Delivery pass of one tenant (every 15 s): new-review, SLA and draft-ready notifications, webhook bridge, email,
  Web Push, Telegram, digests and webhooks — implemented by `ReviewRelay.Notifications.Delivery.run_tenant/1`.
  """
  use Oban.Worker,
    queue: :delivery,
    max_attempts: 1,
    unique: [keys: [:tenant_id], states: [:available, :scheduled, :executing, :retryable], period: :infinity]

  alias ReviewRelay.Workers.TenantJob

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"tenant_id" => tenant_id}}) do
    TenantJob.with_enabled_tenant(tenant_id, fn tenant ->
      TenantJob.step(tenant, "notification delivery", fn -> ReviewRelay.Notifications.Delivery.run_tenant(tenant.id) end)

      :ok
    end)
  end
end
