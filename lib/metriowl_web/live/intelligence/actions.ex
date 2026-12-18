defmodule MetriOwlWeb.IntelligenceLive.Actions do
  @moduledoc """
  Form actions of the intelligence pages (ports of the POST routes `/api/intelligence`, `/api/intelligence/advanced`,
  `/api/intelligence/automation`, `/api/feedback`, the abuse/gate/status actions of `/api/operations` and the approval
  rules of `/api/platform`). Forms send `endpoint` (which former route) and `action` (last value wins, like
  `form.getAll("action").at(-1)`); the same role checks, validations and success texts apply. Field renames forced by
  LiveView: `_id` for `id`, `endpoint_url` for a feedback source's `endpoint`. The role checks live in the domain
  (`MetriOwl.Intelligence.Commands`), which the public API uses as well.

  `run/3` returns `{:ok, flash}` or `{:error, flash}` where `flash` is a string or `%{message:, detail:}` for the
  current locale.
  """

  import MetriOwlWeb.I18n, only: [tr: 3]

  alias MetriOwl.Actor
  alias MetriOwl.Intelligence.Commands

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

  defp ok(de, en, detail \\ nil), do: {:ok, {de, en}, detail}

  # ---------------------------------------------------------------------------------------------------------------

  # Every action below goes through `MetriOwl.Intelligence.Commands`, which applies the role checks (admins; editors
  # for the feedback actions of `/api/feedback`).
  defp dispatch("intelligence", action, params, actor), do: intelligence(action, params, actor)
  defp dispatch("advanced", action, params, actor), do: advanced(action, params, actor)
  defp dispatch("automation", action, params, actor), do: automation(action, params, actor)
  defp dispatch("operations", action, params, actor), do: operations(action, params, actor)
  defp dispatch("platform", action, params, actor), do: platform(action, params, actor)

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
    |> put_when_sent(params, :public_text, "publicText")
    |> put_when_sent(params, :resolved_text, "resolvedText")
  end

  # Texts for app users (in-app support): only changed when the form sent them.
  defp put_when_sent(attrs, params, key, param) do
    if Map.has_key?(params, param), do: Map.put(attrs, key, text(params, param)), else: attrs
  end

  defp intelligence("known_issue_create", params, actor) do
    attrs = params |> known_issue_attrs() |> Map.put(:app_id, text(params, "appId"))

    with {:ok, _} <- Commands.create_known_issue(actor, attrs),
         do: ok("Known Issue wurde angelegt.", "Known issue was created.")
  end

  defp intelligence("known_issue_update", params, actor) do
    with :ok <- Commands.update_known_issue(actor, text(params, "knownIssueId"), known_issue_attrs(params)),
         do: ok("Known Issue wurde gespeichert.", "Known issue was saved.")
  end

  defp intelligence("incident_monitor", params, actor) do
    with :ok <- Commands.set_incident_status(actor, text(params, "incidentId"), "monitoring"),
         do: ok("Incident wird beobachtet.", "Incident is being monitored.")
  end

  defp intelligence("incident_resolve", params, actor) do
    with :ok <- Commands.set_incident_status(actor, text(params, "incidentId"), "resolved"),
         do: ok("Incident wurde erledigt.", "Incident was resolved.")
  end

  defp intelligence("incident_promote", params, actor) do
    with {:ok, _} <- Commands.promote_incident(actor, text(params, "incidentId")),
         do: ok("Incident wurde als Known Issue übernommen.", "Incident was promoted to a known issue.")
  end

  defp intelligence("incident_github", params, actor),
    do:
      github_result(
        Commands.create_github_issue(actor, :incident, text(params, "incidentId"), text(params, "repository"))
      )

  defp intelligence("known_issue_github", params, actor),
    do:
      github_result(
        Commands.create_github_issue(actor, :known_issue, text(params, "knownIssueId"), text(params, "repository"))
      )

  defp intelligence(_action, _params, actor),
    do: unknown(actor, {"Unbekannte Product-Intelligence-Aktion.", "Unknown product intelligence action."})

  defp github_result({:ok, %{number: number} = issue}) do
    ref = "#{issue[:repo]}##{number}"
    ok("GitHub-Issue #{ref} wurde erstellt.", "GitHub issue #{ref} was created.")
  end

  defp github_result(error), do: error

  # Unknown actions of the admin-only endpoints answer "forbidden" to everybody else (as before).
  defp unknown(actor, message) do
    with :ok <- Commands.admin(actor), do: {:error, message}
  end

  # -- /api/intelligence/advanced -------------------------------------------------------------------------------------

  defp advanced("run_now", _params, actor) do
    with {:ok, r} <- Commands.run_analyses(actor) do
      ok(
        "Advanced Intelligence neu berechnet.",
        "Advanced Intelligence recalculated.",
        {"Reviews #{r.reviews} · Incidents #{r.incidents} · SLA-Eskalationen #{r.escalated}",
         "Reviews #{r.reviews} · Incidents #{r.incidents} · SLA escalations #{r.escalated}"}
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

    with {:ok, _} <- Commands.save_watchlist(actor, input),
         do: ok("Release-Watchlist gespeichert.", "Release watchlist saved.")
  end

  defp advanced("watchlist_delete", params, actor) do
    with :ok <- Commands.delete_watchlist(actor, text(params, "id")),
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

    with {:ok, _} <- Commands.start_outage(actor, input),
         do: ok("Outage Mode aktiviert.", "Outage mode activated.")
  end

  defp advanced("outage_end", params, actor) do
    with :ok <- Commands.end_outage(actor, text(params, "id")),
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

    with :ok <- Commands.save_roadmap_link(actor, input),
         do: ok("Roadmap-Link gespeichert.", "Roadmap link saved.")
  end

  defp advanced("decision", params, actor) do
    input = %{
      entity_type: text(params, "entityType"),
      entity_id: text(params, "entityId"),
      decision: text(params, "decision"),
      rationale: opt(params, "rationale")
    }

    with {:ok, _} <- Commands.record_decision(actor, input),
         do: ok("Produktentscheidung gespeichert.", "Product decision saved.")
  end

  defp advanced("known_issue_link", params, actor) do
    with :ok <- Commands.link_known_issue(actor, text(params, "knownIssueId"), text(params, "appId")),
         do: ok("Known Issue mit weiterer App verknüpft.", "Known issue linked to another app.")
  end

  defp advanced("known_issue_unlink", params, actor) do
    with :ok <- Commands.unlink_known_issue(actor, text(params, "knownIssueId"), text(params, "appId")),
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

    with :ok <- Commands.save_guardrails(actor, input),
         do: ok("Policy-Guardrails gespeichert.", "Policy guardrails saved.")
  end

  defp advanced("metadata_save", params, actor) do
    input = %{
      app_id: text(params, "appId"),
      store_claims: opt(params, "storeClaims"),
      expected_capabilities: opt(params, "expectedCapabilities"),
      unsupported_capabilities: opt(params, "unsupportedCapabilities")
    }

    with :ok <- Commands.save_metadata(actor, input),
         do: ok("Store-Erwartungen gespeichert.", "Store expectations saved.")
  end

  defp advanced("evidence_pack", params, actor) do
    with {:ok, id} <- Commands.generate_evidence_pack(actor, text(params, "entityType"), text(params, "entityId")),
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

    with {:ok, _} <- Commands.save_competitor(actor, input),
         do: ok("Wettbewerber gespeichert.", "Competitor saved.")
  end

  defp advanced("competitor_delete", params, actor) do
    with :ok <- Commands.delete_competitor(actor, text(params, "id")),
         do: ok("Wettbewerber gelöscht.", "Competitor deleted.")
  end

  defp advanced("competitor_poll", params, actor) do
    result =
      case opt(params, "id") do
        nil -> Commands.poll_all_competitors(actor)
        id -> Commands.poll_competitor(actor, id)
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
    with :ok <- Commands.delete_feedback_source(actor, text(params, "id")),
         do: ok("Feedback-Quelle gelöscht.", "Feedback source deleted.")
  end

  defp advanced("feedback_poll", params, actor) do
    result =
      case opt(params, "id") do
        nil -> Commands.poll_all_feedback_sources(actor)
        id -> Commands.poll_feedback_source(actor, id)
      end

    with {:ok, %{created: created}} <- result,
         do: ok("Feedback-Quellen synchronisiert.", "Feedback sources synced.", {"Neu: #{created}", "New: #{created}"})
  end

  defp advanced("feedback_add", params, actor) do
    with {:ok, _} <- Commands.add_feedback(actor, manual_input(params), :admin),
         do: ok("Feedback hinzugefügt.", "Feedback added.")
  end

  defp advanced("feedback_status", params, actor) do
    with :ok <- Commands.set_feedback_status(actor, text(params, "id"), text(params, "status"), :admin),
         do: ok("Feedback-Status aktualisiert.", "Feedback status updated.")
  end

  defp advanced("feedback_link", params, actor) do
    with :ok <- Commands.link_feedback(actor, link_input(params), :admin),
         do: ok("Feedback verknüpft.", "Feedback linked.")
  end

  defp advanced(_action, _params, actor), do: unknown(actor, {"Unbekannte Aktion.", "Unknown action."})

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

    with {:ok, _} <- Commands.save_feedback_source(actor, input),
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

    with {:ok, _} <- Commands.save_triage_rule(actor, input) do
      if id,
        do: ok("Triage-Regel wurde gespeichert.", "Triage rule was saved."),
        else: ok("Triage-Regel wurde angelegt.", "Triage rule was created.")
    end
  end

  defp automation("triage_delete", params, actor) do
    with :ok <- Commands.delete_triage_rule(actor, text(params, "ruleId")),
         do: ok("Triage-Regel wurde gelöscht.", "Triage rule was deleted.")
  end

  defp automation("feature_update", params, actor) do
    attrs = %{title: text(params, "title"), summary: text(params, "summary"), status: text(params, "status")}

    with :ok <- Commands.update_feature_request(actor, text(params, "featureRequestId"), attrs),
         do: ok("Feature-Wunsch wurde gespeichert.", "Feature request was saved.")
  end

  defp automation("feature_github", params, actor),
    do:
      github_result(
        Commands.create_github_issue(
          actor,
          :feature_request,
          text(params, "featureRequestId"),
          text(params, "repository")
        )
      )

  defp automation("followup_create", params, actor) do
    with {:ok, _} <- Commands.create_followup(actor, text(params, "knownIssueId")),
         do:
           ok(
             "Follow-up-Kampagne wurde angelegt. Die Entwürfe werden vom Worker vorbereitet.",
             "Follow-up campaign was created. The drafts are being prepared by the worker."
           )
  end

  defp automation(_action, _params, actor),
    do: unknown(actor, {"Unbekannte Automations-Aktion.", "Unknown automation action."})

  # -- /api/operations (abuse, release gates, service status) ---------------------------------------------------------

  defp operations("abuse_run", _params, actor) do
    with {:ok, result} <- Commands.detect_anomalies(actor),
         do:
           ok(
             "Anomalieprüfung abgeschlossen: #{result.created} neu, #{result.updated} aktualisiert.",
             "Anomaly check finished: #{result.created} new, #{result.updated} updated."
           )
  end

  defp operations("abuse_state", params, actor) do
    with :ok <- Commands.set_anomaly_state(actor, text(params, "id"), opt(params, "state")),
         do: ok("Anomalie-Status aktualisiert.", "Anomaly status updated.")
  end

  # Release gates and service status belong to Settings (`release-gates.ts`, `service-status.ts`).
  defp operations("gate_ack", params, actor) do
    with {:ok, _gate} <- Commands.acknowledge_gate(actor, text(params, "id")),
         do: ok("Release Gate bestätigt.", "Release gate acknowledged.")
  end

  defp operations("gate_run", _params, actor) do
    with {:ok, r} <- Commands.evaluate_gates(actor),
         do:
           ok(
             "Release Gates bewertet: #{r.evaluated}, Warnungen #{r.warnings}, Hold #{r.holds}.",
             "Release gates evaluated: #{r.evaluated}, warnings #{r.warnings}, hold #{r.holds}."
           )
  end

  defp operations("status_sync", _params, actor) do
    with {:ok, r} <- Commands.sync_service_status(actor),
         do:
           ok(
             "Service-Status synchronisiert: #{r.checked} Quellen, #{r.active} aktive Meldungen, #{r.failed} Fehler.",
             "Service status synced: #{r.checked} sources, #{r.active} active incidents, #{r.failed} errors."
           )
  end

  defp operations(_action, _params, actor), do: unknown(actor, {"Unbekannte Aktion.", "Unknown action."})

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

    with {:ok, _} <- Commands.save_approval_rule(actor, input),
         do: ok("Freigaberegel gespeichert.", "Approval rule saved.")
  end

  defp platform("approval_delete", params, actor) do
    with :ok <- Commands.delete_approval_rule(actor, text(params, "policyId")),
         do: ok("Freigaberegel gelöscht.", "Approval rule deleted.")
  end

  defp platform(_action, _params, actor), do: unknown(actor, {"Unbekannte Aktion.", "Unknown action."})

  # -- /api/feedback --------------------------------------------------------------------------------------------------

  defp feedback("sync", _params, actor) do
    with {:ok, r} <- Commands.poll_all_feedback_sources(actor),
         do:
           ok(
             "Feedback synchronisiert.",
             "Feedback synced.",
             {"Neu #{r.created} · Aktualisiert #{r.updated} · Fehler #{r.failed}",
              "New #{r.created} · Updated #{r.updated} · Errors #{r.failed}"}
           )
  end

  defp feedback("source_save", params, actor), do: save_source(params, actor, "sourceId")

  defp feedback("source_delete", params, actor) do
    with :ok <- Commands.delete_feedback_source(actor, text(params, "sourceId")),
         do: ok("Feedback-Quelle gelöscht.", "Feedback source deleted.")
  end

  defp feedback("source_sync", params, actor) do
    with {:ok, r} <- Commands.poll_feedback_source(actor, text(params, "sourceId")),
         do:
           ok(
             "Quelle synchronisiert.",
             "Source synced.",
             {"Neu #{r.created} · Aktualisiert #{r.updated}", "New #{r.created} · Updated #{r.updated}"}
           )
  end

  # Editors act on feedback of apps they can access (app-less feedback and sources are admin-only).
  defp feedback("add", params, actor) do
    with {:ok, _} <- Commands.add_feedback(actor, manual_input(params)),
         do: ok("Feedback hinzugefügt.", "Feedback added.")
  end

  defp feedback("status", params, actor) do
    with :ok <- Commands.set_feedback_status(actor, text(params, "id"), text(params, "status")),
         do: ok("Status aktualisiert.", "Status updated.")
  end

  defp feedback("link", params, actor) do
    with :ok <- Commands.link_feedback(actor, link_input(params)),
         do: ok("Feedback verknüpft.", "Feedback linked.")
  end

  defp feedback("decision", params, actor) do
    with {:ok, _} <-
           Commands.decide_feedback(actor, text(params, "id"), text(params, "decision"), opt(params, "rationale")),
         do: ok("Produktentscheidung gespeichert.", "Product decision saved.")
  end

  defp feedback(_action, _params, _actor), do: {:error, {"Unbekannte Aktion.", "Unknown action."}}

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

  defp to_flash({:error, %MetriOwl.UserError{} = error}, locale),
    do: {:error, MetriOwlWeb.I18n.error_message(error, locale)}

  defp to_flash({:error, %Ash.Error.Forbidden{}}, locale), do: {:error, forbidden(locale)}
  defp to_flash({:error, error}, locale), do: {:error, MetriOwlWeb.I18n.error_message(error, locale)}

  defp forbidden(locale), do: tr(locale, "Keine Berechtigung für diese Aktion.", "You are not allowed to do this.")
end
