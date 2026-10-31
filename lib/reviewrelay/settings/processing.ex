defmodule ReviewRelay.Settings.Processing do
  @moduledoc """
  Settings/extension automation steps (owner: Settings, port of `src/lib/extension-automation.ts`,
  `syncSupportTickets(20)` and `runScheduledRestoreDrill`).

  `run_tenant(tenant_id, clocks)` runs one processing pass for a tenant. `clocks` is a map of the last run time
  (Unix milliseconds) per periodic step; a missing key means "due". The scheduler keeps the returned `:clocks` map
  per tenant and passes it to the next call (one clock per tenant, as in the Node.js version). `clocks[:now]`
  (milliseconds) may override the current time (tests). With `scheduler: true` the map is the scheduler's due-clock
  map instead (`ReviewRelay.Workers.Processing`).

  | step | interval |
  |---|---|
  | `:support_tickets` – support-ticket status sync (20 tickets) | every pass |
  | `:issues` – issue-link state sync | 15 min |
  | `:release_gates` – release gate evaluation | 10 min |
  | `:status` – service-status sync | 10 min |
  | `:backup` – external backup (itself skipped while the last backup is younger than 23 h) | 1 h |
  | `:restore_test` – weekly restore test of the last external backup | checked every 6 h |
  | `:restore_drill` – daily restore drill (itself skipped while the last drill is younger than 24 h) | checked hourly |

  Returns `{:ok, %{support_tickets: …, issues: …, …, clocks: new_clocks}}`; a failing step is reported as
  `%{error: message}` and never stops the other steps.
  """

  alias ReviewRelay.Settings.{ExternalBackup, IssueSync, ReleaseGates, RestoreDrills, ServiceStatus, SupportTickets}

  @minute 60_000
  @intervals [
    issues: 15 * @minute,
    release_gates: 10 * @minute,
    status: 10 * @minute,
    backup: 60 * @minute,
    restore_test: 6 * 60 * @minute,
    restore_drill: 60 * @minute
  ]

  @doc "Support tickets, issue links, release gates, service status, external backup, restore check (`clocks` tells which are due)."
  def run_tenant(tenant_id, clocks \\ %{}) do
    now = Map.get(clocks, :now) || System.system_time(:millisecond)
    clocks = clocks |> Map.delete(:now) |> from_scheduler(now)

    result = %{support_tickets: safe(fn -> SupportTickets.sync(tenant_id, 20) end)}

    {result, clocks} =
      Enum.reduce(@intervals, {result, clocks}, fn {step, interval}, {acc, clocks} ->
        if now - Map.get(clocks, step, 0) >= interval do
          {Map.put(acc, step, safe(fn -> run_step(step, tenant_id, now) end)), Map.put(clocks, step, now)}
        else
          {acc, clocks}
        end
      end)

    {:ok, Map.put(result, :clocks, clocks)}
  end

  # The worker pass (`ReviewRelay.Workers.Processing`) passes the scheduler's clock map (`%{release_gates: true, …}`:
  # which periodic steps are due now) with `scheduler: true` instead of last-run times. Translate it: a due clock
  # means "run now", a missing clock means "not due in this pass".
  @scheduler_clocks [
    issues: :issue_links,
    release_gates: :release_gates,
    status: :service_status,
    backup: :external_backup,
    restore_test: :restore_check,
    restore_drill: :restore_check
  ]

  defp from_scheduler(clocks, now) do
    if Map.get(clocks, :scheduler) == true do
      Map.new(@scheduler_clocks, fn {step, clock} -> {step, if(clocks[clock] == true, do: 0, else: now)} end)
    else
      clocks
    end
  end

  defp run_step(:issues, tenant_id, _now), do: IssueSync.sync(tenant_id)
  defp run_step(:release_gates, tenant_id, _now), do: ReleaseGates.evaluate(tenant_id)
  defp run_step(:status, tenant_id, _now), do: ServiceStatus.sync(tenant_id)
  defp run_step(:backup, tenant_id, _now), do: unwrap(ExternalBackup.run_backup(tenant_id, false))
  defp run_step(:restore_drill, tenant_id, _now), do: RestoreDrills.run_scheduled(tenant_id)

  defp run_step(:restore_test, tenant_id, now) do
    settings = ExternalBackup.get(tenant_id)

    due =
      settings != nil and settings.enabled and settings.last_backup_at != nil and
        (is_nil(settings.last_restore_test_at) or
           now - DateTime.to_unix(settings.last_restore_test_at, :millisecond) >= 7 * 24 * 60 * @minute)

    if due, do: unwrap(ExternalBackup.run_restore_test(tenant_id)), else: %{skipped: true}
  end

  defp unwrap({:ok, value}), do: value
  defp unwrap({:error, %ReviewRelay.UserError{en: en}}), do: %{error: en}
  defp unwrap({:error, other}), do: %{error: inspect(other)}

  defp safe(fun) do
    fun.()
  rescue
    error -> %{error: Exception.message(error)}
  end
end
