defmodule Revadra.Intelligence.Processing do
  @moduledoc """
  Product-intelligence steps of the processing pass (owner: Intelligence), in the order of `src/worker.ts`:
  triage rules → incident detection → feature requests → GitHub issue sync → feature-request GitHub sync →
  follow-ups (5) → severity SLA (when `clocks[:advanced]`, i.e. right after advanced intelligence) → abuse detection
  (when `clocks[:abuse]`) → competitor and feedback-source polls (when `clocks[:hourly]`).

  Every step is isolated: a failing step is logged and reported as `{:error, reason}` in the result map, the
  remaining steps still run.
  """

  require Logger

  alias Revadra.Intelligence.{
    AbuseDetection,
    FeatureRequests,
    FeedbackHub,
    Followups,
    ProductIntelligence,
    SeveritySla,
    Triage
  }

  @doc "Runs the intelligence steps for a tenant. `clocks` tells which periodic steps are due. Returns `{:ok, map}`."
  def run_tenant(tenant_id, clocks \\ %{}) do
    clocks = Map.new(clocks)

    steps =
      [
        triage: fn -> Triage.apply_rules(tenant_id) end,
        incidents: fn -> ProductIntelligence.detect_incidents(tenant_id) end,
        feature_requests: fn -> FeatureRequests.detect(tenant_id) end,
        github_sync: fn -> ProductIntelligence.sync_github_states(tenant_id) end,
        feature_github_sync: fn -> FeatureRequests.sync_github_states(tenant_id) end,
        followups: fn -> Followups.process(tenant_id, 5) end
      ] ++
        if(clocks[:advanced], do: [severity_sla: fn -> SeveritySla.apply(tenant_id) end], else: []) ++
        if(clocks[:abuse], do: [abuse: fn -> AbuseDetection.detect(tenant_id) end], else: []) ++
        if(clocks[:hourly],
          do: [
            competitors: fn -> FeedbackHub.poll_all_competitors(tenant_id) end,
            feedback_sources: fn -> FeedbackHub.poll_all_feedback_sources(tenant_id) end
          ],
          else: []
        )

    {:ok, Map.new(steps, fn {name, step} -> {name, run_step(tenant_id, name, step)} end)}
  end

  defp run_step(tenant_id, name, step) do
    step.()
  rescue
    error ->
      Logger.warning("[worker] intelligence step #{name} failed for tenant #{tenant_id}: #{Exception.message(error)}")
      {:error, Exception.message(error)}
  end
end
