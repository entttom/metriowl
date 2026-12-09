defmodule MetriOwl.Workers.SupportPush do
  @moduledoc """
  Delivery of push notifications to app users (queue `delivery`, `MetriOwl.Support.Push`). Args carry the `tenant_id`
  (checked first: a disabled tenant cancels the job) and a `kind`:

  * `"reply"` (`message_id`) – a reply of the team,
  * `"announcement"` (`announcement_id`) – fans an announcement out to one job per matching installation,
  * `"announcement_to"` (`announcement_id`, `installation_ref`) – the push of an announcement to one installation.

  At most 5 attempts with an exponential backoff (30 s, 1 min, 2 min, …) for busy or unreachable providers; every
  other outcome (sent, token removed, credential refused, nothing to send) ends the job. Unique per message resp.
  announcement and installation, so a job is never queued twice. No error text of a provider is kept: the job returns
  an error atom only.
  """
  use Oban.Worker,
    queue: :delivery,
    max_attempts: 5,
    unique: [
      period: :infinity,
      fields: [:worker, :args],
      keys: [:tenant_id, :kind, :message_id, :announcement_id, :installation_ref],
      states: [:available, :scheduled, :executing, :retryable, :completed]
    ]

  alias MetriOwl.Support.Push
  alias MetriOwl.Workers.TenantJob

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"tenant_id" => tenant_id, "kind" => kind} = args}) do
    TenantJob.with_enabled_tenant(tenant_id, fn tenant ->
      run(kind, tenant.id, args)
    end)
  end

  def perform(%Oban.Job{}), do: {:cancel, :invalid_args}

  defp run("reply", tenant_id, %{"message_id" => message_id}), do: Push.deliver_reply(tenant_id, message_id)
  defp run("announcement", tenant_id, %{"announcement_id" => id}), do: Push.fan_out_announcement(tenant_id, id)

  defp run("announcement_to", tenant_id, %{"announcement_id" => id, "installation_ref" => ref}),
    do: Push.deliver_announcement(tenant_id, id, ref)

  defp run(_kind, _tenant_id, _args), do: {:cancel, :invalid_args}

  @impl Oban.Worker
  def backoff(%Oban.Job{attempt: attempt}), do: 30 * Integer.pow(2, max(attempt - 1, 0))
end
