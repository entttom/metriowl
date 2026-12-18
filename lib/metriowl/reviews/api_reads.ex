defmodule MetriOwl.Reviews.APIReads do
  @moduledoc """
  Reading operations of the review API (`MetriOwl.Reviews.APIOperations`): work queue with all filters, headline
  counts, review detail with drafts, quality gates, notes and history, context tabs, similar reviews, reviewer
  journey, assignment candidates, templates, saved views, Inbox Zero, labels, approvals and the file downloads
  (CSV/JSON export, hand-off attachments). Every read runs as the actor, so app access applies as in the web UI.
  """

  require Ash.Query

  alias MetriOwl.{Actor, Tenancy}
  alias MetriOwl.Auth.Access
  alias MetriOwl.Public.Executor
  alias MetriOwl.Reviews.{APISupport, Collaboration, Context, Deps, DetailRequests, Export, HandoffAttachments}
  alias MetriOwl.Reviews.{InboxZero, Labels, QualityGate, Records, ReleaseNotes, Review, ReviewDraft, ReviewNote}
  alias MetriOwl.Reviews.{SavedViews, Templates, WorkQueue, Workspace}

  @body_max 4000

  # ------------------------------------------------------------------------------------------------ work queue

  @doc false
  def queue(%Actor{} = actor, input) do
    filters = APISupport.filters(input, "open")
    limit = input["limit"] || 50
    offset = offset(input["cursor"], "reviews_queue_list")
    %{rows: rows, more?: more?} = WorkQueue.page(actor, filters, offset, limit)
    next = if more?, do: Executor.encode_cursor(offset + limit, "reviews_queue_list")
    {:page, Enum.map(rows, &APISupport.review(&1, body_max: @body_max)), next}
  end

  defp offset(cursor, name) when is_binary(cursor) and cursor != "" do
    case Executor.decode_cursor(cursor, name) do
      {:ok, offset} -> offset
      _ -> 0
    end
  end

  defp offset(_cursor, _name), do: 0

  @doc false
  def summary(%Actor{} = actor, input) do
    filters = APISupport.filters(input, "open")
    result = WorkQueue.query(actor, filters, page_size: 1)

    {:ok,
     %{
       headline: WorkQueue.summary(actor),
       scope: filters.scope,
       scope_counts: result.scope_counts,
       matched_count: result.matched_count,
       statuses: result.statuses,
       versions: result.versions,
       languages: result.languages
     }}
  end

  # ------------------------------------------------------------------------------------------------ detail

  @doc false
  def review(%Actor{} = actor, %{"id" => id}) do
    with {:ok, review, app} <- APISupport.readable(actor, id) do
      opts = Tenancy.opts(actor)
      tenant_id = actor.tenant_id
      review = Ash.load!(review, [:app, :assigned_user, :triage_state, label_assignments: :label], opts)
      review_id = review.id
      names = APISupport.user_names(actor)

      drafts =
        ReviewDraft
        |> Ash.Query.filter(review_id == ^review_id and status not in ["manual_input", "consumed"])
        |> Ash.Query.sort(version_number: :desc)
        |> Ash.read!(opts)

      gates = QualityGate.latest_for_drafts(tenant_id, Enum.map(drafts, & &1.id))

      notes =
        ReviewNote
        |> Ash.Query.filter(review_id == ^review_id)
        |> Ash.Query.sort(created_at: :desc)
        |> Ash.read!(opts)
        |> Enum.map(
          &%{id: &1.id, body: &1.body, user_id: &1.user_id, user_name: names[&1.user_id], created_at: &1.created_at}
        )

      # The history of one review belongs to the review (shown to everyone who may open it), like the web page.
      history =
        MetriOwl.Accounts.AuditLog
        |> Ash.Query.filter(entity_id == ^review_id)
        |> Ash.Query.sort(created_at: :desc)
        |> Ash.Query.limit(200)
        |> Ash.read!(Tenancy.system_opts(tenant_id))
        |> Enum.map(&%{event: &1.event, user_id: &1.user_id, user_name: names[&1.user_id], created_at: &1.created_at})

      can_work = Collaboration.user_can_work_on_review?(tenant_id, actor, review)

      needs_approval =
        actor.role != "admin" and can_work and
          match?(%{required: true}, Deps.approval_policies().decide(tenant_id, review, nil, actor.role))

      {:ok,
       review
       |> APISupport.review()
       |> Map.merge(%{
         drafts: Enum.map(drafts, &APISupport.draft(&1, gates)),
         notes: notes,
         history: history,
         response_rules: %{
           max_chars: Workspace.max_chars(app),
           allowed_claims: APISupport.blank(app.allowed_claims),
           forbidden_claims: APISupport.blank(app.forbidden_claims),
           known_issues: APISupport.blank(app.known_issues),
           requires_admin_approval: app.requires_admin_approval
         },
         you_can: %{
           work: can_work,
           respond: can_work and Actor.permitted?(actor, "responses:write"),
           publish_directly: can_work and actor.role == "admin" and Actor.permitted?(actor, "reviews:publish"),
           needs_approval: needs_approval,
           claim:
             Access.can_edit_reviews?(actor) and review.assigned_user_id != actor.user_id and
               (is_nil(review.assigned_user_id) or (actor.role == "admin" and APISupport.takeover?(actor)))
         }
       })}
    end
  end

  @doc false
  def quality_gate(%Actor{} = actor, %{"id" => id, "draft_id" => draft_id}) do
    with {:ok, review, _app} <- APISupport.readable(actor, id),
         {:ok, draft} <- draft_of(actor, review, draft_id) do
      {:ok,
       %{
         draft: APISupport.draft(draft),
         quality_gate: APISupport.gate(QualityGate.latest_for_draft(actor.tenant_id, draft.id))
       }}
    end
  end

  defp draft_of(actor, review, draft_id) do
    case Ash.get(ReviewDraft, draft_id, Tenancy.opts(actor, not_found_error?: false)) do
      {:ok, %ReviewDraft{review_id: review_id} = draft} when review_id == review.id -> {:ok, draft}
      _ -> {:error, :not_found}
    end
  rescue
    _ -> {:error, :not_found}
  end

  # ------------------------------------------------------------------------------------------------ context

  @doc false
  def context(%Actor{} = actor, %{"id" => id}) do
    with {:ok, review, app} <- APISupport.readable(actor, id) do
      tenant_id = actor.tenant_id
      review_id = review.id

      drafts =
        ReviewDraft
        |> Ash.Query.filter(review_id == ^review_id)
        |> Ash.Query.sort(created_at: :desc)
        |> Ash.Query.limit(12)
        |> Ash.read!(Tenancy.opts(actor))

      explanations = Context.explanations(tenant_id, Enum.map(drafts, & &1.id))

      {:ok,
       %{
         review_id: review.id,
         translations: Enum.map(Context.translations(tenant_id, review_id), &translation/1),
         escalations: Enum.map(Context.escalations(tenant_id, review_id), &escalation/1),
         tickets: Enum.map(Context.tickets(tenant_id, review_id), &ticket/1),
         support_integrations: Enum.map(Context.support_integrations(tenant_id, app.id), &%{id: &1.id, name: &1.name}),
         issue_integrations:
           Enum.map(Context.issue_integrations(tenant_id, app.id), &%{id: &1.id, name: &1.name, provider: &1.provider}),
         issue_links: Enum.map(Context.issue_links(tenant_id, review_id), &issue_link/1),
         github_available: Context.github_available?(tenant_id, app),
         github_repositories: Context.github_repositories(tenant_id, app),
         telemetry: Enum.map(Context.telemetry(tenant_id, review_id), &telemetry/1),
         service_events: Enum.map(Context.service_events(tenant_id, app.id), &service_event/1),
         detail_requests: Enum.map(DetailRequests.for_review(tenant_id, review_id), &detail_request/1),
         draft_explanations:
           drafts
           |> Enum.filter(&Map.has_key?(explanations, &1.id))
           |> Enum.map(&%{draft_id: &1.id, version: &1.version_number, facts: explanations[&1.id]}),
         handoffs: Enum.map(Context.handoffs(tenant_id, review_id), &handoff/1),
         release_notes:
           if(review.app_version,
             do: Enum.map(ReleaseNotes.for_app(tenant_id, app.id, review.app_version), &release_note/1),
             else: []
           )
       }}
    end
  end

  defp translation(row),
    do: %{
      id: row.id,
      draft_id: row.draft_id,
      kind: row.kind,
      target_language: row.target_language,
      body: row.body,
      created_at: row.created_at
    }

  defp escalation(row),
    do: %{
      id: row.id,
      kind: row.kind,
      note: row.note,
      status: row.status,
      created_by_user_id: row.created_by_user_id,
      support_email_sent_at: row.support_email_sent_at,
      github_repo: row.github_repo,
      github_issue_number: row.github_issue_number,
      github_issue_url: row.github_issue_url,
      resolved_by_user_id: row.resolved_by_user_id,
      resolved_at: row.resolved_at,
      created_at: row.created_at
    }

  defp ticket(row),
    do: %{
      id: row.id,
      integration_id: row.integration_id,
      integration_name: integration_field(row, :name),
      external_id: row.external_id,
      external_url: row.external_url,
      state: row.state,
      last_synced_at: row.last_synced_at,
      created_at: row.created_at
    }

  defp issue_link(row),
    do: %{
      id: row.id,
      integration_id: row.integration_id,
      integration_name: integration_field(row, :name),
      provider: integration_field(row, :provider),
      external_id: row.external_id,
      external_key: row.external_key,
      external_url: row.external_url,
      state: row.state,
      created_at: row.created_at
    }

  defp service_event(row),
    do: %{
      id: row.id,
      integration_name: integration_field(row, :name),
      state: row.state,
      title: row.title,
      detail: row.detail,
      started_at: row.started_at,
      source_url: row.source_url
    }

  defp integration_field(row, field) do
    case APISupport.loaded(Map.get(row, :integration)) do
      %{} = integration -> Map.get(integration, field)
      _ -> nil
    end
  end

  defp telemetry(row) do
    signal = row.telemetry_signal

    %{
      score: row.score,
      reason: row.reason,
      signal: %{
        id: signal.id,
        kind: signal.kind,
        title: signal.title,
        app_version: signal.app_version,
        severity: signal.severity,
        event_count: signal.event_count,
        affected_users: signal.affected_users,
        first_seen_at: signal.first_seen_at,
        last_seen_at: signal.last_seen_at
      }
    }
  end

  defp detail_request(row),
    do: %{
      id: row.id,
      draft_id: row.draft_id,
      question: row.question,
      missing_field: row.missing_field,
      state: row.state,
      created_at: row.created_at
    }

  # No token or contact data: the link itself is shown only once, when it is created.
  defp handoff(row),
    do: %{
      id: row.id,
      display_code: row.display_code,
      state: row.state,
      expires_at: row.expires_at,
      created_by_user_id: row.created_by_user_id,
      created_at: row.created_at,
      submissions:
        Enum.map(
          row.submissions,
          &%{
            id: &1.id,
            details: &1.details,
            device: &1.device,
            app_version: &1.app_version,
            attachment_name: &1.attachment_name,
            attachment_content_type: &1.attachment_name && HandoffAttachments.content_type(&1.attachment_content_type),
            submitted_at: &1.submitted_at
          }
        )
    }

  defp release_note(row),
    do: %{
      source: row.source,
      platform: row.platform,
      version: row.version,
      locale: row.locale,
      notes: row.notes,
      released_at: row.released_at
    }

  # ------------------------------------------------------------------------------------------------ related

  @doc false
  def similar(%Actor{} = actor, %{"id" => id}) do
    with {:ok, review, _app} <- APISupport.readable(actor, id) do
      app_ids = if actor.app_ids == :all, do: nil, else: actor.app_ids

      {:ok,
       %{
         similar_reviews:
           actor.tenant_id
           |> MetriOwl.Intelligence.Analytics.similar_reviews(review.id, 15, app_ids)
           |> Enum.filter(&Actor.can_access_app?(actor, &1.review.app_id))
           |> Enum.map(&similar_row/1),
         published_examples:
           actor.tenant_id
           |> MetriOwl.AI.ResponseMemory.similar_published_responses(review.id, 8)
           |> Enum.map(
             &Map.take(&1, [
               :id,
               :title,
               :body,
               :rating,
               :published_response_body,
               :app_version,
               :territory,
               :similarity
             ])
           )
       }}
    end
  end

  defp similar_row(%{review: review, score: score}) do
    review
    |> Map.take([:id, :app_id, :app_version, :rating, :title, :body, :status, :territory, :published_response_body])
    |> Map.merge(%{score: score, review_date: review[:apple_created_at] || review[:created_at]})
  end

  @review_keys ~w(id rating title body status published_response_body source app_version apple_created_at created_at
                  resolution_score sentiment_score)
  @revision_keys ~w(id previous_rating new_rating previous_body new_body detected_at)

  @doc false
  def journey(%Actor{} = actor, %{"id" => id}) do
    with {:ok, review, _app} <- APISupport.readable(actor, id) do
      case MetriOwl.Insights.Advanced.reviewer_journey(actor.tenant_id, review.id) do
        nil ->
          {:error, :not_found}

        journey ->
          {:ok,
           %{
             review_id: review.id,
             reviewer_key: journey.reviewer_key,
             reviews: Enum.map(journey.reviews, &Map.take(&1, @review_keys)),
             revisions: Enum.map(journey.revisions, &Map.take(&1, @revision_keys))
           }}
      end
    end
  end

  @doc false
  def assignees(%Actor{} = actor, %{"id" => id}) do
    with {:ok, _review, app} <- APISupport.readable(actor, id) do
      {:ok,
       %{
         assignable_users:
           actor.tenant_id
           |> Collaboration.assignable_users(app.id)
           |> Enum.map(&%{id: &1.id, username: &1.username, display_name: &1.display_name, role: &1.role}),
         mention_candidates: Workspace.mention_candidates(actor.tenant_id, app.id, actor.user_id)
       }}
    end
  end

  @doc false
  def review_templates(%Actor{} = actor, %{"id" => id}) do
    with {:ok, _review, app} <- APISupport.readable(actor, id) do
      {:ok, Enum.map(Templates.for_app(actor.tenant_id, app.id), &template/1)}
    end
  end

  # ------------------------------------------------------------------------------------------------ views, inbox

  @doc false
  def views(%Actor{} = actor, _input) do
    {:ok, Enum.map(SavedViews.for_user(actor), &view/1)}
  end

  @doc false
  def view(view), do: %{id: view.id, name: view.name, query: view.query_string, created_at: Map.get(view, :created_at)}

  @doc false
  def inbox_zero(%Actor{} = actor, input) do
    limit = input["size"] || 20
    start = DateTime.utc_now() |> DateTime.to_date() |> DateTime.new!(~T[00:00:00], "Etc/UTC")
    queue = actor |> InboxZero.queue(limit) |> Enum.map(&inbox_item(actor, &1))
    stats = InboxZero.stats(actor)
    done = InboxZero.done_today(actor.tenant_id, actor.user_id, start)

    {:ok,
     %{
       queue: queue,
       stats: stats,
       done_today: done,
       progress: if(done + stats.open > 0, do: round(done / (done + stats.open) * 100), else: 100)
     }}
  end

  defp inbox_item(actor, review) do
    may_decide = InboxZero.decision_permitted?(actor, review)

    review
    |> APISupport.review(body_max: @body_max)
    |> Map.put(:you_can, %{
      decide: may_decide,
      claim:
        Access.can_edit_reviews?(actor) and review.assigned_user_id != actor.user_id and
          (is_nil(review.assigned_user_id) or (actor.role == "admin" and APISupport.takeover?(actor))),
      snooze: may_decide and is_nil(InboxZero.blocker(review, "snooze")),
      no_reply: may_decide and is_nil(InboxZero.blocker(review, "no_reply"))
    })
  end

  # ------------------------------------------------------------------------------------------------ labels, templates

  @doc false
  def labels(%Actor{} = actor, _input), do: {:ok, Enum.map(Labels.enabled(actor.tenant_id), &label/1)}

  @doc false
  def all_labels(%Actor{} = actor, _input), do: {:ok, Enum.map(Labels.list(actor), &label/1)}

  @doc false
  def label(label),
    do: %{id: label.id, name: label.name, slug: label.slug, description: label.description, enabled: label.enabled}

  @doc false
  def templates(%Actor{} = actor, _input), do: {:ok, Enum.map(Templates.list(actor), &template/1)}

  @doc false
  def template(template),
    do: %{
      id: template.id,
      app_id: template.app_id,
      name: template.name,
      kind: template.kind,
      body: template.body,
      enabled: template.enabled
    }

  # ------------------------------------------------------------------------------------------------ approvals

  @doc false
  def approvals(%Actor{} = actor, _input) do
    opts = Tenancy.opts(actor)

    drafts =
      ReviewDraft
      |> Ash.Query.filter(status == "awaiting_approval")
      |> Ash.Query.sort(approval_requested_at: :desc)
      |> Ash.read!(opts)

    review_ids = drafts |> Enum.map(& &1.review_id) |> Enum.uniq()

    reviews =
      Review
      |> Ash.Query.filter(id in ^review_ids)
      |> Ash.Query.load([:app])
      |> Ash.read!(opts)
      |> Map.new(&{&1.id, &1})

    gates = QualityGate.latest_for_drafts(actor.tenant_id, Enum.map(drafts, & &1.id))
    names = APISupport.user_names(actor)

    {:ok,
     Enum.flat_map(drafts, fn draft ->
       case reviews[draft.review_id] do
         %Review{app: %{} = app} = review ->
           [
             draft
             |> APISupport.draft(gates)
             |> Map.merge(%{
               requested_by_name: names[draft.approval_requested_by_user_id],
               review: APISupport.review(review, app_name: app.name)
             })
           ]

         _ ->
           []
       end
     end)}
  end

  # ------------------------------------------------------------------------------------------------ files

  @doc false
  def export(%Actor{} = actor, input) do
    format = if input["format"] == "json", do: "json", else: "csv"
    filters = APISupport.filters(input, "all")
    export = Export.build(actor, filters, format)

    MetriOwl.Audit.log(actor.tenant_id, "reviews.exported",
      entity_type: "review_export",
      user_id: actor.user_id,
      actor: Records.actor_label(actor),
      detail: %{format: format, count: export.count, filters: Map.drop(input, ["limit", "cursor"]), via: "api"}
    )

    {:file, export.content_type, export.filename, export.body}
  end

  @doc false
  def attachment(%Actor{} = actor, %{"id" => id, "submission_id" => submission_id}) do
    case HandoffAttachments.fetch(actor, submission_id, review_id: id) do
      {:ok, attachment} -> {:file, attachment.content_type, attachment.name, attachment.body}
      :error -> {:error, :not_found}
    end
  end
end
