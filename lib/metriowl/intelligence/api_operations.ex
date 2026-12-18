defmodule MetriOwl.Intelligence.APIOperations do
  @moduledoc """
  API operations of the intelligence area (REST `/api/v1/intelligence/…`, `/api/v1/feedback/…` and MCP), see
  `MetriOwl.Public.Operations`: incidents, known issues, releases, signals, store status, anomalies, competitors,
  customer feedback, feature requests, evidence packs and the automation settings.

  Reads need `incidents:read` and see only the apps the user may access (as on the pages; the automation settings
  and evidence packs are admin pages). Feedback work needs `intelligence:write` (editors, on feedback of their apps);
  everything else `intelligence:manage` (admins). Writes go through `MetriOwl.Intelligence.Commands`, the same
  role-checked functions the web forms use. Generated texts (incident summaries, briefs, signal summaries) are German
  when stored; `locale: "en"` (default) translates them like the pages do.
  """

  require Ash.Query

  alias MetriOwl.Actor
  alias MetriOwl.Public.{APIJSON, Operation}

  alias MetriOwl.Intelligence.{
    AbuseDetection,
    ApprovalRules,
    Commands,
    FeatureRequests,
    FeatureRoadmapLink,
    FeedbackHub,
    FeedbackLink,
    Followups,
    KnownIssueAppLink,
    Overview,
    ProductIntelligence,
    RatingUplift,
    Triage,
    Util,
    VocManagement
  }

  @read ["incidents:read"]
  @write ["intelligence:write"]
  @manage ["intelligence:manage"]

  @incident_statuses ~w(open monitoring resolved)
  @known_statuses ~w(investigating in_progress fixed)
  @severities ~w(critical warning info)
  @feedback_statuses ~w(new triaged linked resolved ignored)
  @feature_statuses ~w(requested planned in_progress shipped)
  @feature_states ~w(open planned shipped all)
  @roadmap_statuses ~w(unlinked considering planned in_progress shipped wont_fix)
  @decision_types ~w(review feature_request incident known_issue feedback_item)
  @decisions ~w(accepted rejected wont_fix needs_investigation planned)
  @link_types ~w(feature_request incident known_issue review)
  @evidence_types ~w(feature_request incident known_issue release cross_app_signal)
  @source_kinds ~w(support website beta testflight github_issues github_discussions other)
  @anomaly_states ~w(open acknowledged dismissed)

  def operations, do: read_operations() ++ feedback_operations() ++ manage_operations()

  # -- schema helpers -------------------------------------------------------------------------------------------------

  defp str(max), do: %{type: "string", maxLength: max}
  defp enum(values), do: %{type: "string", enum: values}
  defp bool, do: %{type: "boolean"}
  defp int(min, max), do: %{type: "integer", minimum: min, maximum: max}
  defp locale, do: %{type: "string", enum: ["de", "en"], description: "Language of generated texts (default en)"}

  defp obj(props, required \\ []),
    do: %{type: "object", properties: props, required: required, additionalProperties: false}

  defp id_obj(extra \\ %{}, required \\ []), do: obj(Map.put(extra, :id, str(200)), ["id" | required])

  defp read(opts), do: Operation.new([permissions: @read, read_only?: true, method: :get] ++ opts)

  defp admin_read(opts),
    do: Operation.new([permissions: @read, min_role: "admin", read_only?: true, method: :get] ++ opts)

  defp write(opts), do: Operation.new([permissions: @write, min_role: "editor", read_only?: false] ++ opts)
  defp manage(opts), do: Operation.new([permissions: @manage, min_role: "admin", read_only?: false] ++ opts)

  # -- operation list -------------------------------------------------------------------------------------------------

  defp read_operations do
    [
      read(
        name: "intelligence_incident_list",
        path: "/v1/intelligence/incidents",
        summary: "List incidents (issue clusters from negative reviews) of the accessible apps",
        paginated?: true,
        input: obj(%{status: enum(@incident_statuses), appId: str(200), locale: locale()}),
        run: &__MODULE__.incident_list/2
      ),
      read(
        name: "intelligence_incident_get",
        path: "/v1/intelligence/incidents/:id",
        summary: "Incident with investigation brief, signals, known issue, decision and timeline",
        input: id_obj(%{locale: locale()}),
        run: &__MODULE__.incident_get/2
      ),
      read(
        name: "intelligence_known_issue_list",
        path: "/v1/intelligence/known-issues",
        summary: "List known issues of the accessible apps",
        paginated?: true,
        input: obj(%{status: enum(@known_statuses), appId: str(200)}),
        run: &__MODULE__.known_issue_list/2
      ),
      read(
        name: "intelligence_known_issue_get",
        path: "/v1/intelligence/known-issues/:id",
        summary: "Known issue with the further apps it is linked to and the latest decision",
        input: id_obj(),
        run: &__MODULE__.known_issue_get/2
      ),
      read(
        name: "intelligence_releases_get",
        path: "/v1/intelligence/releases",
        summary: "Release health per app version, early warnings, review changes, release evidence and open gates",
        input: obj(%{locale: locale()}),
        run: &__MODULE__.releases/2
      ),
      read(
        name: "intelligence_signals_get",
        path: "/v1/intelligence/signals",
        summary:
          "Signals from reviews: expectation gaps, sentiment shifts, phrases, duplicates, cross-app and watchlist hits, competitors",
        input: obj(%{locale: locale()}),
        run: &__MODULE__.signals/2
      ),
      read(
        name: "intelligence_status_get",
        path: "/v1/intelligence/status",
        summary: "Store status: service-status sources and active events, release gates and anomalies",
        input: obj(%{locale: locale()}),
        run: &__MODULE__.status/2
      ),
      read(
        name: "intelligence_anomaly_list",
        path: "/v1/intelligence/anomalies",
        summary: "Unusual review patterns (latest 200) of the accessible apps",
        paginated?: true,
        input: obj(%{state: enum(@anomaly_states), appId: str(200), locale: locale()}),
        run: &__MODULE__.anomaly_list/2
      ),
      read(
        name: "intelligence_competitor_list",
        path: "/v1/intelligence/competitors",
        summary: "Competitors with 30-day review stats and top phrases (users who see every app)",
        input: obj(%{}),
        run: &__MODULE__.competitor_list/2
      ),
      admin_read(
        name: "intelligence_evidence_pack_list",
        path: "/v1/intelligence/evidence-packs",
        summary: "Latest evidence packs (admins)",
        paginated?: true,
        input: obj(%{}),
        run: &__MODULE__.evidence_pack_list/2
      ),
      admin_read(
        name: "intelligence_evidence_pack_get",
        path: "/v1/intelligence/evidence-packs/:id",
        summary: "Evidence pack with its snapshot (admins)",
        input: id_obj(),
        run: &__MODULE__.evidence_pack_get/2
      ),
      admin_read(
        name: "intelligence_triage_rule_list",
        path: "/v1/intelligence/triage-rules",
        summary: "Triage rules (admins)",
        input: obj(%{}),
        run: &__MODULE__.triage_rule_list/2
      ),
      admin_read(
        name: "intelligence_approval_rule_list",
        path: "/v1/intelligence/approval-rules",
        summary: "Approval rules for responses (admins)",
        input: obj(%{}),
        run: &__MODULE__.approval_rule_list/2
      ),
      admin_read(
        name: "intelligence_followup_list",
        path: "/v1/intelligence/followups",
        summary: "Follow-up campaigns after fixed known issues (admins)",
        input: obj(%{}),
        run: &__MODULE__.followup_list/2
      ),
      admin_read(
        name: "intelligence_configuration_get",
        path: "/v1/intelligence/configuration",
        summary:
          "Detection settings: release watchlists, outage modes, guardrails, store expectations, shared known issues (admins)",
        input: obj(%{}),
        run: &__MODULE__.configuration/2
      ),
      admin_read(
        name: "intelligence_rating_uplift_get",
        path: "/v1/intelligence/rating-uplift",
        summary: "Rating changes after published responses (observational; admins)",
        input: obj(%{}),
        run: &__MODULE__.rating_uplift/2
      ),
      read(
        name: "feedback_item_list",
        path: "/v1/feedback/items",
        summary: "Customer feedback inbox (GitHub, support, website, beta, TestFlight) of the accessible apps",
        paginated?: true,
        input: obj(%{status: enum(@feedback_statuses), sourceId: str(200), appId: str(200)}),
        run: &__MODULE__.feedback_list/2
      ),
      read(
        name: "feedback_item_get",
        path: "/v1/feedback/items/:id",
        summary: "Feedback item with its links and the latest decision",
        input: id_obj(),
        run: &__MODULE__.feedback_get/2
      ),
      read(
        name: "feedback_source_list",
        path: "/v1/feedback/sources",
        summary: "Feedback sources (secrets are never returned)",
        input: obj(%{}),
        run: &__MODULE__.source_list/2
      ),
      read(
        name: "feedback_feature_request_list",
        path: "/v1/feedback/feature-requests",
        summary: "Feature requests from reviews, ranked by demand, with roadmap link",
        paginated?: true,
        input: obj(%{state: enum(@feature_states), appId: str(200)}),
        run: &__MODULE__.feature_request_list/2
      ),
      read(
        name: "feedback_feature_request_get",
        path: "/v1/feedback/feature-requests/:id",
        summary: "Feature request with roadmap link and the latest decision",
        input: id_obj(),
        run: &__MODULE__.feature_request_get/2
      )
    ]
  end

  defp feedback_operations do
    [
      write(
        name: "intelligence_anomaly_acknowledge",
        method: :post,
        path: "/v1/intelligence/anomalies/:id/acknowledge",
        summary: "Acknowledge an open review anomaly",
        description:
          "Sets an open anomaly of an accessible app to acknowledged (the same state as in the web). An " <>
            "acknowledged one stays as it is; dismissing or reopening needs intelligence_anomaly_state_set.",
        idempotent?: true,
        input: id_obj(%{locale: locale()}),
        run: &__MODULE__.anomaly_acknowledge/2
      ),
      write(
        name: "feedback_item_create",
        method: :post,
        path: "/v1/feedback/items",
        summary: "Add feedback manually to a source of an accessible app",
        input:
          obj(
            %{
              sourceId: str(200),
              appId: str(200),
              title: str(1000),
              body: str(30_000),
              rating: int(1, 5),
              author: str(500),
              version: str(200)
            },
            ["sourceId", "body"]
          ),
        run: &__MODULE__.feedback_create/2
      ),
      write(
        name: "feedback_item_status_set",
        method: :post,
        path: "/v1/feedback/items/:id/status",
        summary: "Set the status of a feedback item",
        idempotent?: true,
        input: id_obj(%{status: enum(@feedback_statuses)}, ["status"]),
        run: &__MODULE__.feedback_status/2
      ),
      write(
        name: "feedback_item_link",
        method: :post,
        path: "/v1/feedback/items/:id/links",
        summary: "Link a feedback item to a feature request, incident, known issue or review of the same app",
        idempotent?: true,
        input: id_obj(%{entityType: enum(@link_types), entityId: str(200)}, ["entityType", "entityId"]),
        run: &__MODULE__.feedback_link/2
      ),
      write(
        name: "feedback_item_decide",
        method: :post,
        path: "/v1/feedback/items/:id/decisions",
        summary: "Record a product decision for a feedback item",
        input: id_obj(%{decision: enum(@decisions), rationale: str(5000)}, ["decision"]),
        run: &__MODULE__.feedback_decide/2
      )
    ]
  end

  defp manage_operations do
    known_issue_props = %{
      title: str(500),
      description: str(20_000),
      status: enum(@known_statuses),
      severity: enum(@severities),
      affectedVersions: str(500),
      fixedVersion: str(200),
      responseGuidance: str(5000),
      publicText: %{
        type: "string",
        maxLength: 2000,
        description: "Text for app users, sent to in-app support conversations linked with this issue"
      },
      resolvedText: %{
        type: "string",
        maxLength: 2000,
        description: "Text for app users, sent to linked in-app support conversations when the issue is fixed"
      }
    }

    watchlist_props = %{
      appId: str(200),
      version: str(200),
      topic: str(500),
      keywords: %{type: "array", items: str(200), maxItems: 100},
      severity: enum(@severities),
      active: bool()
    }

    competitor_props = %{name: str(120), appleId: str(30), country: str(3), enabled: bool()}

    source_props = %{
      appId: str(200),
      name: str(120),
      kind: enum(@source_kinds),
      endpoint: %{
        type: "string",
        maxLength: 2000,
        writeOnly: true,
        description: "URL (or owner/repo for GitHub issues); stored encrypted, blank keeps the stored value"
      },
      token: %{type: "string", maxLength: 5000, writeOnly: true, description: "Stored encrypted, never returned"},
      enabled: bool()
    }

    triage_props = %{
      appId: str(200),
      name: str(200),
      enabled: bool(),
      priorityOrder: int(1, 10_000),
      minRating: int(1, 5),
      maxRating: int(1, 5),
      labelSlug: str(200),
      territory: str(10),
      reviewStatus: str(50),
      assignUserId: str(200),
      priority: enum(~w(low normal high urgent)),
      route: enum(~w(general support development)),
      snoozeHours: int(1, 720),
      slaHours: int(1, 720)
    }

    approval_props = %{
      appId: str(200),
      name: str(200),
      enabled: bool(),
      priorityOrder: int(1, 10_000),
      minRating: int(1, 5),
      maxRating: int(1, 5),
      labelSlug: str(200),
      route: enum(~w(general support development)),
      qualityStatus: enum(~w(pass warning block)),
      authorRole: enum(~w(admin editor viewer)),
      requireAdmin: bool()
    }

    [
      manage(
        name: "intelligence_known_issue_create",
        method: :post,
        path: "/v1/intelligence/known-issues",
        summary: "Create a known issue (used as factual context for responses)",
        input: obj(Map.put(known_issue_props, :appId, str(200)), ["appId", "title"]),
        run: &__MODULE__.known_issue_create/2
      ),
      manage(
        name: "intelligence_known_issue_update",
        method: :patch,
        path: "/v1/intelligence/known-issues/:id",
        summary: "Update a known issue (fields left out keep their value)",
        input: id_obj(known_issue_props),
        run: &__MODULE__.known_issue_update/2
      ),
      manage(
        name: "intelligence_known_issue_github_create",
        method: :post,
        path: "/v1/intelligence/known-issues/:id/github-issue",
        summary: "Create the GitHub issue of a known issue (once)",
        idempotent?: true,
        input:
          id_obj(%{
            repository:
              Map.put(
                str(200),
                :description,
                "owner/repository of the app to create the issue in (default: the app's default repository)"
              )
          }),
        run: &__MODULE__.known_issue_github/2
      ),
      manage(
        name: "intelligence_known_issue_app_link",
        method: :post,
        path: "/v1/intelligence/known-issues/:id/apps",
        summary: "Link a known issue to a further app",
        idempotent?: true,
        input: id_obj(%{appId: str(200)}, ["appId"]),
        run: &__MODULE__.known_issue_link/2
      ),
      manage(
        name: "intelligence_known_issue_app_unlink",
        method: :delete,
        path: "/v1/intelligence/known-issues/:id/apps/:app_id",
        summary: "Remove the link of a known issue to an app",
        destructive?: true,
        idempotent?: true,
        input: id_obj(%{app_id: str(200)}, ["app_id"]),
        run: &__MODULE__.known_issue_unlink/2
      ),
      manage(
        name: "intelligence_incident_status_set",
        method: :post,
        path: "/v1/intelligence/incidents/:id/status",
        summary: "Monitor or resolve an incident",
        idempotent?: true,
        input: id_obj(%{status: enum(["monitoring", "resolved"])}, ["status"]),
        run: &__MODULE__.incident_status/2
      ),
      manage(
        name: "intelligence_incident_promote",
        method: :post,
        path: "/v1/intelligence/incidents/:id/promote",
        summary: "Promote an incident to a known issue (once)",
        idempotent?: true,
        input: id_obj(),
        run: &__MODULE__.incident_promote/2
      ),
      manage(
        name: "intelligence_incident_github_create",
        method: :post,
        path: "/v1/intelligence/incidents/:id/github-issue",
        summary: "Create the GitHub issue of an incident (once)",
        idempotent?: true,
        input:
          id_obj(%{
            repository:
              Map.put(
                str(200),
                :description,
                "owner/repository of the app to create the issue in (default: the app's default repository)"
              )
          }),
        run: &__MODULE__.incident_github/2
      ),
      manage(
        name: "intelligence_analyses_run",
        method: :post,
        path: "/v1/intelligence/analyses/run",
        summary: "Recalculate the advanced analyses now and apply the severity SLAs",
        run: &__MODULE__.analyses_run/2
      ),
      manage(
        name: "intelligence_watchlist_create",
        method: :post,
        path: "/v1/intelligence/watchlists",
        summary: "Create a release watchlist (topic and keywords to watch in reviews)",
        input: obj(watchlist_props, ["appId", "topic", "keywords"]),
        run: &__MODULE__.watchlist_create/2
      ),
      manage(
        name: "intelligence_watchlist_update",
        method: :put,
        path: "/v1/intelligence/watchlists/:id",
        summary: "Replace a release watchlist",
        idempotent?: true,
        input: id_obj(watchlist_props, ["appId", "topic", "keywords"]),
        run: &__MODULE__.watchlist_update/2
      ),
      manage(
        name: "intelligence_watchlist_delete",
        method: :delete,
        path: "/v1/intelligence/watchlists/:id",
        summary: "Delete a release watchlist",
        destructive?: true,
        idempotent?: true,
        input: id_obj(),
        run: &__MODULE__.watchlist_delete/2
      ),
      manage(
        name: "intelligence_outage_start",
        method: :post,
        path: "/v1/intelligence/outages",
        summary: "Start outage mode for an app (one per app)",
        input:
          obj(
            %{appId: str(200), incidentId: str(200), title: str(500), guidance: str(5000), slaHours: int(1, 72)},
            ["appId", "title"]
          ),
        run: &__MODULE__.outage_start/2
      ),
      manage(
        name: "intelligence_outage_end",
        method: :post,
        path: "/v1/intelligence/outages/:id/end",
        summary: "End an outage mode",
        idempotent?: true,
        input: id_obj(),
        run: &__MODULE__.outage_end/2
      ),
      manage(
        name: "intelligence_decision_record",
        method: :post,
        path: "/v1/intelligence/decisions",
        summary: "Record a product decision for a review, feature request, incident, known issue or feedback item",
        input:
          obj(
            %{
              entityType: enum(@decision_types),
              entityId: str(200),
              decision: enum(@decisions),
              rationale: str(5000)
            },
            ["entityType", "entityId", "decision"]
          ),
        run: &__MODULE__.decision_record/2
      ),
      manage(
        name: "intelligence_guardrails_save",
        method: :put,
        path: "/v1/intelligence/apps/:app_id/guardrails",
        summary: "Set the policy guardrails of an app (medical claims default off, the others on)",
        idempotent?: true,
        input:
          obj(
            %{
              app_id: str(200),
              medicalClaims: bool(),
              refundPromises: bool(),
              guaranteePromises: bool(),
              liabilityAdmissions: bool(),
              piiPublication: bool(),
              customRules: str(10_000)
            },
            ["app_id"]
          ),
        run: &__MODULE__.guardrails_save/2
      ),
      manage(
        name: "intelligence_store_expectations_save",
        method: :put,
        path: "/v1/intelligence/apps/:app_id/store-expectations",
        summary: "Set the store metadata expectations of an app",
        idempotent?: true,
        input:
          obj(
            %{
              app_id: str(200),
              storeClaims: str(10_000),
              expectedCapabilities: str(10_000),
              unsupportedCapabilities: str(10_000)
            },
            ["app_id"]
          ),
        run: &__MODULE__.metadata_save/2
      ),
      manage(
        name: "intelligence_evidence_pack_create",
        method: :post,
        path: "/v1/intelligence/evidence-packs",
        summary:
          "Generate an evidence pack for a feature request, incident, known issue, release (app|version|platform) or cross-app signal",
        input: obj(%{entityType: enum(@evidence_types), entityId: str(500)}, ["entityType", "entityId"]),
        run: &__MODULE__.evidence_pack_create/2
      ),
      manage(
        name: "intelligence_competitor_create",
        method: :post,
        path: "/v1/intelligence/competitors",
        summary: "Add a competitor (App Store app) to watch",
        input: obj(competitor_props, ["name", "appleId"]),
        run: &__MODULE__.competitor_create/2
      ),
      manage(
        name: "intelligence_competitor_update",
        method: :put,
        path: "/v1/intelligence/competitors/:id",
        summary: "Replace a competitor",
        idempotent?: true,
        input: id_obj(competitor_props, ["name", "appleId"]),
        run: &__MODULE__.competitor_update/2
      ),
      manage(
        name: "intelligence_competitor_delete",
        method: :delete,
        path: "/v1/intelligence/competitors/:id",
        summary: "Delete a competitor",
        destructive?: true,
        idempotent?: true,
        input: id_obj(),
        run: &__MODULE__.competitor_delete/2
      ),
      manage(
        name: "intelligence_competitors_poll",
        method: :post,
        path: "/v1/intelligence/competitors/poll",
        summary: "Import the latest reviews of every enabled competitor",
        run: &__MODULE__.competitors_poll/2
      ),
      manage(
        name: "intelligence_competitor_poll",
        method: :post,
        path: "/v1/intelligence/competitors/:id/poll",
        summary: "Import the latest reviews of one competitor",
        input: id_obj(),
        run: &__MODULE__.competitor_poll/2
      ),
      manage(
        name: "feedback_source_create",
        method: :post,
        path: "/v1/feedback/sources",
        summary: "Add a feedback source",
        input: obj(source_props, ["name", "kind"]),
        run: &__MODULE__.source_create/2
      ),
      manage(
        name: "feedback_source_update",
        method: :put,
        path: "/v1/feedback/sources/:id",
        summary: "Replace a feedback source (blank endpoint and token keep the stored values)",
        idempotent?: true,
        input: id_obj(source_props, ["name", "kind"]),
        run: &__MODULE__.source_update/2
      ),
      manage(
        name: "feedback_source_delete",
        method: :delete,
        path: "/v1/feedback/sources/:id",
        summary: "Delete a feedback source and its feedback",
        destructive?: true,
        idempotent?: true,
        input: id_obj(),
        run: &__MODULE__.source_delete/2
      ),
      manage(
        name: "feedback_sources_sync",
        method: :post,
        path: "/v1/feedback/sources/sync",
        summary: "Sync every enabled feedback source",
        run: &__MODULE__.sources_sync/2
      ),
      manage(
        name: "feedback_source_sync",
        method: :post,
        path: "/v1/feedback/sources/:id/sync",
        summary: "Sync one feedback source",
        input: id_obj(),
        run: &__MODULE__.source_sync/2
      ),
      manage(
        name: "feedback_feature_request_update",
        method: :patch,
        path: "/v1/feedback/feature-requests/:id",
        summary: "Update title, summary or status of a feature request",
        input: id_obj(%{title: str(500), summary: str(5000), status: enum(@feature_statuses)}),
        run: &__MODULE__.feature_request_update/2
      ),
      manage(
        name: "feedback_feature_request_roadmap_save",
        method: :put,
        path: "/v1/feedback/feature-requests/:id/roadmap",
        summary: "Set the roadmap link of a feature request",
        idempotent?: true,
        input:
          id_obj(%{
            status: enum(@roadmap_statuses),
            milestone: str(500),
            projectUrl: str(2000),
            targetVersion: str(200)
          }),
        run: &__MODULE__.roadmap_save/2
      ),
      manage(
        name: "feedback_feature_request_github_create",
        method: :post,
        path: "/v1/feedback/feature-requests/:id/github-issue",
        summary: "Create the GitHub issue of a feature request (once)",
        idempotent?: true,
        input:
          id_obj(%{
            repository:
              Map.put(
                str(200),
                :description,
                "owner/repository of the app to create the issue in (default: the app's default repository)"
              )
          }),
        run: &__MODULE__.feature_request_github/2
      ),
      manage(
        name: "intelligence_triage_rule_create",
        method: :post,
        path: "/v1/intelligence/triage-rules",
        summary: "Create a triage rule",
        input: obj(triage_props, ["name"]),
        run: &__MODULE__.triage_rule_create/2
      ),
      manage(
        name: "intelligence_triage_rule_update",
        method: :put,
        path: "/v1/intelligence/triage-rules/:id",
        summary: "Replace a triage rule",
        idempotent?: true,
        input: id_obj(triage_props, ["name"]),
        run: &__MODULE__.triage_rule_update/2
      ),
      manage(
        name: "intelligence_triage_rule_delete",
        method: :delete,
        path: "/v1/intelligence/triage-rules/:id",
        summary: "Delete a triage rule",
        destructive?: true,
        idempotent?: true,
        input: id_obj(),
        run: &__MODULE__.triage_rule_delete/2
      ),
      manage(
        name: "intelligence_approval_rule_create",
        method: :post,
        path: "/v1/intelligence/approval-rules",
        summary: "Create an approval rule for responses",
        input: obj(approval_props, ["name"]),
        run: &__MODULE__.approval_rule_create/2
      ),
      manage(
        name: "intelligence_approval_rule_update",
        method: :put,
        path: "/v1/intelligence/approval-rules/:id",
        summary: "Replace an approval rule",
        idempotent?: true,
        input: id_obj(approval_props, ["name"]),
        run: &__MODULE__.approval_rule_update/2
      ),
      manage(
        name: "intelligence_approval_rule_delete",
        method: :delete,
        path: "/v1/intelligence/approval-rules/:id",
        summary: "Delete an approval rule",
        destructive?: true,
        idempotent?: true,
        input: id_obj(),
        run: &__MODULE__.approval_rule_delete/2
      ),
      manage(
        name: "intelligence_followup_create",
        method: :post,
        path: "/v1/intelligence/followups",
        summary: "Create a follow-up campaign for a fixed known issue (drafts are prepared by the worker)",
        input: obj(%{knownIssueId: str(200)}, ["knownIssueId"]),
        run: &__MODULE__.followup_create/2
      ),
      manage(
        name: "intelligence_anomalies_detect",
        method: :post,
        path: "/v1/intelligence/anomalies/detect",
        summary: "Run the anomaly check over the recent reviews",
        run: &__MODULE__.anomalies_detect/2
      ),
      manage(
        name: "intelligence_anomaly_state_set",
        method: :post,
        path: "/v1/intelligence/anomalies/:id/state",
        summary: "Acknowledge, dismiss or reopen an anomaly",
        idempotent?: true,
        input: id_obj(%{state: enum(@anomaly_states)}),
        run: &__MODULE__.anomaly_state/2
      ),
      manage(
        name: "intelligence_release_gates_evaluate",
        method: :post,
        path: "/v1/intelligence/release-gates/evaluate",
        summary: "Evaluate the release gates (rollout signals) of all versions",
        run: &__MODULE__.gates_evaluate/2
      ),
      manage(
        name: "intelligence_release_gate_acknowledge",
        method: :post,
        path: "/v1/intelligence/release-gates/:id/acknowledge",
        summary: "Acknowledge a release gate in state warning or hold",
        input: id_obj(),
        run: &__MODULE__.gate_acknowledge/2
      ),
      manage(
        name: "intelligence_service_status_sync",
        method: :post,
        path: "/v1/intelligence/service-status/sync",
        summary: "Sync the service-status sources",
        run: &__MODULE__.service_status_sync/2
      )
    ]
  end

  # -- helpers --------------------------------------------------------------------------------------------------------

  defp tid(actor), do: actor.tenant_id
  defp lang(input), do: input["locale"] || "en"

  # Plain map of an Ash record's attributes plus keys added with Map.put (e.g. `app_name`); relationships drop out.
  defp plain(%{__struct__: mod} = record) do
    if Ash.Resource.Info.resource?(mod) do
      attrs = mod |> Ash.Resource.Info.attributes() |> Enum.map(& &1.name)
      extra = Map.keys(record) -- Map.keys(mod.__struct__())
      Map.take(record, attrs ++ extra)
    else
      record
    end
  end

  defp plain(other), do: other

  # Stored generated texts are German; English like the pages (`MetriOwlWeb.IntelI18n`).
  defp localized(value, locale), do: value |> APIJSON.clean() |> MetriOwlWeb.IntelI18n.value(locale)

  defp json(raw, fallback), do: Util.json(raw, fallback)

  defp decision(nil), do: nil

  defp decision(d),
    do: %{id: d.id, decision: d.decision, rationale: d.rationale, user_id: d.user_id, updated_at: d.updated_at}

  defp filter_eq(rows, _key, nil), do: rows
  defp filter_eq(rows, key, value), do: Enum.filter(rows, &(Map.get(&1, key) == value))

  defp maybe_put(map, _key, input, name) when not is_map_key(input, name), do: map
  defp maybe_put(map, key, input, name), do: Map.put(map, key, input[name])

  defp not_found({:ok, value}), do: {:ok, value}
  defp not_found(_), do: {:error, :not_found}

  defp created({:ok, id}) when is_binary(id), do: {:created, %{id: id}}
  defp created(other), do: other

  defp saved({:ok, id}) when is_binary(id), do: {:ok, %{id: id}}
  defp saved(other), do: other

  defp exists?(ids, id), do: if(id in ids, do: :ok, else: {:error, :not_found})

  # -- reads ----------------------------------------------------------------------------------------------------------

  @incident_fields ~w(id app_id incident_key title summary status severity app_version label_id review_count
                      known_issue_id github_issue_number github_issue_url github_state created_at updated_at
                      resolved_at)a

  @known_fields ~w(id app_id title description status severity affected_versions fixed_version response_guidance
                   public_text resolved_text
                   github_issue_number github_issue_url github_state verification_status verification_checked_at
                   recurrence_count created_at updated_at resolved_at)a

  @doc false
  def incident_list(actor, input) do
    scope = Overview.scope(actor)
    allowed = MapSet.new(scope.ids)

    rows =
      tid(actor)
      |> ProductIntelligence.list_incidents(actor)
      |> Enum.filter(&MapSet.member?(allowed, &1.app_id))
      |> filter_eq(:status, input["status"])
      |> filter_eq(:app_id, input["appId"])

    decisions = VocManagement.latest_decisions(tid(actor), "incident", Enum.map(rows, & &1.id))

    rows
    |> Enum.map(fn i ->
      i
      |> Map.take(@incident_fields)
      |> Map.merge(%{app_name: scope.names[i.app_id], decision: decision(decisions[i.id])})
    end)
    |> localized(lang(input))
    |> then(&{:ok, &1})
  end

  @doc false
  def incident_get(actor, %{"id" => id} = input) do
    with {:ok, detail} <- not_found(Overview.incident_detail(actor, id)) do
      brief = detail.brief_row

      %{
        incident: Map.take(detail.incident, @incident_fields),
        brief: brief && json(brief.body_json, %{}),
        brief_generated_at: brief && brief.generated_at,
        intel: detail.intel,
        known_issue: detail.known_issue && Map.take(detail.known_issue, @known_fields),
        decision: decision(detail.decision),
        timeline: detail.timeline
      }
      |> localized(lang(input))
      |> then(&{:ok, &1})
    end
  end

  @doc false
  def known_issue_list(actor, input) do
    scope = Overview.scope(actor)
    allowed = MapSet.new(scope.ids)

    tid(actor)
    |> ProductIntelligence.list_known_issues(actor)
    |> Enum.filter(&MapSet.member?(allowed, &1.app_id))
    |> filter_eq(:status, input["status"])
    |> filter_eq(:app_id, input["appId"])
    |> Enum.map(&(&1 |> Map.take(@known_fields) |> Map.put(:app_name, scope.names[&1.app_id])))
    |> then(&{:ok, &1})
  end

  @doc false
  def known_issue_get(actor, %{"id" => id}) do
    with {:ok, issue} <- not_found(ProductIntelligence.get_known_issue(tid(actor), id, actor)),
         true <- Actor.can_access_app?(actor, issue.app_id) || {:error, :not_found} do
      links =
        KnownIssueAppLink
        |> Ash.Query.filter(known_issue_id == ^issue.id)
        |> Ash.read!(MetriOwl.Tenancy.opts(actor))
        |> Enum.map(& &1.app_id)

      {:ok,
       issue
       |> Map.take(@known_fields)
       |> Map.merge(%{
         linked_app_ids: links,
         decision: decision(VocManagement.latest_decisions(tid(actor), "known_issue", [issue.id])[issue.id])
       })}
    end
  end

  @doc false
  def releases(actor, input) do
    data = actor |> Overview.scope() |> Overview.releases()

    data
    |> Map.drop([:app_signals])
    |> Map.put(
      :app_signals,
      Enum.map(data.app_signals, &%{app_id: &1.app.id, app_name: &1.app.name, rows: &1.rows})
    )
    |> localized(lang(input))
    |> then(&{:ok, &1})
  end

  @doc false
  def signals(actor, input) do
    actor |> Overview.scope() |> Overview.signals() |> localized(lang(input)) |> then(&{:ok, &1})
  end

  @doc false
  def status(actor, input) do
    data = actor |> Overview.scope() |> Overview.status()

    data
    |> Map.put(:anomalies, Enum.map(data.anomalies, &anomaly/1))
    |> localized(lang(input))
    |> then(&{:ok, &1})
  end

  defp anomaly(signal) do
    signal
    |> plain()
    |> Map.drop([:evidence_json])
    |> Map.put(:evidence, json(signal.evidence_json, %{}))
  end

  @doc false
  def anomaly_list(actor, input) do
    allowed = MapSet.new(Overview.scope(actor).ids)

    tid(actor)
    |> AbuseDetection.list(actor, input["appId"])
    |> Enum.filter(&MapSet.member?(allowed, &1.app_id))
    |> filter_eq(:state, input["state"])
    |> Enum.map(&anomaly/1)
    |> localized(lang(input))
    |> then(&{:ok, &1})
  end

  @doc false
  def competitor_list(%Actor{app_ids: :all} = actor, _input) do
    {:ok,
     %{
       competitors: FeedbackHub.competitor_intelligence(tid(actor)),
       paused: FeedbackHub.paused_competitors(tid(actor))
     }}
  end

  # Competitors are workspace-wide signals: users restricted to some apps do not see them (as on the page).
  def competitor_list(_actor, _input), do: {:ok, %{competitors: [], paused: []}}

  @doc false
  def evidence_pack_list(actor, _input) do
    allowed = MetriOwl.Intelligence.Apps.list(tid(actor), actor) |> Enum.map(&%{id: &1.id, name: &1.name})
    {:ok, MetriOwl.Insights.AnalystData.packs(actor, allowed)}
  end

  @doc false
  def evidence_pack_get(actor, %{"id" => id}) do
    case Ash.get(MetriOwl.Intelligence.EvidencePack, id, MetriOwl.Tenancy.opts(actor) ++ [not_found_error?: false]) do
      {:ok, %{} = pack} ->
        {:ok, pack |> plain() |> Map.drop([:body_json]) |> Map.put(:body, json(pack.body_json, %{}))}

      _ ->
        {:error, :not_found}
    end
  end

  @doc false
  def triage_rule_list(actor, _input), do: {:ok, Enum.map(Triage.list_rules(tid(actor), actor), &plain/1)}

  @doc false
  def approval_rule_list(actor, _input), do: {:ok, Enum.map(ApprovalRules.list(tid(actor), actor), &plain/1)}

  @doc false
  def followup_list(actor, _input), do: {:ok, Enum.map(Followups.list(tid(actor), actor), &plain/1)}

  @doc false
  def configuration(actor, _input) do
    config = VocManagement.list_configuration(tid(actor), actor)

    shared =
      KnownIssueAppLink
      |> Ash.Query.load(:known_issue)
      |> Ash.read!(MetriOwl.Tenancy.opts(actor))
      |> Enum.map(
        &%{known_issue_id: &1.known_issue_id, app_id: &1.app_id, title: &1.known_issue && &1.known_issue.title}
      )

    {:ok,
     %{
       watchlists:
         Enum.map(config.watchlists, fn w ->
           w |> plain() |> Map.drop([:keywords_json]) |> Map.put(:keywords, json(w.keywords_json, []))
         end),
       outages: Enum.map(config.outages, &plain/1),
       guardrails: Enum.map(config.guardrails, &plain/1),
       store_expectations: Enum.map(config.metadata, &plain/1),
       shared_known_issues: shared
     }}
  end

  @doc false
  def rating_uplift(actor, _input), do: {:ok, RatingUplift.compute(tid(actor), Overview.scope(actor).ids)}

  @doc false
  def feedback_list(actor, input) do
    scope = Overview.scope(actor)

    tid(actor)
    |> FeedbackHub.inbox(500, if(scope.is_admin, do: nil, else: scope.ids))
    |> Enum.filter(&feedback_visible?(scope, &1.app_id))
    |> filter_eq(:status, input["status"])
    |> filter_eq(:source_id, input["sourceId"])
    |> filter_eq(:app_id, input["appId"])
    |> Enum.map(&feedback_row/1)
    |> then(&{:ok, &1})
  end

  # App-less feedback and sources are visible to admins only (as on the page).
  defp feedback_visible?(scope, nil), do: scope.is_admin
  defp feedback_visible?(scope, app_id), do: app_id in scope.ids

  defp feedback_row(row) do
    row |> plain() |> Map.drop([:metadata_json]) |> Map.put(:metadata, json(Map.get(row, :metadata_json), %{}))
  end

  @doc false
  def feedback_get(actor, %{"id" => id}) do
    scope = Overview.scope(actor)

    with {:ok, item} <- not_found(FeedbackHub.get_item(tid(actor), id, actor)),
         true <- feedback_visible?(scope, item.app_id) || {:error, :not_found} do
      links =
        FeedbackLink
        |> Ash.Query.filter(feedback_item_id == ^item.id)
        |> Ash.read!(Util.system(tid(actor)))
        |> Enum.map(&%{entity_type: &1.entity_type, entity_id: &1.entity_id})

      {:ok,
       item
       |> feedback_row()
       |> Map.merge(%{
         app_name: scope.names[item.app_id],
         links: links,
         decision: decision(VocManagement.latest_decisions(tid(actor), "feedback_item", [item.id])[item.id])
       })}
    end
  end

  @doc false
  def source_list(actor, _input) do
    scope = Overview.scope(actor)
    {:ok, tid(actor) |> FeedbackHub.list_sources() |> Enum.filter(&feedback_visible?(scope, &1.app_id))}
  end

  @doc false
  def feature_request_list(actor, input) do
    scope = Overview.scope(actor)
    rows = tid(actor) |> Overview.feature_requests(scope.ids) |> filter_eq(:app_id, input["appId"])
    open = Enum.reject(rows, &(&1.status == "shipped"))

    rows =
      case input["state"] || "open" do
        "open" -> open
        "planned" -> Enum.filter(open, &planned?/1)
        "shipped" -> Enum.filter(rows, &(&1.status == "shipped"))
        _ -> rows
      end

    {:ok, Enum.map(rows, &Map.put(&1, :app_name, scope.names[&1.app_id]))}
  end

  defp planned?(x), do: x.status in ["planned", "in_progress"] or x.roadmap_status in ["planned", "in_progress"]

  @doc false
  def feature_request_get(actor, %{"id" => id}) do
    with {:ok, request} <- not_found(FeatureRequests.get(tid(actor), id, actor)),
         true <- Actor.can_access_app?(actor, request.app_id) || {:error, :not_found} do
      roadmap =
        case Ash.get(FeatureRoadmapLink, request.id, Util.system(tid(actor), not_found_error?: false)) do
          {:ok, %{} = link} -> Map.take(link, [:milestone, :project_url, :target_version, :roadmap_status])
          _ -> nil
        end

      {:ok,
       request
       |> plain()
       |> Map.merge(%{
         roadmap: roadmap,
         decision: decision(VocManagement.latest_decisions(tid(actor), "feature_request", [request.id])[request.id])
       })}
    end
  end

  # -- feedback work (editors) ----------------------------------------------------------------------------------------

  @doc false
  def feedback_create(actor, input) do
    actor
    |> Commands.add_feedback(%{
      source_id: input["sourceId"],
      app_id: input["appId"],
      title: input["title"],
      body: input["body"],
      rating: input["rating"],
      author: input["author"],
      version: input["version"]
    })
    |> created()
  end

  @doc false
  def feedback_status(actor, %{"id" => id, "status" => status}), do: Commands.set_feedback_status(actor, id, status)

  @doc false
  def feedback_link(actor, %{"id" => id} = input) do
    Commands.link_feedback(actor, %{
      feedback_item_id: id,
      entity_type: input["entityType"],
      entity_id: input["entityId"]
    })
  end

  @doc false
  def feedback_decide(actor, %{"id" => id} = input),
    do: actor |> Commands.decide_feedback(id, input["decision"], input["rationale"]) |> created()

  # -- manage (admins) ------------------------------------------------------------------------------------------------

  @known_inputs [
    {:title, "title"},
    {:description, "description"},
    {:status, "status"},
    {:severity, "severity"},
    {:affected_versions, "affectedVersions"},
    {:fixed_version, "fixedVersion"},
    {:response_guidance, "responseGuidance"},
    {:public_text, "publicText"},
    {:resolved_text, "resolvedText"}
  ]

  defp known_attrs(input),
    do: Enum.reduce(@known_inputs, %{}, fn {key, name}, acc -> maybe_put(acc, key, input, name) end)

  @doc false
  def known_issue_create(actor, input) do
    actor |> Commands.create_known_issue(input |> known_attrs() |> Map.put(:app_id, input["appId"])) |> created()
  end

  @doc false
  def known_issue_update(actor, %{"id" => id} = input) do
    with :ok <- Commands.update_known_issue(actor, id, known_attrs(input)),
         {:ok, issue} <- ProductIntelligence.get_known_issue(tid(actor), id, actor),
         do: {:ok, Map.take(issue, @known_fields)}
  end

  @doc false
  def known_issue_github(actor, %{"id" => id} = input),
    do: actor |> Commands.create_github_issue(:known_issue, id, input["repository"]) |> github_issue()

  # `{:ok, %{number, html_url, repo}}` → API shape with `githubRepository`.
  defp github_issue({:ok, %{number: number} = issue}),
    do: {:ok, %{number: number, html_url: issue[:html_url], github_repository: issue[:repo]}}

  defp github_issue(error), do: error

  @doc false
  def known_issue_link(actor, %{"id" => id, "appId" => app_id}), do: Commands.link_known_issue(actor, id, app_id)

  @doc false
  def known_issue_unlink(actor, %{"id" => id, "app_id" => app_id}), do: Commands.unlink_known_issue(actor, id, app_id)

  @doc false
  def incident_status(actor, %{"id" => id, "status" => status}) do
    with :ok <- Commands.set_incident_status(actor, id, status), do: {:ok, %{id: id, status: status}}
  end

  @doc false
  def incident_promote(actor, %{"id" => id}) do
    with {:ok, known_issue_id} <- Commands.promote_incident(actor, id), do: {:ok, %{known_issue_id: known_issue_id}}
  end

  @doc false
  def incident_github(actor, %{"id" => id} = input),
    do: actor |> Commands.create_github_issue(:incident, id, input["repository"]) |> github_issue()

  @doc false
  def analyses_run(actor, _input), do: Commands.run_analyses(actor)

  defp watchlist_input(input, id) do
    %{
      id: id,
      app_id: input["appId"],
      version: input["version"],
      topic: input["topic"],
      keywords: input["keywords"] || [],
      severity: input["severity"],
      active: input["active"]
    }
  end

  @doc false
  def watchlist_create(actor, input), do: actor |> Commands.save_watchlist(watchlist_input(input, nil)) |> created()

  @doc false
  def watchlist_update(actor, %{"id" => id} = input) do
    with :ok <- Commands.admin(actor),
         :ok <- exists?(Enum.map(VocManagement.list_configuration(tid(actor), actor).watchlists, & &1.id), id),
         do: actor |> Commands.save_watchlist(watchlist_input(input, id)) |> saved()
  end

  @doc false
  def watchlist_delete(actor, %{"id" => id}), do: Commands.delete_watchlist(actor, id)

  @doc false
  def outage_start(actor, input) do
    actor
    |> Commands.start_outage(%{
      app_id: input["appId"],
      incident_id: input["incidentId"],
      title: input["title"],
      guidance: input["guidance"],
      sla_hours: input["slaHours"] || 1
    })
    |> created()
  end

  @doc false
  def outage_end(actor, %{"id" => id}), do: Commands.end_outage(actor, id)

  @doc false
  def decision_record(actor, input) do
    actor
    |> Commands.record_decision(%{
      entity_type: input["entityType"],
      entity_id: input["entityId"],
      decision: input["decision"],
      rationale: input["rationale"]
    })
    |> created()
  end

  @doc false
  def guardrails_save(actor, %{"app_id" => app_id} = input) do
    Commands.save_guardrails(actor, %{
      app_id: app_id,
      medical_claims: input["medicalClaims"],
      refund_promises: input["refundPromises"],
      guarantee_promises: input["guaranteePromises"],
      liability_admissions: input["liabilityAdmissions"],
      pii_publication: input["piiPublication"],
      custom_rules: input["customRules"]
    })
  end

  @doc false
  def metadata_save(actor, %{"app_id" => app_id} = input) do
    Commands.save_metadata(actor, %{
      app_id: app_id,
      store_claims: input["storeClaims"],
      expected_capabilities: input["expectedCapabilities"],
      unsupported_capabilities: input["unsupportedCapabilities"]
    })
  end

  @doc false
  def evidence_pack_create(actor, input),
    do: actor |> Commands.generate_evidence_pack(input["entityType"], input["entityId"]) |> created()

  defp competitor_input(input, id) do
    %{
      id: id,
      name: input["name"],
      apple_id: input["appleId"],
      country: input["country"] || "us",
      enabled: input["enabled"]
    }
  end

  defp competitor_ids(actor) do
    Enum.map(FeedbackHub.competitor_intelligence(tid(actor)) ++ FeedbackHub.paused_competitors(tid(actor)), & &1.id)
  end

  @doc false
  def competitor_create(actor, input), do: actor |> Commands.save_competitor(competitor_input(input, nil)) |> created()

  @doc false
  def competitor_update(actor, %{"id" => id} = input) do
    with :ok <- Commands.admin(actor),
         :ok <- exists?(competitor_ids(actor), id),
         do: actor |> Commands.save_competitor(competitor_input(input, id)) |> saved()
  end

  @doc false
  def competitor_delete(actor, %{"id" => id}), do: Commands.delete_competitor(actor, id)

  @doc false
  def competitors_poll(actor, _input), do: Commands.poll_all_competitors(actor)

  @doc false
  def competitor_poll(actor, %{"id" => id}) do
    with :ok <- Commands.admin(actor),
         :ok <- exists?(competitor_ids(actor), id),
         do: Commands.poll_competitor(actor, id)
  end

  defp source_input(input, id) do
    %{
      id: id,
      app_id: input["appId"],
      name: input["name"],
      kind: input["kind"],
      endpoint: input["endpoint"],
      token: input["token"],
      enabled: input["enabled"]
    }
  end

  defp source_ids(actor), do: Enum.map(FeedbackHub.list_sources(tid(actor)), & &1.id)

  @doc false
  def source_create(actor, input), do: actor |> Commands.save_feedback_source(source_input(input, nil)) |> created()

  @doc false
  def source_update(actor, %{"id" => id} = input) do
    with :ok <- Commands.admin(actor),
         :ok <- exists?(source_ids(actor), id),
         do: actor |> Commands.save_feedback_source(source_input(input, id)) |> saved()
  end

  @doc false
  def source_delete(actor, %{"id" => id}), do: Commands.delete_feedback_source(actor, id)

  @doc false
  def sources_sync(actor, _input), do: Commands.poll_all_feedback_sources(actor)

  @doc false
  def source_sync(actor, %{"id" => id}) do
    with :ok <- Commands.admin(actor),
         :ok <- exists?(source_ids(actor), id),
         do: Commands.poll_feedback_source(actor, id)
  end

  @doc false
  def feature_request_update(actor, %{"id" => id} = input) do
    attrs =
      %{}
      |> maybe_put(:title, input, "title")
      |> maybe_put(:summary, input, "summary")
      |> maybe_put(:status, input, "status")

    with :ok <- Commands.update_feature_request(actor, id, attrs),
         {:ok, request} <- FeatureRequests.get(tid(actor), id, actor),
         do: {:ok, plain(request)}
  end

  @doc false
  def roadmap_save(actor, %{"id" => id} = input) do
    Commands.save_roadmap_link(actor, %{
      feature_request_id: id,
      milestone: input["milestone"],
      project_url: input["projectUrl"],
      target_version: input["targetVersion"],
      status: input["status"]
    })
  end

  @doc false
  def feature_request_github(actor, %{"id" => id} = input),
    do: actor |> Commands.create_github_issue(:feature_request, id, input["repository"]) |> github_issue()

  defp triage_input(input, id) do
    %{
      id: id,
      app_id: input["appId"],
      name: input["name"],
      enabled: input["enabled"],
      priority_order: input["priorityOrder"],
      min_rating: input["minRating"],
      max_rating: input["maxRating"],
      label_slug: input["labelSlug"],
      territory: input["territory"],
      review_status: input["reviewStatus"],
      assign_user_id: input["assignUserId"],
      priority: input["priority"],
      route: input["route"],
      snooze_hours: input["snoozeHours"],
      sla_hours: input["slaHours"]
    }
  end

  @doc false
  def triage_rule_create(actor, input), do: actor |> Commands.save_triage_rule(triage_input(input, nil)) |> created()

  @doc false
  def triage_rule_update(actor, %{"id" => id} = input) do
    with :ok <- Commands.admin(actor),
         :ok <- exists?(Enum.map(Triage.list_rules(tid(actor), actor), & &1.id), id),
         do: actor |> Commands.save_triage_rule(triage_input(input, id)) |> saved()
  end

  @doc false
  def triage_rule_delete(actor, %{"id" => id}), do: Commands.delete_triage_rule(actor, id)

  defp approval_input(input, id) do
    %{
      id: id,
      app_id: input["appId"],
      name: input["name"],
      enabled: input["enabled"] != false,
      priority_order: input["priorityOrder"],
      min_rating: input["minRating"],
      max_rating: input["maxRating"],
      label_slug: input["labelSlug"],
      route: input["route"],
      quality_status: input["qualityStatus"],
      author_role: input["authorRole"],
      require_admin: input["requireAdmin"] == true
    }
  end

  @doc false
  def approval_rule_create(actor, input),
    do: actor |> Commands.save_approval_rule(approval_input(input, nil)) |> created()

  @doc false
  def approval_rule_update(actor, %{"id" => id} = input) do
    with :ok <- Commands.admin(actor),
         :ok <- exists?(Enum.map(ApprovalRules.list(tid(actor), actor), & &1.id), id),
         do: actor |> Commands.save_approval_rule(approval_input(input, id)) |> saved()
  end

  @doc false
  def approval_rule_delete(actor, %{"id" => id}), do: Commands.delete_approval_rule(actor, id)

  @doc false
  def followup_create(actor, %{"knownIssueId" => id}), do: actor |> Commands.create_followup(id) |> created()

  @doc false
  def anomalies_detect(actor, _input), do: Commands.detect_anomalies(actor)

  @doc false
  def anomaly_acknowledge(actor, %{"id" => id} = input) do
    with {:ok, signal} <- Commands.acknowledge_anomaly(actor, id) do
      {:ok, signal |> anomaly() |> localized(lang(input))}
    end
  end

  @doc false
  def anomaly_state(actor, %{"id" => id} = input), do: Commands.set_anomaly_state(actor, id, input["state"])

  @doc false
  def gates_evaluate(actor, _input), do: Commands.evaluate_gates(actor)

  @doc false
  def gate_acknowledge(actor, %{"id" => id}) do
    case Commands.acknowledge_gate(actor, id) do
      {:ok, gate} -> {:ok, %{id: gate.id, state: gate.state, acknowledged_score: Map.get(gate, :acknowledged_score)}}
      other -> other
    end
  end

  @doc false
  def service_status_sync(actor, _input), do: Commands.sync_service_status(actor)
end
