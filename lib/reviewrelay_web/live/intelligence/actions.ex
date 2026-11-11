defmodule ReviewRelayWeb.IntelligenceLive.Actions do
  @moduledoc """
  Form actions of the intelligence pages (ports of the POST routes `/api/intelligence`, `/api/intelligence/advanced`,
  `/api/intelligence/automation`, `/api/feedback`, the abuse/gate/status actions of `/api/operations` and the approval
  rules of `/api/platform`). Forms send `endpoint` (which former route) and `action` (last value wins, like
  `form.getAll("action").at(-1)`); the same role checks, validations and success texts apply. Field renames forced by
  LiveView: `_id` for `id`, `endpoint_url` for a feedback source's `endpoint`.

  `run/3` returns `{:ok, flash}` or `{:error, flash}` where `flash` is a string or `%{message:, detail:}` for the
  current locale.
  """

  import ReviewRelayWeb.I18n, only: [tr: 3]

  alias ReviewRelay.Actor

  alias ReviewRelay.Intelligence.{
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

  @doc "Runs an action for the actor. `params` are the submitted form params (string keys)."
  def run(params, %Actor{} = actor, locale) do
    # Hidden `id` inputs would override the form's DOM id in LiveView, so forms send `_id`.
    params = if Map.has_key?(params, "_id"), do: Map.put(params, "id", params["_id"]), else: params
    endpoint = params["endpoint"] || ""
    action = action(params)

    result =
      try do
        dispatch(endpoint, action, params, actor)
      rescue
        error in [Ash.Error.Forbidden] -> {:error, :forbidden, error}
      end

    to_flash(result, locale)
  end

  defp action(params) do
    case params["action"] do
      list when is_list(list) -> List.last(list) || ""
      value when is_binary(value) -> value
      _ -> ""
    end
  end

  defp text(params, key), do: String.trim(to_string(params[key] || ""))
  defp opt(params, key), do: if(text(params, key) == "", do: nil, else: text(params, key))
  defp yes(params, key), do: params[key] in ["1", "on", "true"]
  defp tid(actor), do: actor.tenant_id

  defp admin?(actor), do: Actor.admin?(actor)
  defp editor?(actor), do: Actor.editor?(actor)

  defp ok(de, en, detail \\ nil), do: {:ok, {de, en}, detail}

  # ---------------------------------------------------------------------------------------------------------------

  defp dispatch("intelligence", action, params, actor) do
    if admin?(actor), do: intelligence(action, params, actor), else: {:error, :forbidden}
  end

  defp dispatch("advanced", action, params, actor) do
    if admin?(actor), do: advanced(action, params, actor), else: {:error, :forbidden}
  end

  defp dispatch("automation", action, params, actor) do
    if admin?(actor), do: automation(action, params, actor), else: {:error, :forbidden}
  end

  defp dispatch("operations", action, params, actor) do
    if admin?(actor), do: operations(action, params, actor), else: {:error, :forbidden}
  end

  defp dispatch("platform", action, params, actor) do
    if admin?(actor), do: platform(action, params, actor), else: {:error, :forbidden}
  end

  defp dispatch("feedback", action, params, actor), do: feedback(action, params, actor)
  defp dispatch(_endpoint, _action, _params, _actor), do: {:error, {"Unbekannte Aktion.", "Unknown action."}}

  # -- /api/intelligence ----------------------------------------------------------------------------------------------

  defp known_issue_attrs(params) do
    %{
      title: text(params, "title"),
      description: text(params, "description"),
      status: text(params, "status"),
      severity: text(params, "severity"),
      affected_versions: text(params, "affectedVersions"),
      fixed_version: text(params, "fixedVersion"),
      response_guidance: text(params, "responseGuidance")
    }
  end

  defp intelligence("known_issue_create", params, actor) do
    if text(params, "appId") == "" or text(params, "title") == "" do
      {:error, {"App und Titel sind erforderlich.", "App and title are required."}}
    else
      attrs = params |> known_issue_attrs() |> Map.put(:app_id, text(params, "appId"))

      with {:ok, _} <- ProductIntelligence.create_known_issue(tid(actor), attrs, actor),
           do: ok("Known Issue wurde angelegt.", "Known issue was created.")
    end
  end

  defp intelligence("known_issue_update", params, actor) do
    case text(params, "knownIssueId") do
      "" ->
        {:error, {"Known Issue fehlt.", "Known issue is missing."}}

      id ->
        with :ok <- ProductIntelligence.update_known_issue(tid(actor), id, known_issue_attrs(params), actor),
             do: ok("Known Issue wurde gespeichert.", "Known issue was saved.")
    end
  end

  defp intelligence("incident_monitor", params, actor) do
    with :ok <- ProductIntelligence.set_incident_status(tid(actor), text(params, "incidentId"), "monitoring", actor),
         do: ok("Incident wird beobachtet.", "Incident is being monitored.")
  end

  defp intelligence("incident_resolve", params, actor) do
    with :ok <- ProductIntelligence.set_incident_status(tid(actor), text(params, "incidentId"), "resolved", actor),
         do: ok("Incident wurde erledigt.", "Incident was resolved.")
  end

  defp intelligence("incident_promote", params, actor) do
    with {:ok, _} <- ProductIntelligence.promote_incident(tid(actor), text(params, "incidentId"), actor),
         do: ok("Incident wurde als Known Issue übernommen.", "Incident was promoted to a known issue.")
  end

  defp intelligence("incident_github", params, actor),
    do: github_result(ProductIntelligence.create_github_issue(tid(actor), :incident, text(params, "incidentId"), actor))

  defp intelligence("known_issue_github", params, actor),
    do:
      github_result(
        ProductIntelligence.create_github_issue(tid(actor), :known_issue, text(params, "knownIssueId"), actor)
      )

  defp intelligence(_action, _params, _actor),
    do: {:error, {"Unbekannte Product-Intelligence-Aktion.", "Unknown product intelligence action."}}

  defp github_result({:ok, %{number: number}}),
    do: ok("GitHub-Issue ##{number} wurde erstellt.", "GitHub issue ##{number} was created.")

  defp github_result(error), do: error

  # -- /api/intelligence/advanced -------------------------------------------------------------------------------------

  defp advanced("run_now", _params, actor) do
    case Util.contract(ReviewRelay.Insights.Processing).run_tenant(tid(actor), %{advanced: true}) do
      # A failed step is stored as `{:error, message}` under its name (already logged by the processing module).
      {:ok, %{advanced: {:error, _}}} ->
        {:error,
         {"Die Analysen konnten nicht neu berechnet werden. Bitte später erneut versuchen.",
          "The analyses could not be recalculated. Please try again later."}}

      {:ok, insights} ->
        severity = SeveritySla.apply(tid(actor))
        reviews = advanced_count(insights, [:reviews, :processed])
        incidents = advanced_count(insights, [:incidents, :updated])

        ok(
          "Advanced Intelligence neu berechnet.",
          "Advanced Intelligence recalculated.",
          {"Reviews #{reviews} · Incidents #{incidents} · SLA-Eskalationen #{severity.escalated}",
           "Reviews #{reviews} · Incidents #{incidents} · SLA escalations #{severity.escalated}"}
        )
    end
  end

  defp advanced("watchlist_save", params, actor) do
    input = %{
      id: opt(params, "id"),
      app_id: text(params, "appId"),
      version: opt(params, "version"),
      topic: text(params, "topic"),
      keywords: String.split(text(params, "keywords"), ~r/[\n,;]/),
      severity: text(params, "severity"),
      active: yes(params, "active")
    }

    with {:ok, _} <- VocManagement.save_watchlist(tid(actor), input, actor),
         do: ok("Release-Watchlist gespeichert.", "Release watchlist saved.")
  end

  defp advanced("watchlist_delete", params, actor) do
    with :ok <- VocManagement.delete_watchlist(tid(actor), text(params, "id"), actor),
         do: ok("Watchlist gelöscht.", "Watchlist deleted.")
  end

  defp advanced("outage_start", params, actor) do
    input = %{
      app_id: text(params, "appId"),
      incident_id: opt(params, "incidentId"),
      title: text(params, "title"),
      guidance: opt(params, "guidance"),
      sla_hours: if(text(params, "slaHours") == "", do: "1", else: text(params, "slaHours"))
    }

    with {:ok, _} <- VocManagement.start_outage(tid(actor), input, actor),
         do: ok("Outage Mode aktiviert.", "Outage mode activated.")
  end

  defp advanced("outage_end", params, actor) do
    with :ok <- VocManagement.end_outage(tid(actor), text(params, "id"), actor),
         do: ok("Outage Mode beendet.", "Outage mode ended.")
  end

  defp advanced("roadmap_save", params, actor) do
    input = %{
      feature_request_id: text(params, "featureRequestId"),
      milestone: opt(params, "milestone"),
      project_url: opt(params, "projectUrl"),
      target_version: opt(params, "targetVersion"),
      status: text(params, "roadmapStatus")
    }

    with :ok <- VocManagement.save_roadmap_link(tid(actor), input, actor),
         do: ok("Roadmap-Link gespeichert.", "Roadmap link saved.")
  end

  defp advanced("decision", params, actor) do
    input = %{
      entity_type: text(params, "entityType"),
      entity_id: text(params, "entityId"),
      decision: text(params, "decision"),
      rationale: opt(params, "rationale")
    }

    with :ok <- decision_target_visible(input, actor),
         {:ok, _} <- VocManagement.record_decision(tid(actor), input, actor),
         do: ok("Produktentscheidung gespeichert.", "Product decision saved.")
  end

  defp advanced("known_issue_link", params, actor) do
    with :ok <- VocManagement.link_known_issue(tid(actor), text(params, "knownIssueId"), text(params, "appId"), actor),
         do: ok("Known Issue mit weiterer App verknüpft.", "Known issue linked to another app.")
  end

  defp advanced("known_issue_unlink", params, actor) do
    with :ok <- VocManagement.unlink_known_issue(tid(actor), text(params, "knownIssueId"), text(params, "appId"), actor),
         do: ok("App-Verknüpfung entfernt.", "App link removed.")
  end

  defp advanced("guardrails_save", params, actor) do
    input = %{
      app_id: text(params, "appId"),
      medical_claims: yes(params, "medicalClaims"),
      refund_promises: yes(params, "refundPromises"),
      guarantee_promises: yes(params, "guaranteePromises"),
      liability_admissions: yes(params, "liabilityAdmissions"),
      pii_publication: yes(params, "piiPublication"),
      custom_rules: opt(params, "customRules")
    }

    with :ok <- VocManagement.save_guardrails(tid(actor), input, actor),
         do: ok("Policy-Guardrails gespeichert.", "Policy guardrails saved.")
  end

  defp advanced("metadata_save", params, actor) do
    input = %{
      app_id: text(params, "appId"),
      store_claims: opt(params, "storeClaims"),
      expected_capabilities: opt(params, "expectedCapabilities"),
      unsupported_capabilities: opt(params, "unsupportedCapabilities")
    }

    with :ok <- VocManagement.save_metadata(tid(actor), input, actor),
         do: ok("Store-Erwartungen gespeichert.", "Store expectations saved.")
  end

  defp advanced("evidence_pack", params, actor) do
    with {:ok, id} <-
           VocManagement.generate_evidence_pack(tid(actor), text(params, "entityType"), text(params, "entityId"), actor),
         do: ok("Evidence Pack erzeugt.", "Evidence pack generated.", "ID #{id}")
  end

  defp advanced("competitor_save", params, actor) do
    input = %{
      id: opt(params, "id"),
      name: text(params, "name"),
      apple_id: text(params, "appleId"),
      country: opt(params, "country") || "us",
      enabled: yes(params, "enabled")
    }

    with {:ok, _} <- FeedbackHub.save_competitor(tid(actor), input, actor),
         do: ok("Wettbewerber gespeichert.", "Competitor saved.")
  end

  defp advanced("competitor_delete", params, actor) do
    with :ok <- FeedbackHub.delete_competitor(tid(actor), text(params, "id"), actor),
         do: ok("Wettbewerber gelöscht.", "Competitor deleted.")
  end

  defp advanced("competitor_poll", params, actor) do
    result =
      case opt(params, "id") do
        nil -> {:ok, FeedbackHub.poll_all_competitors(tid(actor))}
        id -> FeedbackHub.poll_competitor(tid(actor), id)
      end

    with {:ok, %{created: created}} <- result,
         do:
           ok(
             "Wettbewerber-Reviews synchronisiert.",
             "Competitor reviews synced.",
             {"Neu: #{created}", "New: #{created}"}
           )
  end

  defp advanced("feedback_source_save", params, actor), do: save_source(params, actor, "id")

  defp advanced("feedback_source_delete", params, actor) do
    with :ok <- FeedbackHub.delete_feedback_source(tid(actor), text(params, "id"), actor),
         do: ok("Feedback-Quelle gelöscht.", "Feedback source deleted.")
  end

  defp advanced("feedback_poll", params, actor) do
    result =
      case opt(params, "id") do
        nil -> {:ok, FeedbackHub.poll_all_feedback_sources(tid(actor))}
        id -> FeedbackHub.poll_feedback_source(tid(actor), id)
      end

    with {:ok, %{created: created}} <- result,
         do: ok("Feedback-Quellen synchronisiert.", "Feedback sources synced.", {"Neu: #{created}", "New: #{created}"})
  end

  defp advanced("feedback_add", params, actor) do
    with {:ok, _} <- FeedbackHub.add_manual_feedback(tid(actor), manual_input(params), actor),
         do: ok("Feedback hinzugefügt.", "Feedback added.")
  end

  defp advanced("feedback_status", params, actor) do
    with :ok <- FeedbackHub.set_feedback_status(tid(actor), text(params, "id"), text(params, "status"), actor),
         do: ok("Feedback-Status aktualisiert.", "Feedback status updated.")
  end

  defp advanced("feedback_link", params, actor) do
    with :ok <- FeedbackHub.link_feedback_item(tid(actor), link_input(params), actor),
         do: ok("Feedback verknüpft.", "Feedback linked.")
  end

  defp advanced(_action, _params, _actor), do: {:error, {"Unbekannte Aktion.", "Unknown action."}}

  defp advanced_count(insights, path) do
    nested = if is_map(insights[:advanced]), do: get_in(insights, [:advanced | path])
    top = if is_map(insights[hd(path)]), do: get_in(insights, path)
    nested || top || 0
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

  defp manual_input(params) do
    %{
      source_id: text(params, "sourceId"),
      app_id: opt(params, "appId"),
      title: opt(params, "title"),
      body: text(params, "body"),
      rating: opt(params, "rating"),
      author: opt(params, "author"),
      version: opt(params, "version")
    }
  end

  defp link_input(params) do
    %{
      feedback_item_id: text(params, "id"),
      entity_type: text(params, "entityType"),
      entity_id: text(params, "entityId")
    }
  end

  defp save_source(params, actor, id_key) do
    input = %{
      id: opt(params, id_key),
      app_id: opt(params, "appId"),
      name: text(params, "name"),
      kind: text(params, "kind"),
      # The repository/URL field is `endpoint_url`: the hidden `endpoint` names the former route.
      endpoint: opt(params, "endpoint_url"),
      token: opt(params, "token"),
      enabled: yes(params, "enabled")
    }

    with {:ok, _} <- FeedbackHub.save_feedback_source(tid(actor), input, actor),
         do: ok("Feedback-Quelle gespeichert.", "Feedback source saved.")
  end

  # -- /api/intelligence/automation -----------------------------------------------------------------------------------

  defp automation("triage_save", params, actor) do
    id = opt(params, "ruleId")

    input = %{
      id: id,
      app_id: opt(params, "appId"),
      name: text(params, "name"),
      enabled: params["enabled"] == "1",
      priority_order: text(params, "priorityOrder"),
      min_rating: text(params, "minRating"),
      max_rating: text(params, "maxRating"),
      label_slug: opt(params, "labelSlug"),
      territory: opt(params, "territory"),
      review_status: opt(params, "reviewStatus"),
      assign_user_id: opt(params, "assignUserId"),
      priority: text(params, "priority"),
      route: text(params, "route"),
      snooze_hours: text(params, "snoozeHours"),
      sla_hours: text(params, "slaHours")
    }

    with {:ok, _} <- Triage.save_rule(tid(actor), input, actor) do
      if id,
        do: ok("Triage-Regel wurde gespeichert.", "Triage rule was saved."),
        else: ok("Triage-Regel wurde angelegt.", "Triage rule was created.")
    end
  end

  defp automation("triage_delete", params, actor) do
    with :ok <- Triage.delete_rule(tid(actor), text(params, "ruleId"), actor),
         do: ok("Triage-Regel wurde gelöscht.", "Triage rule was deleted.")
  end

  defp automation("feature_update", params, actor) do
    attrs = %{title: text(params, "title"), summary: text(params, "summary"), status: text(params, "status")}

    with :ok <- FeatureRequests.update(tid(actor), text(params, "featureRequestId"), attrs, actor),
         do: ok("Feature-Wunsch wurde gespeichert.", "Feature request was saved.")
  end

  defp automation("feature_github", params, actor),
    do: github_result(FeatureRequests.create_github_issue(tid(actor), text(params, "featureRequestId"), actor))

  defp automation("followup_create", params, actor) do
    with {:ok, _} <- Followups.create_campaign(tid(actor), text(params, "knownIssueId"), actor),
         do:
           ok(
             "Follow-up-Kampagne wurde angelegt. Die Entwürfe werden vom Worker vorbereitet.",
             "Follow-up campaign was created. The drafts are being prepared by the worker."
           )
  end

  defp automation(_action, _params, _actor),
    do: {:error, {"Unbekannte Automations-Aktion.", "Unknown automation action."}}

  # -- /api/operations (abuse, release gates, service status) ---------------------------------------------------------

  defp operations("abuse_run", _params, actor) do
    result = AbuseDetection.detect(tid(actor))

    ok(
      "Anomalieprüfung abgeschlossen: #{result.created} neu, #{result.updated} aktualisiert.",
      "Anomaly check finished: #{result.created} new, #{result.updated} updated."
    )
  end

  defp operations("abuse_state", params, actor) do
    state = opt(params, "state") || "acknowledged"

    with :ok <- AbuseDetection.set_state(tid(actor), text(params, "id"), state, actor),
         do: ok("Anomalie-Status aktualisiert.", "Anomaly status updated.")
  end

  # Release gates and service status belong to Settings (`release-gates.ts`, `service-status.ts`).
  defp operations("gate_ack", params, actor) do
    with {:ok, _gate} <-
           Util.contract(ReviewRelay.Settings.ReleaseGates).acknowledge(tid(actor), actor, text(params, "id")),
         do: ok("Release Gate bestätigt.", "Release gate acknowledged.")
  end

  defp operations("gate_run", _params, actor) do
    r = Util.contract(ReviewRelay.Settings.ReleaseGates).evaluate(tid(actor))

    ok(
      "Release Gates bewertet: #{r.evaluated}, Warnungen #{r.warnings}, Hold #{r.holds}.",
      "Release gates evaluated: #{r.evaluated}, warnings #{r.warnings}, hold #{r.holds}."
    )
  end

  defp operations("status_sync", _params, actor) do
    r = Util.contract(ReviewRelay.Settings.ServiceStatus).sync(tid(actor))

    ok(
      "Service-Status synchronisiert: #{r.checked} Quellen, #{r.active} aktive Meldungen, #{r.failed} Fehler.",
      "Service status synced: #{r.checked} sources, #{r.active} active incidents, #{r.failed} errors."
    )
  end

  defp operations(_action, _params, _actor), do: {:error, {"Unbekannte Aktion.", "Unknown action."}}

  # -- /api/platform (approval rules) ---------------------------------------------------------------------------------

  defp platform("approval_save", params, actor) do
    input = %{
      id: opt(params, "policyId"),
      app_id: opt(params, "appId"),
      name: text(params, "name"),
      enabled: yes(params, "enabled"),
      priority_order: text(params, "priorityOrder"),
      min_rating: text(params, "minRating"),
      max_rating: text(params, "maxRating"),
      label_slug: opt(params, "labelSlug"),
      route: opt(params, "route"),
      quality_status: opt(params, "qualityStatus"),
      author_role: opt(params, "authorRole"),
      require_admin: yes(params, "requireAdmin")
    }

    with {:ok, _} <- ApprovalRules.save(tid(actor), input, actor),
         do: ok("Freigaberegel gespeichert.", "Approval rule saved.")
  end

  defp platform("approval_delete", params, actor) do
    with :ok <- ApprovalRules.delete(tid(actor), text(params, "policyId"), actor),
         do: ok("Freigaberegel gelöscht.", "Approval rule deleted.")
  end

  defp platform(_action, _params, _actor), do: {:error, {"Unbekannte Aktion.", "Unknown action."}}

  # -- /api/feedback --------------------------------------------------------------------------------------------------

  defp feedback(action, params, actor) when action in ["sync", "source_save", "source_delete", "source_sync"] do
    if admin?(actor), do: feedback_admin(action, params, actor), else: {:error, :forbidden}
  end

  defp feedback(action, params, actor) when action in ["add", "status", "link", "decision"] do
    if editor?(actor), do: feedback_edit(action, params, actor), else: {:error, :forbidden}
  end

  defp feedback(_action, _params, _actor), do: {:error, {"Unbekannte Aktion.", "Unknown action."}}

  defp feedback_admin("sync", _params, actor) do
    r = FeedbackHub.poll_all_feedback_sources(tid(actor))

    ok(
      "Feedback synchronisiert.",
      "Feedback synced.",
      {"Neu #{r.created} · Aktualisiert #{r.updated} · Fehler #{r.failed}",
       "New #{r.created} · Updated #{r.updated} · Errors #{r.failed}"}
    )
  end

  defp feedback_admin("source_save", params, actor), do: save_source(params, actor, "sourceId")

  defp feedback_admin("source_delete", params, actor) do
    with :ok <- FeedbackHub.delete_feedback_source(tid(actor), text(params, "sourceId"), actor),
         do: ok("Feedback-Quelle gelöscht.", "Feedback source deleted.")
  end

  defp feedback_admin("source_sync", params, actor) do
    with {:ok, r} <- FeedbackHub.poll_feedback_source(tid(actor), text(params, "sourceId")),
         do:
           ok(
             "Quelle synchronisiert.",
             "Source synced.",
             {"Neu #{r.created} · Aktualisiert #{r.updated}", "New #{r.created} · Updated #{r.updated}"}
           )
  end

  # Editors act on feedback of apps they can access (app-less feedback and sources are admin-only).
  defp feedback_edit("add", params, actor) do
    input = manual_input(params)
    source = Enum.find(FeedbackHub.list_sources(tid(actor)), &(&1.id == input.source_id))

    cond do
      is_nil(source) or not can_access?(actor, source.app_id) ->
        {:error, :forbidden}

      input.app_id && not can_access?(actor, input.app_id) ->
        {:error, :forbidden}

      true ->
        with {:ok, _} <- FeedbackHub.add_manual_feedback(tid(actor), input, actor),
             do: ok("Feedback hinzugefügt.", "Feedback added.")
    end
  end

  defp feedback_edit("status", params, actor) do
    with :ok <- require_feedback_access(actor, text(params, "id")),
         :ok <- FeedbackHub.set_feedback_status(tid(actor), text(params, "id"), text(params, "status"), actor),
         do: ok("Status aktualisiert.", "Status updated.")
  end

  defp feedback_edit("link", params, actor) do
    with :ok <- require_feedback_access(actor, text(params, "id")),
         :ok <- FeedbackHub.link_feedback_item(tid(actor), link_input(params), actor),
         do: ok("Feedback verknüpft.", "Feedback linked.")
  end

  defp feedback_edit("decision", params, actor) do
    id = text(params, "id")

    input = %{
      entity_type: "feedback_item",
      entity_id: id,
      decision: text(params, "decision"),
      rationale: opt(params, "rationale")
    }

    with :ok <- require_feedback_access(actor, id),
         {:ok, _} <- VocManagement.record_decision(tid(actor), input, actor),
         do: ok("Produktentscheidung gespeichert.", "Product decision saved.")
  end

  defp can_access?(actor, nil), do: admin?(actor)
  defp can_access?(actor, app_id), do: Actor.can_access_app?(actor, app_id)

  defp require_feedback_access(actor, id) do
    case FeedbackHub.get_item(tid(actor), id, actor) do
      {:ok, item} -> if can_access?(actor, item.app_id), do: :ok, else: {:error, :forbidden}
      _ -> {:error, :forbidden}
    end
  end

  # ---------------------------------------------------------------------------------------------------------------

  defp to_flash({:ok, {de, en}, detail}, locale) do
    message = tr(locale, de, en)

    case detail do
      nil -> {:ok, message}
      {dde, den} -> {:ok, %{message: message, detail: tr(locale, dde, den)}}
      text when is_binary(text) -> {:ok, %{message: message, detail: text}}
    end
  end

  defp to_flash({:error, :forbidden}, locale), do: {:error, forbidden(locale)}
  defp to_flash({:error, :forbidden, _}, locale), do: {:error, forbidden(locale)}
  defp to_flash({:error, {de, en}}, locale) when is_binary(de), do: {:error, tr(locale, de, en)}

  defp to_flash({:error, %ReviewRelay.UserError{} = error}, locale),
    do: {:error, ReviewRelayWeb.I18n.error_message(error, locale)}

  defp to_flash({:error, %Ash.Error.Forbidden{}}, locale), do: {:error, forbidden(locale)}
  defp to_flash({:error, error}, locale), do: {:error, ReviewRelayWeb.I18n.error_message(error, locale)}

  defp forbidden(locale), do: tr(locale, "Keine Berechtigung für diese Aktion.", "You are not allowed to do this.")
end
