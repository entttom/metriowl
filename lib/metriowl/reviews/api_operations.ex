defmodule MetriOwl.Reviews.APIOperations do
  @moduledoc """
  API operations of the review workflow (REST `/api/v1/…` and MCP, see `MetriOwl.Public.Operations`): work queue,
  review detail and context, assignment, status, snooze, labels, priority, bulk actions, Inbox Zero, drafts (manual,
  AI, template), publishing under the approval rules, approvals, tools (classify, escalate, translate, tickets,
  issues, detail requests, support links), saved views, templates, labels and the file downloads (export,
  hand-off attachments). The implementations are in `MetriOwl.Reviews.APIReads` and `MetriOwl.Reviews.APIWrites`.

  Static paths (`/v1/reviews/queue`, `/summary`, `/export`, `/bulk`) come before `/v1/reviews/:id`, because the
  directory matches in order.
  """

  alias MetriOwl.Public.Operation
  alias MetriOwl.Reviews.{APIReads, APISupport, APIWrites}

  @id %{type: "string", minLength: 1, maxLength: 200}
  @edit_version %{
    type: "integer",
    minimum: 0,
    description: "editVersion of the review as last read (optimistic lock); default: the current one"
  }

  def operations, do: reads() ++ writes() ++ responses() ++ manage()

  defp object(properties, required \\ []),
    do: %{type: "object", properties: properties, required: required, additionalProperties: false}

  # Defaults of the three kinds; every call passes one keyword list.
  defp read(opts) do
    [method: :get, permissions: ["reviews:read"], input: object(%{id: @id}, ["id"])]
    |> Keyword.merge(opts)
    |> Operation.new()
  end

  defp write(opts) do
    [method: :post, permissions: ["reviews:write"], min_role: "editor", read_only?: false]
    |> Keyword.merge(opts)
    |> Operation.new()
  end

  defp manage_op(opts) do
    [permissions: ["reviews:manage"], min_role: "admin", read_only?: false]
    |> Keyword.merge(opts)
    |> Operation.new()
  end

  # ------------------------------------------------------------------------------------------------ reads

  defp reads do
    filters = APISupport.filter_props()

    [
      read(
        name: "reviews_queue_list",
        path: "/v1/reviews/queue",
        summary: "List the review work queue with all filters",
        description:
          "Work queue of /reviews: scope (open, mine, unassigned, overdue, all; default open), search, app, version, " <>
            "rating, status, assignee, label, priority, route and sort. Snoozed reviews are not open.",
        input: object(filters),
        paginated?: true,
        run: &APIReads.queue/2
      ),
      read(
        name: "reviews_queue_summary",
        path: "/v1/reviews/summary",
        summary: "Headline and tab counts of the work queue",
        input: object(filters),
        run: &APIReads.summary/2
      ),
      read(
        name: "reviews_export_download",
        path: "/v1/reviews/export",
        summary: "Download the filtered reviews as CSV or JSON",
        description: "File download of the filtered work queue (default scope all, CSV with BOM). REST only.",
        input: object(Map.put(filters, :format, %{type: "string", enum: ["csv", "json"]})),
        response: :file,
        run: &APIReads.export/2
      ),
      read(
        name: "reviews_review_get",
        path: "/v1/reviews/:id",
        summary: "One review with drafts, quality gates, notes and history",
        run: &APIReads.review/2
      ),
      read(
        name: "reviews_review_context_get",
        path: "/v1/reviews/:id/context",
        summary: "Context of a review: translations, escalations, tickets, issues, telemetry, status, hand-offs",
        run: &APIReads.context/2
      ),
      read(
        name: "reviews_review_similar_list",
        path: "/v1/reviews/:id/similar",
        summary: "Similar reviews and published response examples",
        run: &APIReads.similar/2
      ),
      read(
        name: "reviews_review_journey_get",
        path: "/v1/reviews/:id/journey",
        summary: "Earlier reviews of the same (pseudonymous) reviewer and the revisions of this review",
        run: &APIReads.journey/2
      ),
      read(
        name: "reviews_review_assignees_list",
        path: "/v1/reviews/:id/assignees",
        summary: "Users the review can be assigned to and users that can be mentioned in notes",
        run: &APIReads.assignees/2
      ),
      read(
        name: "reviews_review_templates_list",
        path: "/v1/reviews/:id/templates",
        summary: "Response templates available for the review's app",
        run: &APIReads.review_templates/2
      ),
      read(
        name: "reviews_draft_quality_gate_get",
        path: "/v1/reviews/:id/drafts/:draft_id/quality-gate",
        summary: "Latest quality-gate result of a draft",
        input: object(%{id: @id, draft_id: @id}, ["id", "draft_id"]),
        run: &APIReads.quality_gate/2
      ),
      read(
        name: "reviews_handoff_attachment_download",
        path: "/v1/reviews/:id/handoff-attachments/:submission_id",
        summary: "Download the attachment of a support hand-off submission",
        description: "File download (png, jpeg, webp, pdf, else octet-stream; at most 8 MB). REST only.",
        input: object(%{id: @id, submission_id: @id}, ["id", "submission_id"]),
        response: :file,
        run: &APIReads.attachment/2
      ),
      read(
        name: "reviews_views_list",
        path: "/v1/views",
        summary: "Saved work-queue views of the calling user",
        input: object(%{}),
        paginated?: true,
        run: &APIReads.views/2
      ),
      read(
        name: "reviews_inbox_zero_get",
        path: "/v1/inbox-zero",
        summary: "Inbox Zero focus queue (SLA first, then lowest rating) with counts and today's progress",
        input: object(%{size: %{type: "integer", minimum: 1, maximum: 100}}),
        run: &APIReads.inbox_zero/2
      ),
      read(
        name: "reviews_labels_list",
        path: "/v1/labels",
        summary: "Enabled review labels",
        input: object(%{}),
        paginated?: true,
        run: &APIReads.labels/2
      )
    ]
  end

  # ------------------------------------------------------------------------------------------------ reviews:write

  defp writes do
    id_only = object(%{id: @id, editVersion: @edit_version}, ["id"])
    filters = APISupport.filter_props()

    [
      write(
        name: "reviews_bulk_apply",
        path: "/v1/reviews/bulk",
        summary: "Apply one action to many reviews, with a result per id",
        input:
          object(
            %{
              ids: %{type: "array", items: %{type: "string", maxLength: 200}, maxItems: 500},
              selectAll: %{
                type: "boolean",
                description: "Use all reviews matching filters (at most 500) instead of ids"
              },
              filters: object(filters),
              action: %{type: "string", enum: ~w(claim unassign assign status snooze label_add label_remove priority)},
              value: %{
                type: "string",
                maxLength: 200,
                description:
                  "assign: user id (needs reviews:manage) · status: ignored|no_reply · snooze: 24|72|168 (hours) · " <>
                    "label_add/label_remove: label id · priority: urgent|high|normal|low"
              }
            },
            ["action"]
          ),
        run: &APIWrites.bulk/2
      ),
      write(
        name: "reviews_review_claim",
        path: "/v1/reviews/:id/claim",
        summary: "Claim a review (assign it to yourself)",
        description:
          "Assigns the review to the calling user. A review held by a colleague can only be taken over by an admin " <>
            "with reviews:manage.",
        input: id_only,
        run: &APIWrites.claim/2
      ),
      write(
        name: "reviews_review_release",
        path: "/v1/reviews/:id/release",
        summary: "Release your assignment of a review",
        description: "Removes the assignment. Releasing someone else's assignment needs an admin with reviews:manage.",
        input: id_only,
        run: &APIWrites.release/2
      ),
      write(
        name: "reviews_review_status_set",
        path: "/v1/reviews/:id/status",
        summary: "Close a review without a response (no reply needed or ignored)",
        input: object(%{id: @id, status: %{type: "string", enum: ["no_reply", "ignored"]}}, ["id", "status"]),
        run: &APIWrites.set_status/2
      ),
      write(
        name: "reviews_review_snooze",
        path: "/v1/reviews/:id/snooze",
        summary: "Snooze a review until a date",
        input:
          object(
            %{
              id: @id,
              until: %{type: "string", format: "date-time", description: "At most 30 days ahead"},
              hours: %{type: "integer", minimum: 1, maximum: 720, description: "Alternative to until"}
            },
            ["id"]
          ),
        run: &APIWrites.snooze/2
      ),
      write(
        name: "reviews_review_unsnooze",
        path: "/v1/reviews/:id/unsnooze",
        summary: "End the snooze of a review",
        input: object(%{id: @id}, ["id"]),
        run: &APIWrites.unsnooze/2
      ),
      write(
        name: "reviews_review_reopen",
        path: "/v1/reviews/:id/reopen",
        summary: "Reopen a review that was closed without a response",
        description:
          "Undoes reviews_review_status_set: a review marked no_reply or ignored gets back the status it had before " <>
            "and is open in the work queue again. Same rules as marking it (assigned editor or admin).",
        input: object(%{id: @id}, ["id"]),
        run: &APIWrites.reopen/2
      ),
      write(
        name: "reviews_review_note_add",
        path: "/v1/reviews/:id/internal-notes",
        permissions: ["notes:write"],
        summary: "Add an internal note to a review",
        description:
          "The same internal note as in the web (at most 4000 characters, @username notifies a colleague with " <>
            "access to the app). Notes are never published; they are listed in reviews_review_get.",
        input: object(%{id: @id, body: %{type: "string", minLength: 1, maxLength: 4000}}, ["id", "body"]),
        run: &APIWrites.add_note/2
      ),
      write(
        name: "reviews_review_label_set",
        path: "/v1/reviews/:id/labels",
        summary: "Add or remove a label of a review",
        input: object(%{id: @id, labelId: @id, mode: %{type: "string", enum: ["add", "remove"]}}, ["id", "labelId"]),
        run: &APIWrites.set_label/2
      ),
      write(
        name: "reviews_review_priority_set",
        path: "/v1/reviews/:id/priority",
        summary: "Set the triage priority of a review",
        input: object(%{id: @id, priority: %{type: "string", enum: ~w(urgent high normal low)}}, ["id", "priority"]),
        run: &APIWrites.set_priority/2
      ),
      write(
        name: "reviews_inbox_zero_decide",
        path: "/v1/inbox-zero/decisions",
        summary: "Decide on a review in Inbox Zero",
        input:
          object(
            %{
              reviewId: @id,
              action: %{type: "string", enum: ~w(claim no_reply ignore snooze unsnooze)},
              snoozeHours: %{type: "integer", minimum: 1, maximum: 720}
            },
            ["reviewId", "action"]
          ),
        run: &APIWrites.inbox_decide/2
      ),
      write(
        name: "reviews_draft_ai_create",
        path: "/v1/reviews/:id/drafts/ai",
        summary: "Generate an AI response draft",
        description: "Generates a draft with the tenant's AI settings and budget (slow). Needs the assignment.",
        input:
          object(
            %{
              id: @id,
              editVersion: @edit_version,
              instruction: %{type: "string", maxLength: 2000},
              includeNotes: %{type: "boolean", description: "Use the internal notes as context"}
            },
            ["id"]
          ),
        run: &APIWrites.create_ai_draft/2
      ),
      write(
        name: "reviews_draft_template_create",
        path: "/v1/reviews/:id/drafts/template",
        summary: "Create a response draft from a template",
        input: object(%{id: @id, editVersion: @edit_version, templateId: @id}, ["id", "templateId"]),
        run: &APIWrites.create_template_draft/2
      ),
      write(
        name: "reviews_draft_delete",
        method: :delete,
        path: "/v1/reviews/:id/drafts/:draft_id",
        summary: "Delete an AI draft that was not approved yet",
        destructive?: true,
        input: object(%{id: @id, draft_id: @id, editVersion: @edit_version}, ["id", "draft_id"]),
        run: &APIWrites.delete_draft/2
      ),
      write(
        name: "reviews_draft_backtranslate",
        path: "/v1/reviews/:id/drafts/:draft_id/backtranslate",
        summary: "Back-translate a draft",
        input: object(%{id: @id, draft_id: @id, targetLanguage: %{type: "string", maxLength: 40}}, ["id", "draft_id"]),
        run: &APIWrites.backtranslate/2
      ),
      write(
        name: "reviews_review_classify",
        path: "/v1/reviews/:id/classify",
        summary: "Assign labels to a review with AI",
        input: object(%{id: @id}, ["id"]),
        run: &APIWrites.classify/2
      ),
      write(
        name: "reviews_review_translate",
        path: "/v1/reviews/:id/translate",
        summary: "Translate a review",
        input:
          object(%{id: @id, targetLanguage: %{type: "string", maxLength: 40, description: "Default German"}}, ["id"]),
        run: &APIWrites.translate/2
      ),
      write(
        name: "reviews_review_spam_set",
        path: "/v1/reviews/:id/spam",
        summary: "Set the content screening state of a review",
        input:
          object(%{id: @id, state: %{type: "string", enum: MetriOwl.Reviews.Tools.spam_states()}}, ["id", "state"]),
        run: &APIWrites.set_spam/2
      ),
      write(
        name: "reviews_escalation_create",
        path: "/v1/reviews/:id/escalations",
        summary: "Escalate a review to support or development",
        input:
          object(
            %{
              id: @id,
              kind: %{type: "string", enum: ["support", "development"]},
              note: %{type: "string", maxLength: 5000},
              sendSupportEmail: %{type: "boolean"},
              createGithubIssue: %{type: "boolean"},
              githubRepository: %{
                type: "string",
                maxLength: 200,
                description: "owner/repository of the app for the issue (default: the app's default repository)"
              }
            },
            ["id"]
          ),
        run: &APIWrites.escalate/2
      ),
      write(
        name: "reviews_escalation_resolve",
        path: "/v1/reviews/:id/escalations/:escalation_id/resolve",
        summary: "Mark an escalation as resolved",
        input: object(%{id: @id, escalation_id: @id}, ["id", "escalation_id"]),
        run: &APIWrites.resolve_escalation/2
      ),
      write(
        name: "reviews_ticket_create",
        path: "/v1/reviews/:id/tickets",
        summary: "Create a support ticket from a review",
        input: object(%{id: @id, integrationId: @id}, ["id", "integrationId"]),
        run: &APIWrites.create_ticket/2
      ),
      write(
        name: "reviews_issue_create",
        path: "/v1/reviews/:id/issues",
        summary: "Create a development issue (GitHub, Jira, Linear) from a review",
        input: object(%{id: @id, integrationId: @id}, ["id", "integrationId"]),
        run: &APIWrites.create_issue/2
      ),
      write(
        name: "reviews_detail_request_create",
        path: "/v1/reviews/:id/detail-requests",
        summary: "Create a follow-up question draft asking the reviewer for details",
        input: object(%{id: @id}, ["id"]),
        run: &APIWrites.detail_request/2
      ),
      write(
        name: "reviews_handoff_create",
        path: "/v1/reviews/:id/handoffs",
        summary: "Create a one-time support link for the reviewer",
        description: "The returned url is shown only once; it is not stored in readable form.",
        input: object(%{id: @id, ttlDays: %{type: "integer", minimum: 1, maximum: 90}}, ["id"]),
        run: &APIWrites.create_handoff/2
      ),
      write(
        name: "reviews_view_create",
        path: "/v1/views",
        summary: "Save a work-queue view",
        input:
          object(
            %{
              name: %{type: "string", minLength: 1, maxLength: 80},
              query: %{type: "string", maxLength: 2000, description: "Query string of /reviews (scope=…&q=…)"},
              filters: object(filters)
            },
            ["name"]
          ),
        run: &APIWrites.create_view/2
      ),
      write(
        name: "reviews_view_delete",
        method: :delete,
        path: "/v1/views/:id",
        summary: "Delete a saved view",
        destructive?: true,
        input: object(%{id: @id}, ["id"]),
        run: &APIWrites.delete_view/2
      )
    ]
  end

  # ------------------------------------------------------------------------------------------------ responses, approvals

  defp responses do
    publish_props = %{
      editVersion: @edit_version,
      acknowledgeWarning: %{type: "boolean"},
      overrideReason: %{type: "string", minLength: 8, maxLength: 500}
    }

    [
      write(
        name: "reviews_draft_create",
        path: "/v1/reviews/:id/drafts",
        permissions: ["responses:write"],
        summary: "Save a response draft",
        description: "Saves a manual draft (needs the assignment). Publish it with reviews_draft_publish.",
        input:
          object(%{id: @id, editVersion: @edit_version, body: %{type: "string", maxLength: 20_000}}, ["id", "body"]),
        run: &APIWrites.create_draft/2
      ),
      write(
        name: "reviews_draft_publish",
        path: "/v1/reviews/:id/drafts/:draft_id/publish",
        permissions: ["responses:write"],
        destructive?: true,
        summary: "Publish a draft under the approval rules",
        description:
          "Runs the quality gate, then publishes to the store or, when an approval rule applies to an editor, " <>
            "submits it for admin approval. A warning needs acknowledgeWarning; a block an admin with " <>
            "overrideReason. Admins publish at once and need reviews:publish for it.",
        input: object(Map.merge(publish_props, %{id: @id, draft_id: @id}), ["id", "draft_id"]),
        run: &APIWrites.publish/2
      ),
      read(
        name: "reviews_approvals_list",
        path: "/v1/approvals",
        permissions: ["reviews:publish"],
        min_role: "admin",
        summary: "Drafts awaiting admin approval with their review and quality gate",
        paginated?: true,
        input: object(%{}),
        run: &APIReads.approvals/2
      ),
      write(
        name: "reviews_approval_approve",
        path: "/v1/approvals/:draft_id/approve",
        permissions: ["reviews:publish"],
        min_role: "admin",
        destructive?: true,
        summary: "Approve and publish a draft awaiting approval",
        description:
          "Publishes exactly this draft version like the approvals page. A quality-gate warning needs " <>
            "acknowledgeWarning, a block overrideReason (at least 8 characters).",
        input: object(Map.put(publish_props, :draft_id, @id), ["draft_id"]),
        run: &APIWrites.approve/2
      )
    ]
  end

  # ------------------------------------------------------------------------------------------------ reviews:manage

  defp manage do
    template_props = %{
      name: %{type: "string", maxLength: 200},
      appId: %{type: ["string", "null"], maxLength: 200, description: "Empty or null for all apps"},
      kind: %{type: "string", enum: ["text", "ai_instruction"]},
      body: %{
        type: "string",
        maxLength: 20_000,
        description: "Variables: {{app}} {{reviewer}} {{rating}} {{support_email}} {{support_url}}"
      }
    }

    [
      manage_op(
        name: "reviews_review_assign",
        method: :post,
        path: "/v1/reviews/:id/assign",
        permissions: ["reviews:write", "reviews:manage"],
        summary: "Assign a review to a user (or unassign)",
        input:
          object(
            %{id: @id, editVersion: @edit_version, assignedUserId: %{type: ["string", "null"], maxLength: 200}},
            ["id"]
          ),
        run: &APIWrites.assign/2
      ),
      manage_op(
        name: "reviews_templates_list",
        method: :get,
        path: "/v1/templates",
        read_only?: true,
        paginated?: true,
        summary: "List all response templates",
        input: object(%{}),
        run: &APIReads.templates/2
      ),
      manage_op(
        name: "reviews_template_create",
        method: :post,
        path: "/v1/templates",
        summary: "Create a response template",
        input: object(template_props, ["name", "body"]),
        run: &APIWrites.create_template/2
      ),
      manage_op(
        name: "reviews_template_update",
        method: :patch,
        path: "/v1/templates/:id",
        summary: "Change a response template",
        input: object(Map.merge(template_props, %{id: @id, enabled: %{type: "boolean"}}), ["id"]),
        run: &APIWrites.update_template/2
      ),
      manage_op(
        name: "reviews_labels_all_list",
        method: :get,
        path: "/v1/labels/all",
        read_only?: true,
        paginated?: true,
        summary: "List all labels including disabled ones",
        input: object(%{}),
        run: &APIReads.all_labels/2
      ),
      manage_op(
        name: "reviews_label_create",
        method: :post,
        path: "/v1/labels",
        summary: "Create a review label",
        input:
          object(
            %{
              name: %{type: "string", maxLength: 200},
              slug: %{type: "string", maxLength: 64, description: "2–64 lowercase letters, digits and hyphens"},
              description: %{type: "string", maxLength: 2000}
            },
            ["name", "slug"]
          ),
        run: &APIWrites.create_label/2
      ),
      manage_op(
        name: "reviews_label_update",
        method: :patch,
        path: "/v1/labels/:id",
        summary: "Change a review label",
        input:
          object(
            %{
              id: @id,
              name: %{type: "string", maxLength: 200},
              description: %{type: ["string", "null"], maxLength: 2000},
              enabled: %{type: "boolean"}
            },
            ["id"]
          ),
        run: &APIWrites.update_label/2
      )
    ]
  end
end
