defmodule MetriOwl.Intelligence.Commands do
  @moduledoc """
  The intelligence actions with their role checks, shared by the web forms (`MetriOwlWeb.IntelligenceLive.Actions`)
  and the public API (`MetriOwl.Intelligence.APIOperations`), so both are protected the same way.

  Rules (former POST routes of the Node.js version):

    * known issues, incidents, advanced intelligence, automation, anomalies, release gates, service status, approval
      rules, competitors and feedback sources: tenant admins only;
    * feedback `add`, `status`, `link` and `decision`: editors, on feedback of apps they can access (app-less feedback
      and sources stay admin-only).

  Inputs are atom-keyed maps in the shape the domain functions take. Results: `:ok`, `{:ok, value}`,
  `{:error, :forbidden}`, `{:error, %MetriOwl.UserError{}}` or the domain error.
  """

  alias MetriOwl.{Actor, UserError}

  alias MetriOwl.Intelligence.{
    AbuseDetection,
    ApprovalRules,
    FeatureRequests,
    FeedbackHub,
    Followups,
    ProductIntelligence,
    SeveritySla,
    Triage,
    Util,
    VocManagement
  }

  @doc "`:ok` for tenant admins, else `{:error, :forbidden}`."
  def admin(%Actor{} = actor), do: if(Actor.admin?(actor), do: :ok, else: {:error, :forbidden})
  def admin(_), do: {:error, :forbidden}

  @doc "`:ok` for editors and admins, else `{:error, :forbidden}`."
  def editor(%Actor{} = actor), do: if(Actor.editor?(actor), do: :ok, else: {:error, :forbidden})
  def editor(_), do: {:error, :forbidden}

  defp tid(actor), do: actor.tenant_id
  defp blank?(value), do: value in [nil, ""]

  # -- Known issues and incidents -------------------------------------------------------------------------------------

  @doc "Creates a known issue (`app_id` and `title` required). Returns `{:ok, id}`."
  def create_known_issue(actor, attrs) do
    with :ok <- admin(actor) do
      if blank?(attrs[:app_id]) or blank?(attrs[:title]) do
        {:error, UserError.new("App und Titel sind erforderlich.", "App and title are required.")}
      else
        ProductIntelligence.create_known_issue(tid(actor), attrs, actor)
      end
    end
  end

  @doc "Updates a known issue; keys missing from `attrs` keep their value."
  def update_known_issue(actor, id, attrs) do
    with :ok <- admin(actor) do
      if blank?(id),
        do: {:error, UserError.new("Known Issue fehlt.", "Known issue is missing.")},
        else: ProductIntelligence.update_known_issue(tid(actor), id, attrs, actor)
    end
  end

  @doc "Sets an incident to `monitoring` or `resolved`."
  def set_incident_status(actor, id, status) when status in ["monitoring", "resolved"] do
    with :ok <- admin(actor), do: ProductIntelligence.set_incident_status(tid(actor), id, status, actor)
  end

  def set_incident_status(_actor, _id, _status),
    do: {:error, UserError.new("Ungültiger Incident-Status.", "Invalid incident status.")}

  @doc "Promotes an incident to a known issue. Returns `{:ok, known_issue_id}`."
  def promote_incident(actor, id) do
    with :ok <- admin(actor), do: ProductIntelligence.promote_incident(tid(actor), id, actor)
  end

  @doc """
  Creates (once) the GitHub issue of an incident, known issue or feature request in `repository` (one of the app's
  repositories; nil or blank means the app's default): `{:ok, %{number, html_url, repo}}`.
  """
  def create_github_issue(actor, type, id, repository \\ nil)

  def create_github_issue(actor, :feature_request, id, repository) do
    with :ok <- admin(actor), do: FeatureRequests.create_github_issue(tid(actor), id, actor, repository)
  end

  def create_github_issue(actor, type, id, repository) when type in [:incident, :known_issue] do
    with :ok <- admin(actor), do: ProductIntelligence.create_github_issue(tid(actor), type, id, actor, repository)
  end

  @doc "Links a known issue to a further app."
  def link_known_issue(actor, known_issue_id, app_id) do
    with :ok <- admin(actor), do: VocManagement.link_known_issue(tid(actor), known_issue_id, app_id, actor)
  end

  @doc "Removes the link of a known issue to an app."
  def unlink_known_issue(actor, known_issue_id, app_id) do
    with :ok <- admin(actor), do: VocManagement.unlink_known_issue(tid(actor), known_issue_id, app_id, actor)
  end

  # -- Advanced intelligence ------------------------------------------------------------------------------------------

  @doc """
  Recalculates the advanced analyses (`Insights.Processing.run_tenant/2` with `advanced: true`) and applies the
  severity SLAs. Returns `{:ok, %{reviews, incidents, escalated}}`.
  """
  def run_analyses(actor) do
    with :ok <- admin(actor) do
      case Util.contract(MetriOwl.Insights.Processing).run_tenant(tid(actor), %{advanced: true}) do
        # A failed step is stored as `{:error, message}` under its name (already logged by the processing module).
        {:ok, %{advanced: {:error, _}}} ->
          {:error,
           UserError.new(
             "Die Analysen konnten nicht neu berechnet werden. Bitte später erneut versuchen.",
             "The analyses could not be recalculated. Please try again later."
           )}

        {:ok, insights} ->
          severity = SeveritySla.apply(tid(actor))

          {:ok,
           %{
             reviews: advanced_count(insights, [:reviews, :processed]),
             incidents: advanced_count(insights, [:incidents, :updated]),
             escalated: severity.escalated
           }}
      end
    end
  end

  defp advanced_count(insights, path) do
    nested = if is_map(insights[:advanced]), do: get_in(insights, [:advanced | path])
    top = if is_map(insights[hd(path)]), do: get_in(insights, path)
    nested || top || 0
  end

  @doc "Creates or updates a release watchlist. Returns `{:ok, id}`."
  def save_watchlist(actor, input) do
    with :ok <- admin(actor), do: VocManagement.save_watchlist(tid(actor), input, actor)
  end

  @doc "Deletes a release watchlist."
  def delete_watchlist(actor, id) do
    with :ok <- admin(actor), do: VocManagement.delete_watchlist(tid(actor), id, actor)
  end

  @doc "Starts outage mode for an app. Returns `{:ok, id}`."
  def start_outage(actor, input) do
    with :ok <- admin(actor), do: VocManagement.start_outage(tid(actor), input, actor)
  end

  @doc "Ends an outage mode."
  def end_outage(actor, id) do
    with :ok <- admin(actor), do: VocManagement.end_outage(tid(actor), id, actor)
  end

  @doc "Upserts the roadmap link of a feature request."
  def save_roadmap_link(actor, input) do
    with :ok <- admin(actor), do: VocManagement.save_roadmap_link(tid(actor), input, actor)
  end

  @doc """
  Records a product decision for any decision target (admins); the target must be visible to the actor. Returns
  `{:ok, decision_id}`.
  """
  def record_decision(actor, input) do
    with :ok <- admin(actor),
         :ok <- decision_target_visible(input, actor),
         do: VocManagement.record_decision(tid(actor), input, actor)
  end

  defp decision_target_visible(%{entity_type: "incident", entity_id: id}, actor),
    do: visible(ProductIntelligence.get_incident(tid(actor), id, actor))

  defp decision_target_visible(%{entity_type: "known_issue", entity_id: id}, actor),
    do: visible(ProductIntelligence.get_known_issue(tid(actor), id, actor))

  defp decision_target_visible(%{entity_type: "feature_request", entity_id: id}, actor),
    do: visible(FeatureRequests.get(tid(actor), id, actor))

  defp decision_target_visible(%{entity_type: "feedback_item", entity_id: id}, actor),
    do: visible(FeedbackHub.get_item(tid(actor), id, actor))

  defp decision_target_visible(_input, _actor), do: :ok

  defp visible({:ok, _}), do: :ok
  defp visible(error), do: error

  @doc "Upserts the policy guardrails of an app."
  def save_guardrails(actor, input) do
    with :ok <- admin(actor), do: VocManagement.save_guardrails(tid(actor), input, actor)
  end

  @doc "Upserts the store metadata expectations of an app."
  def save_metadata(actor, input) do
    with :ok <- admin(actor), do: VocManagement.save_metadata(tid(actor), input, actor)
  end

  @doc "Generates an evidence pack. Returns `{:ok, id}`."
  def generate_evidence_pack(actor, entity_type, entity_id) do
    with :ok <- admin(actor), do: VocManagement.generate_evidence_pack(tid(actor), entity_type, entity_id, actor)
  end

  # -- Competitors ----------------------------------------------------------------------------------------------------

  @doc "Creates or updates a competitor. Returns `{:ok, id}`."
  def save_competitor(actor, input) do
    with :ok <- admin(actor), do: FeedbackHub.save_competitor(tid(actor), input, actor)
  end

  @doc "Deletes a competitor."
  def delete_competitor(actor, id) do
    with :ok <- admin(actor), do: FeedbackHub.delete_competitor(tid(actor), id, actor)
  end

  @doc "Imports the latest reviews of one competitor. Returns `{:ok, %{created}}`."
  def poll_competitor(actor, id) do
    with :ok <- admin(actor), do: FeedbackHub.poll_competitor(tid(actor), id)
  end

  @doc "Imports the latest reviews of every enabled competitor. Returns `{:ok, %{checked, created, failed}}`."
  def poll_all_competitors(actor) do
    with :ok <- admin(actor), do: {:ok, FeedbackHub.poll_all_competitors(tid(actor))}
  end

  # -- Feedback sources -----------------------------------------------------------------------------------------------

  @doc "Creates or updates a feedback source (endpoint and token stored encrypted). Returns `{:ok, id}`."
  def save_feedback_source(actor, input) do
    with :ok <- admin(actor), do: FeedbackHub.save_feedback_source(tid(actor), input, actor)
  end

  @doc "Deletes a feedback source and its items."
  def delete_feedback_source(actor, id) do
    with :ok <- admin(actor), do: FeedbackHub.delete_feedback_source(tid(actor), id, actor)
  end

  @doc "Polls one feedback source. Returns `{:ok, %{created, updated}}` or `{:error, %UserError{}}`."
  def poll_feedback_source(actor, id) do
    with :ok <- admin(actor), do: FeedbackHub.poll_feedback_source(tid(actor), id)
  end

  @doc "Polls every enabled feedback source. Returns `{:ok, %{checked, created, updated, failed}}`."
  def poll_all_feedback_sources(actor) do
    with :ok <- admin(actor), do: {:ok, FeedbackHub.poll_all_feedback_sources(tid(actor))}
  end

  # -- Feedback items -------------------------------------------------------------------------------------------------

  @doc """
  Adds manual feedback. `gate: :editor` (default) lets editors add feedback to sources of apps they can access;
  `gate: :admin` is the admin-only form of the automation page. Returns `{:ok, id}`.
  """
  def add_feedback(actor, input, gate \\ :editor)

  def add_feedback(actor, input, :admin) do
    with :ok <- admin(actor), do: FeedbackHub.add_manual_feedback(tid(actor), input, actor)
  end

  def add_feedback(actor, input, :editor) do
    with :ok <- editor(actor) do
      source = Enum.find(FeedbackHub.list_sources(tid(actor)), &(&1.id == input[:source_id]))

      cond do
        is_nil(source) or not can_access?(actor, source.app_id) -> {:error, :forbidden}
        input[:app_id] && not can_access?(actor, input[:app_id]) -> {:error, :forbidden}
        true -> FeedbackHub.add_manual_feedback(tid(actor), input, actor)
      end
    end
  end

  @doc "Sets the status of a feedback item (see `add_feedback/3` for `gate`)."
  def set_feedback_status(actor, id, status, gate \\ :editor) do
    with :ok <- feedback_gate(actor, id, gate),
         do: FeedbackHub.set_feedback_status(tid(actor), id, status, actor)
  end

  @doc "Links a feedback item (`feedback_item_id`, `entity_type`, `entity_id`; see `add_feedback/3` for `gate`)."
  def link_feedback(actor, input, gate \\ :editor) do
    with :ok <- feedback_gate(actor, input[:feedback_item_id], gate),
         do: FeedbackHub.link_feedback_item(tid(actor), input, actor)
  end

  @doc "Records a product decision for a feedback item (editors with access). Returns `{:ok, decision_id}`."
  def decide_feedback(actor, id, decision, rationale) do
    input = %{entity_type: "feedback_item", entity_id: id, decision: decision, rationale: rationale}

    with :ok <- feedback_gate(actor, id, :editor),
         do: VocManagement.record_decision(tid(actor), input, actor)
  end

  defp feedback_gate(actor, _id, :admin), do: admin(actor)

  defp feedback_gate(actor, id, :editor) do
    with :ok <- editor(actor) do
      case FeedbackHub.get_item(tid(actor), id, actor) do
        {:ok, item} -> if can_access?(actor, item.app_id), do: :ok, else: {:error, :forbidden}
        _ -> {:error, :forbidden}
      end
    end
  end

  defp can_access?(actor, nil), do: Actor.admin?(actor)
  defp can_access?(actor, app_id), do: Actor.can_access_app?(actor, app_id)

  # -- Automation -----------------------------------------------------------------------------------------------------

  @doc "Creates or updates a triage rule. Returns `{:ok, id}`."
  def save_triage_rule(actor, input) do
    with :ok <- admin(actor), do: Triage.save_rule(tid(actor), input, actor)
  end

  @doc "Deletes a triage rule."
  def delete_triage_rule(actor, id) do
    with :ok <- admin(actor), do: Triage.delete_rule(tid(actor), id, actor)
  end

  @doc "Updates title, summary and status of a feature request (missing keys keep their value)."
  def update_feature_request(actor, id, attrs) do
    with :ok <- admin(actor), do: FeatureRequests.update(tid(actor), id, attrs, actor)
  end

  @doc "Creates a follow-up campaign for a fixed known issue. Returns `{:ok, campaign_id}`."
  def create_followup(actor, known_issue_id) do
    with :ok <- admin(actor), do: Followups.create_campaign(tid(actor), known_issue_id, actor)
  end

  # -- Operations (anomalies, release gates, service status) ----------------------------------------------------------

  @doc "Runs the anomaly check. Returns `{:ok, %{created, updated}}`."
  def detect_anomalies(actor) do
    with :ok <- admin(actor), do: {:ok, AbuseDetection.detect(tid(actor))}
  end

  @doc "Sets the state of an anomaly (open, acknowledged, dismissed)."
  def set_anomaly_state(actor, id, state) do
    with :ok <- admin(actor), do: AbuseDetection.set_state(tid(actor), id, state || "acknowledged", actor)
  end

  @doc """
  Marks an open anomaly as acknowledged (editors and admins, apps they can access). Audit
  `intelligence.anomaly_acknowledged` when the state changed. `{:ok, signal}` or an error.
  """
  def acknowledge_anomaly(actor, id) do
    with :ok <- editor(actor),
         {:ok, signal, changed?} <- AbuseDetection.acknowledge(tid(actor), id, actor) do
      if changed? do
        Util.audit(tid(actor), "intelligence.anomaly_acknowledged",
          entity_type: "abuse_signal",
          entity_id: signal.id,
          actor: actor,
          detail: %{appId: signal.app_id}
        )
      end

      {:ok, signal}
    end
  end

  @doc "Acknowledges a release gate in state warning/hold (`MetriOwl.Settings.ReleaseGates`)."
  def acknowledge_gate(actor, id) do
    with :ok <- admin(actor),
         do: Util.contract(MetriOwl.Settings.ReleaseGates).acknowledge(tid(actor), actor, id)
  end

  @doc "Evaluates all release gates. Returns `{:ok, %{evaluated, warnings, holds}}`."
  def evaluate_gates(actor) do
    with :ok <- admin(actor), do: {:ok, Util.contract(MetriOwl.Settings.ReleaseGates).evaluate(tid(actor))}
  end

  @doc "Syncs the service-status sources. Returns `{:ok, %{checked, active, failed}}`."
  def sync_service_status(actor) do
    with :ok <- admin(actor), do: {:ok, Util.contract(MetriOwl.Settings.ServiceStatus).sync(tid(actor))}
  end

  # -- Approval rules -------------------------------------------------------------------------------------------------

  @doc "Creates or updates an approval rule. Returns `{:ok, id}`."
  def save_approval_rule(actor, input) do
    with :ok <- admin(actor), do: ApprovalRules.save(tid(actor), input, actor)
  end

  @doc "Deletes an approval rule."
  def delete_approval_rule(actor, id) do
    with :ok <- admin(actor), do: ApprovalRules.delete(tid(actor), id, actor)
  end
end
