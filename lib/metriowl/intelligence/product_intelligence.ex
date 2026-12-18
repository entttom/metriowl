defmodule MetriOwl.Intelligence.ProductIntelligence do
  @moduledoc """
  Known issues, incident detection and GitHub issue create/sync (port of `src/lib/product-intelligence.ts`).

  Functions take the tenant id and an `actor`: a `%MetriOwl.Actor{}` for web calls (Ash policies apply, audit names the
  user) or a label such as `"worker"` for background work (system actor).
  """

  import Ecto.Query
  require Ash.Query
  require MetriOwl.Intelligence.Util

  alias MetriOwl.Intelligence.{Apps, GitHub, Incident, KnownIssue, Util}
  alias MetriOwl.UserError

  @known_statuses ~w(investigating in_progress fixed)
  @public_text_max 2000
  @incident_statuses ~w(open monitoring resolved)

  @doc "Max. incidents and max. known issues whose GitHub state is checked per worker cycle (oldest sync first)."
  def github_state_sync_per_run, do: 50

  # ---------------------------------------------------------------------------------------------------------------
  # Lists
  # ---------------------------------------------------------------------------------------------------------------

  @doc "Known issues (investigating, in progress, fixed; newest first), filtered by the actor's app access."
  def list_known_issues(tenant_id, actor \\ nil) do
    KnownIssue
    |> Ash.Query.sort(updated_at: :desc)
    |> Ash.read!(Util.ash_opts(tenant_id, actor))
    |> Enum.sort_by(&known_rank(&1.status))
  end

  @doc "Incidents (open, monitoring, resolved; newest first), filtered by the actor's app access."
  def list_incidents(tenant_id, actor \\ nil) do
    Incident
    |> Ash.Query.sort(updated_at: :desc)
    |> Ash.read!(Util.ash_opts(tenant_id, actor))
    |> Enum.sort_by(&incident_rank(&1.status))
  end

  defp known_rank("investigating"), do: 0
  defp known_rank("in_progress"), do: 1
  defp known_rank(_), do: 2
  defp incident_rank("open"), do: 0
  defp incident_rank("monitoring"), do: 1
  defp incident_rank(_), do: 2

  @doc "Incident by id if visible to the actor."
  def get_incident(tenant_id, id, actor \\ nil), do: get(Incident, tenant_id, id, actor, :incident)

  @doc "Known issue by id if visible to the actor."
  def get_known_issue(tenant_id, id, actor \\ nil), do: get(KnownIssue, tenant_id, id, actor, :known_issue)

  defp get(resource, tenant_id, id, actor, kind) when is_binary(id) and id != "" do
    case Ash.get(resource, id, Util.ash_opts(tenant_id, actor) ++ [not_found_error?: false]) do
      {:ok, %{} = row} -> {:ok, row}
      _ -> {:error, not_found(kind)}
    end
  end

  defp get(_resource, _tenant_id, _id, _actor, kind), do: {:error, not_found(kind)}

  defp not_found(:incident), do: UserError.new("Incident nicht gefunden.", "Incident not found.")
  defp not_found(:known_issue), do: UserError.new("Known Issue nicht gefunden.", "Known issue not found.")

  @doc """
  Most recent review revisions (rating/text edits by customers) of the given apps (`nil` = all). Apps are filtered in
  SQL before the limit so restricted users still get full lists.
  """
  def recent_review_revisions(tenant_id, limit \\ 25, app_ids \\ nil)
  def recent_review_revisions(_tenant_id, _limit, []), do: []

  def recent_review_revisions(tenant_id, limit, app_ids) do
    limit = limit |> trunc() |> max(1) |> min(100)

    query =
      from rr in "review_revisions",
        join: r in "reviews",
        on: r.id == rr.review_id,
        join: a in "apps",
        on: a.id == r.app_id,
        order_by: [desc: rr.detected_at],
        limit: ^limit,
        select: %{
          id: rr.id,
          review_id: rr.review_id,
          app_id: r.app_id,
          app_name: a.name,
          previous_rating: rr.previous_rating,
          new_rating: rr.new_rating,
          previous_title: rr.previous_title,
          new_title: rr.new_title,
          previous_body: rr.previous_body,
          new_body: rr.new_body,
          changed_fields: rr.changed_fields,
          detected_at: rr.detected_at
        }

    query = if app_ids, do: where(query, [_rr, r], r.app_id in ^app_ids), else: query
    Util.all(tenant_id, query)
  end

  # ---------------------------------------------------------------------------------------------------------------
  # Known issues
  # ---------------------------------------------------------------------------------------------------------------

  @doc "Known-issue register as authoritative prompt context for AI drafts (\"\" when there is none)."
  def known_issue_context(tenant_id, app_id, app_version \\ nil) do
    issues =
      tenant_id
      |> list_known_issues()
      |> Enum.filter(fn issue ->
        cond do
          issue.app_id != app_id -> false
          issue.status != "fixed" -> true
          blank?(issue.affected_versions) or blank?(app_version) -> true
          true -> String.contains?(String.downcase(issue.affected_versions), String.downcase(app_version))
        end
      end)
      |> Enum.take(12)

    if issues == [] do
      ""
    else
      rows =
        Enum.map(issues, fn issue ->
          [
            "- #{issue.title}",
            "status=#{issue.status}",
            "severity=#{issue.severity}",
            present(issue.affected_versions, "affected versions="),
            present(issue.fixed_version, "fixed in="),
            present(issue.description, "facts="),
            present(issue.response_guidance, "response guidance=")
          ]
          |> Enum.reject(&(&1 == ""))
          |> Enum.join("; ")
        end)

      "MetriOwl known-issue register (authoritative factual context; do not infer anything beyond these entries):\n" <>
        Enum.join(rows, "\n")
    end
  end

  defp blank?(value), do: value in [nil, ""]
  defp present(value, prefix), do: if(blank?(value), do: "", else: prefix <> value)

  @doc """
  Creates a known issue. `attrs`: `app_id`, `title`, `description`, `status`, `severity`, `affected_versions`,
  `fixed_version`, `response_guidance`, `public_text`, `resolved_text`. Returns `{:ok, id}`.
  """
  def create_known_issue(tenant_id, attrs, actor) do
    with {:ok, app} <- Apps.fetch(tenant_id, attrs[:app_id], actor),
         {:ok, title} <- required_title(attrs[:title]) do
      status = if attrs[:status] in ["fixed", "in_progress"], do: attrs[:status], else: "investigating"
      severity = normalize_severity(attrs[:severity])
      now = Util.now()

      result =
        KnownIssue
        |> Ash.Changeset.for_create(:create, %{
          app_id: app.id,
          title: title,
          description: Util.clean(attrs[:description]),
          status: status,
          severity: severity,
          affected_versions: Util.clean(attrs[:affected_versions]),
          fixed_version: Util.clean(attrs[:fixed_version]),
          response_guidance: Util.clean(attrs[:response_guidance]),
          public_text: Util.clean(attrs[:public_text], @public_text_max),
          resolved_text: Util.clean(attrs[:resolved_text], @public_text_max),
          resolved_at: if(status == "fixed", do: now)
        })
        |> Ash.create(Util.ash_opts(tenant_id, actor))

      with {:ok, issue} <- result do
        Util.audit(tenant_id, "known_issue.created",
          entity_type: "known_issue",
          entity_id: issue.id,
          actor: actor,
          detail: %{appId: app.id, status: status, severity: severity}
        )

        {:ok, issue.id}
      end
    end
  end

  defp required_title(title) do
    case Util.clean(title) do
      nil -> {:error, UserError.new("Titel des Known Issue fehlt.", "Known issue title is missing.")}
      value -> {:ok, value}
    end
  end

  defp normalize_severity(value) when value in ["critical", "info"], do: value
  defp normalize_severity(_), do: "warning"

  @doc """
  Updates a known issue. Keys missing from `attrs` keep their value (`undefined` in the Node.js version); present
  keys are cleaned (blank → nil). The title falls back to the stored title when blank.
  """
  def update_known_issue(tenant_id, id, attrs, actor) do
    with {:ok, existing} <- get_known_issue(tenant_id, id, actor) do
      status = if attrs[:status] in @known_statuses, do: attrs[:status], else: existing.status
      now = Util.now()
      keep = fn key -> if Map.has_key?(attrs, key), do: Util.clean(attrs[key]), else: Map.get(existing, key) end

      changes = %{
        title: Util.clean(attrs[:title]) || existing.title,
        description: keep.(:description),
        status: status,
        severity: if(Util.clean(attrs[:severity]), do: normalize_severity(attrs[:severity]), else: existing.severity),
        affected_versions: keep.(:affected_versions),
        fixed_version: keep.(:fixed_version),
        response_guidance: keep.(:response_guidance),
        public_text:
          if(Map.has_key?(attrs, :public_text),
            do: Util.clean(attrs[:public_text], @public_text_max),
            else: existing.public_text
          ),
        resolved_text:
          if(Map.has_key?(attrs, :resolved_text),
            do: Util.clean(attrs[:resolved_text], @public_text_max),
            else: existing.resolved_text
          ),
        resolved_at: if(status == "fixed", do: existing.resolved_at || now)
      }

      with {:ok, _} <-
             existing |> Ash.Changeset.for_update(:update, changes) |> Ash.update(Util.ash_opts(tenant_id, actor)) do
        Util.audit(tenant_id, "known_issue.updated",
          entity_type: "known_issue",
          entity_id: existing.id,
          actor: actor,
          detail: %{status: status}
        )

        if status == "fixed" and existing.status != "fixed", do: broadcast_resolved(tenant_id, existing)
        :ok
      end
    end
  end

  @doc """
  The texts of a known issue meant for the users of the app (interface for the support area): `{:ok, %{id, app_id,
  title, status, fixed_version, public_text, resolved_text}}` or `{:error, UserError}`. `public_text` is sent to a
  conversation that is linked with the issue, `resolved_text` to every linked conversation when the issue is fixed;
  both are nil when nobody wrote them (the caller then falls back to `title`). Internal fields (`description`,
  `response_guidance`, GitHub data) are never part of the result. `actor` as for `get_known_issue/3`: nil = system
  work, a user or token actor only sees issues of apps they can access.
  """
  def known_issue_public_text(tenant_id, id, actor \\ nil) do
    with {:ok, issue} <- get_known_issue(tenant_id, id, actor) do
      {:ok,
       %{
         id: issue.id,
         app_id: issue.app_id,
         title: issue.title,
         status: issue.status,
         fixed_version: issue.fixed_version,
         public_text: issue.public_text,
         resolved_text: issue.resolved_text
       }}
    end
  end

  @doc """
  PubSub topic of the "known issue is fixed" event of a tenant. Subscribers receive
  `{:known_issue_resolved, %{tenant_id, known_issue_id, app_id}}` after the issue was saved as `fixed` (manual change
  or GitHub issue closed), once per transition into `fixed`. The support area subscribes to tell the linked
  conversations.
  """
  def resolved_topic(tenant_id), do: "known_issues:resolved:" <> tenant_id

  @doc "Subscribes the calling process to `resolved_topic/1`."
  def subscribe_resolved(tenant_id), do: Phoenix.PubSub.subscribe(MetriOwl.PubSub, resolved_topic(tenant_id))

  defp broadcast_resolved(tenant_id, issue) do
    Phoenix.PubSub.broadcast(
      MetriOwl.PubSub,
      resolved_topic(tenant_id),
      {:known_issue_resolved, %{tenant_id: tenant_id, known_issue_id: issue.id, app_id: issue.app_id}}
    )
  end

  # ---------------------------------------------------------------------------------------------------------------
  # Incidents
  # ---------------------------------------------------------------------------------------------------------------

  @doc """
  Sets the incident status (a manual decision when the actor is a user; adaptive governance respects it because the
  audit entry `incident.status_changed` carries a non-system actor).
  """
  def set_incident_status(tenant_id, id, status, actor) when status in @incident_statuses do
    with {:ok, incident} <- get_incident(tenant_id, id, actor) do
      resolved_at = if status == "resolved", do: incident.resolved_at || Util.now()

      with {:ok, _} <-
             incident
             |> Ash.Changeset.for_update(:update, %{status: status, resolved_at: resolved_at})
             |> Ash.update(Util.ash_opts(tenant_id, actor)) do
        Util.audit(tenant_id, "incident.status_changed",
          entity_type: "incident",
          entity_id: id,
          actor: actor,
          detail: %{from: incident.status, to: status}
        )

        :ok
      end
    end
  end

  @doc "Promotes an incident to a known issue (idempotent). Returns `{:ok, known_issue_id}`."
  def promote_incident(tenant_id, id, actor) do
    with {:ok, incident} <- get_incident(tenant_id, id, actor) do
      if incident.known_issue_id do
        {:ok, incident.known_issue_id}
      else
        do_promote(tenant_id, incident, actor)
      end
    end
  end

  defp do_promote(tenant_id, incident, actor) do
    with {:ok, known_issue_id} <-
           create_known_issue(
             tenant_id,
             %{
               app_id: incident.app_id,
               title: incident.title,
               description: incident.summary,
               status: "investigating",
               severity: incident.severity,
               affected_versions: incident.app_version,
               response_guidance:
                 "Acknowledge the reported problem without promising a release date. Use the Known Issue status and fixed version only when present."
             },
             actor
           ) do
      opts = Util.ash_opts(tenant_id, actor)

      if incident.github_issue_number do
        {:ok, issue} = get_known_issue(tenant_id, known_issue_id)

        issue
        |> Ash.Changeset.for_update(:update, %{
          github_issue_number: incident.github_issue_number,
          github_issue_url: incident.github_issue_url,
          github_state: incident.github_state,
          github_synced_at: incident.github_synced_at
        })
        |> Ash.update!(opts)
      end

      incident
      |> Ash.Changeset.for_update(:update, %{known_issue_id: known_issue_id, status: "monitoring"})
      |> Ash.update!(opts)

      Util.audit(tenant_id, "incident.promoted_to_known_issue",
        entity_type: "incident",
        entity_id: incident.id,
        actor: actor,
        detail: %{knownIssueId: known_issue_id}
      )

      {:ok, known_issue_id}
    end
  end

  @doc """
  Detects incidents: negative reviews (≤3★, last 7 days) with an enabled label other than praise/other, grouped by
  app, label and version; a group of ≥3 opens or updates an incident (critical if ≥5 reviews or average ≤1.8).
  Reviews that already back a resolved incident with the same key never re-open it.
  """
  def detect_incidents(tenant_id) do
    cutoff = Util.from_now(-7 * 86_400)

    rows =
      Util.all(
        tenant_id,
        from(r in "reviews",
          join: a in "review_label_assignments",
          on: a.review_id == r.id,
          join: l in "review_labels",
          on: l.id == a.label_id,
          where:
            r.rating <= 3 and l.enabled == true and l.slug not in ["praise", "other"] and
              Util.effective_at(r) >= type(^cutoff, :utc_datetime_usec),
          select: %{
            review_id: r.id,
            app_id: r.app_id,
            app_version: r.app_version,
            rating: r.rating,
            label_id: l.id,
            label_name: l.name
          }
        )
      )

    rows
    |> Enum.group_by(fn row -> "#{row.app_id}:#{row.label_id}:#{blank_to_nil(row.app_version) || "unmapped"}" end)
    |> Enum.reduce(%{created: 0, updated: 0}, fn {key, group}, acc ->
      case upsert_incident(tenant_id, key, group) do
        :created -> %{acc | created: acc.created + 1}
        :updated -> %{acc | updated: acc.updated + 1}
        :skipped -> acc
      end
    end)
  end

  defp blank_to_nil(value) when value in [nil, ""], do: nil
  defp blank_to_nil(value), do: value

  defp upsert_incident(tenant_id, key, [first | _] = candidates) do
    resolved =
      tenant_id
      |> Util.all(
        from(x in "incident_reviews",
          join: i in "incidents",
          on: i.id == x.incident_id,
          where: i.app_id == ^first.app_id and i.incident_key == ^key and i.status == "resolved",
          select: x.review_id
        )
      )
      |> MapSet.new()

    group = Enum.reject(candidates, &MapSet.member?(resolved, &1.review_id))
    count = length(group)

    if count < 3 do
      :skipped
    else
      version = blank_to_nil(first.app_version)
      average = Enum.sum(Enum.map(group, & &1.rating)) / count
      severity = if count >= 5 or average <= 1.8, do: "critical", else: "warning"
      title = first.label_name <> if(version, do: " · Version #{version}", else: "")

      summary =
        "#{count} negative Reviews in den letzten 7 Tagen · Ø #{Util.de_decimal(average, 2)} Sterne" <>
          if(version, do: " · Version #{version}", else: " · Version noch nicht zugeordnet") <> "."

      attrs = %{
        title: title,
        summary: summary,
        severity: severity,
        app_version: version,
        label_id: first.label_id,
        review_count: count
      }

      opts = Util.system(tenant_id)

      existing =
        Incident
        |> Ash.Query.filter(app_id == ^first.app_id and incident_key == ^key and status != "resolved")
        |> Ash.Query.limit(1)
        |> Ash.read_one!(opts)

      {incident_id, outcome} =
        if existing do
          existing |> Ash.Changeset.for_update(:update, attrs) |> Ash.update!(opts)
          {existing.id, :updated}
        else
          incident =
            Incident
            |> Ash.Changeset.for_create(
              :create,
              Map.merge(attrs, %{app_id: first.app_id, incident_key: key, status: "open"})
            )
            |> Ash.create!(opts)

          Util.audit(tenant_id, "incident.detected",
            entity_type: "incident",
            entity_id: incident.id,
            actor: "worker",
            detail: %{appId: first.app_id, labelId: first.label_id, version: version, count: count, average: average}
          )

          {incident.id, :created}
        end

      now = Util.now()

      Util.insert_ignore(
        tenant_id,
        "incident_reviews",
        Enum.map(group, &%{id: Util.uuid(), incident_id: incident_id, review_id: &1.review_id, created_at: now})
      )

      outcome
    end
  end

  # ---------------------------------------------------------------------------------------------------------------
  # GitHub
  # ---------------------------------------------------------------------------------------------------------------

  @doc """
  Creates (once) a GitHub issue for an incident or known issue in `repository` (one of the app's repositories; nil
  means the app's default). Returns `{:ok, %{number, html_url, repo}}`.
  """
  def create_github_issue(tenant_id, type, id, actor, repository \\ nil) when type in [:incident, :known_issue] do
    with {:ok, entity} <- get(resource(type), tenant_id, id, actor, type) do
      if entity.github_issue_number do
        {:ok, %{number: entity.github_issue_number, html_url: entity.github_issue_url, repo: entity.github_repo}}
      else
        do_create_github_issue(tenant_id, type, entity, actor, repository)
      end
    end
  end

  defp resource(:incident), do: Incident
  defp resource(:known_issue), do: KnownIssue

  defp do_create_github_issue(tenant_id, type, entity, actor, repository) do
    with {:ok, app} <- Apps.fetch(tenant_id, entity.app_id),
         {:ok, repo} <- GitHub.target(tenant_id, app, repository),
         {:ok, %{"number" => number, "html_url" => url} = result} <-
           GitHub.request(tenant_id, app, repo, :post, "/issues", issue_payload(tenant_id, type, entity, app)) do
      entity
      |> Ash.Changeset.for_update(:update, %{
        github_repo: repo,
        github_issue_number: number,
        github_issue_url: url,
        github_state: result["state"] || "open",
        github_synced_at: Util.now()
      })
      |> Ash.update!(Util.ash_opts(tenant_id, actor))

      Util.audit(tenant_id, "#{type}.github_issue_created",
        entity_type: to_string(type),
        entity_id: entity.id,
        actor: actor,
        detail: %{issueNumber: number, url: url, repo: repo}
      )

      {:ok, %{number: number, html_url: url, repo: repo}}
    else
      {:ok, _} -> {:error, UserError.new("GitHub-Antwort unvollständig.", "Incomplete GitHub response.")}
      error -> error
    end
  end

  defp issue_payload(tenant_id, type, entity, app) do
    label = if type == :incident, do: "Incident", else: "Known Issue"

    %{
      title: String.slice("[MetriOwl #{label}] #{entity.title}", 0, 220),
      body: issue_body(tenant_id, type, entity, app)
    }
  end

  defp issue_body(tenant_id, :incident, incident, app) do
    reviews =
      Util.all(
        tenant_id,
        from(ir in "incident_reviews",
          join: r in "reviews",
          on: r.id == ir.review_id,
          where: ir.incident_id == ^incident.id,
          order_by: [desc: Util.effective_at(r)],
          limit: 20,
          select: %{rating: r.rating, title: r.title, body: r.body, territory: r.territory}
        )
      )

    [
      "App: #{app.name}",
      if(incident.app_version, do: "Version: #{incident.app_version}", else: ""),
      "Severity: #{incident.severity}",
      incident.summary || "",
      "",
      "Representative reviews:"
      | Enum.map(reviews, &review_line/1)
    ]
    |> Enum.reject(&(&1 == ""))
    |> Enum.join("\n")
  end

  defp issue_body(_tenant_id, :known_issue, issue, app) do
    [
      "App: #{app.name}",
      "Status: #{issue.status}",
      "Severity: #{issue.severity}",
      present(issue.affected_versions, "Affected versions: "),
      present(issue.fixed_version, "Fixed version: "),
      issue.description || "",
      present(issue.response_guidance, "Response guidance:\n")
    ]
    |> Enum.reject(&(&1 == ""))
    |> Enum.join("\n\n")
  end

  @doc false
  def review_line(review) do
    territory = if review.territory, do: " [#{review.territory}]", else: ""
    text = Enum.find([review.title, review.body], &(not blank?(&1))) || "(no text)"
    "- #{review.rating}★#{territory} #{text}"
  end

  @doc """
  Polls the GitHub state of linked incidents and known issues (oldest sync first, capped per run). Active entities
  every 5 minutes, closed issues of resolved/fixed entities every 6 hours and not at all 30 days after resolution.
  Only GitHub state transitions change the MetriOwl status. A failed check (deleted issue, expired token, missing
  app) counts as a check for the cadence, so failing rows neither fill every run's cap nor hit GitHub every minute.
  Returns `%{checked, changed, failed}`.
  """
  def sync_github_states(tenant_id) do
    Enum.reduce([:incident, :known_issue], %{checked: 0, changed: 0, failed: 0}, fn type, acc ->
      tenant_id
      |> due_github_rows(type)
      |> Enum.reduce(acc, fn entity, acc -> sync_one(tenant_id, type, entity, acc) end)
    end)
  end

  defp due_github_rows(tenant_id, type) do
    terminal_status = if type == :incident, do: "resolved", else: "fixed"
    stale_before = Util.from_now(-30 * 86_400)
    terminal_before = Util.from_now(-6 * 3600)
    active_before = Util.from_now(-5 * 60)

    resource(type)
    |> Ash.Query.filter(not is_nil(github_issue_number))
    |> Ash.Query.filter(
      not (github_state == "closed" and status == ^terminal_status and not is_nil(resolved_at) and
             resolved_at < ^stale_before)
    )
    |> Ash.Query.filter(
      is_nil(github_synced_at) or github_synced_at <= ^terminal_before or
        (github_synced_at <= ^active_before and
           (is_nil(github_state) or github_state != "closed" or status != ^terminal_status))
    )
    |> Ash.Query.sort(github_synced_at: :asc_nils_first)
    |> Ash.Query.limit(github_state_sync_per_run())
    |> Ash.read!(Util.system(tenant_id))
  end

  defp sync_one(tenant_id, type, entity, acc) do
    with app when not is_nil(app) <- Apps.get(tenant_id, entity.app_id),
         {:ok, repo} <- GitHub.stored_target(tenant_id, app, entity),
         {:ok, %{"state" => state} = issue} when state in ["open", "closed"] <-
           GitHub.request(tenant_id, app, repo, :get, "/issues/#{entity.github_issue_number}") do
      old_state = entity.github_state
      next_status = next_status(type, entity, state, old_state)
      now = Util.now()
      fixed? = next_status in ["resolved", "fixed"]

      entity
      |> Ash.Changeset.for_update(:update, %{
        github_repo: repo,
        github_state: state,
        github_issue_url: issue["html_url"] || entity.github_issue_url,
        github_synced_at: now,
        status: next_status,
        resolved_at: if(fixed?, do: entity.resolved_at || now)
      })
      |> Ash.update!(Util.system(tenant_id))

      acc = %{acc | checked: acc.checked + 1}

      if type == :known_issue and next_status == "fixed" and entity.status != "fixed",
        do: broadcast_resolved(tenant_id, entity)

      if old_state && old_state != state do
        notify_state_change(tenant_id, type, entity, state)

        Util.audit(tenant_id, "#{type}.github_state_changed",
          entity_type: to_string(type),
          entity_id: entity.id,
          actor: "worker",
          detail: %{from: old_state, to: state, issueNumber: entity.github_issue_number}
        )

        %{acc | changed: acc.changed + 1}
      else
        acc
      end
    else
      nil ->
        mark_github_checked(tenant_id, type, entity)
        acc

      _ ->
        mark_github_checked(tenant_id, type, entity)
        %{acc | failed: acc.failed + 1}
    end
  end

  # Only the sync cursor moves; status, state and `updated_at` stay as they are.
  defp mark_github_checked(tenant_id, type, entity) do
    table = if type == :incident, do: "incidents", else: "known_issues"
    Util.update_all(tenant_id, from(x in table, where: x.id == ^entity.id), github_synced_at: Util.now())
  end

  defp next_status(:incident, incident, state, old_state) do
    cond do
      state == "closed" and old_state != "closed" -> "resolved"
      state == "open" and old_state == "closed" and incident.status == "resolved" -> "monitoring"
      true -> incident.status
    end
  end

  defp next_status(:known_issue, issue, state, old_state) do
    cond do
      state == "closed" and old_state != "closed" -> "fixed"
      state == "open" and old_state == "closed" and issue.status == "fixed" -> "investigating"
      true -> issue.status
    end
  end

  defp notify_state_change(tenant_id, type, entity, state) do
    review_id =
      if type == :incident do
        Util.one(
          tenant_id,
          from(x in "incident_reviews",
            where: x.incident_id == ^entity.id,
            order_by: [desc: x.created_at],
            limit: 1,
            select: x.review_id
          )
        )
      end

    {title, body} =
      if state == "closed" do
        {"GitHub geschlossen: #{entity.title}",
         "Das verknüpfte GitHub-Issue wurde geschlossen. Prüfe betroffene Reviews und aktualisiere bei Bedarf die öffentliche Antwort."}
      else
        {"GitHub wieder geöffnet: #{entity.title}", "Das verknüpfte GitHub-Issue wurde wieder geöffnet."}
      end

    for user_id <- admin_user_ids(tenant_id) do
      MetriOwl.Notifications.Core.notify_user(tenant_id, user_id, "escalation",
        title: title,
        body: body,
        review_id: review_id,
        app_id: entity.app_id
      )
    end

    :ok
  end

  @doc "Enabled admins of the tenant (they see every app)."
  def admin_user_ids(tenant_id) do
    MetriOwl.Accounts.User
    |> Ash.Query.filter(role == "admin" and enabled == true)
    |> Ash.Query.select([:id])
    |> Ash.read!(Util.system(tenant_id))
    |> Enum.map(& &1.id)
  end

  # ---------------------------------------------------------------------------------------------------------------
  # Release health
  # ---------------------------------------------------------------------------------------------------------------

  @doc """
  Release health per (app, version, platform) of the given apps (`nil` = all), aggregated in SQL, each version
  compared with the previous version of the same platform. Signal critical when ≥3 reviews and the average dropped
  ≥0.75 or the 1–2★ share rose ≥25 pp; warning at 0.4 / 15 pp.
  """
  def release_health(tenant_id, app_ids \\ nil)
  def release_health(_tenant_id, []), do: []

  def release_health(tenant_id, app_ids) do
    query =
      from r in "reviews",
        where: not is_nil(r.app_version) and r.app_version != "",
        group_by: [r.app_id, r.app_version, fragment("COALESCE(?, '')", r.platform)],
        select: %{
          app_id: r.app_id,
          version: r.app_version,
          platform: max(r.platform),
          count: count(),
          average: type(avg(r.rating), :float),
          low: sum(fragment("CASE WHEN ? <= 2 THEN 1 ELSE 0 END", r.rating)),
          first: min(Util.effective_at(r)),
          last: max(Util.effective_at(r))
        }

    query = if app_ids, do: where(query, [r], r.app_id in ^app_ids), else: query

    tenant_id
    |> Util.all(query)
    |> Enum.map(fn row ->
      %{row | platform: blank_to_nil(row.platform)}
      |> Map.put(:low_share, to_int(row.low) / row.count)
      |> Map.put(:average, to_float(row.average))
    end)
    |> Enum.group_by(& &1.app_id)
    |> Enum.flat_map(fn {_app, list} -> health_rows(Enum.sort_by(list, & &1.first, {:desc, NaiveDateTime})) end)
    |> Enum.sort_by(& &1.first_seen_at, {:desc, NaiveDateTime})
  end

  defp health_rows([]), do: []

  defp health_rows([current | older]) do
    previous = Enum.find(older, &(&1.platform == current.platform))
    average_delta = if previous, do: current.average - previous.average
    low_delta = if previous, do: current.low_share - previous.low_share

    signal =
      cond do
        current.count >= 3 and ((average_delta && average_delta <= -0.75) || (low_delta && low_delta >= 0.25)) ->
          "critical"

        current.count >= 3 and ((average_delta && average_delta <= -0.4) || (low_delta && low_delta >= 0.15)) ->
          "warning"

        true ->
          "stable"
      end

    row = %{
      app_id: current.app_id,
      version: current.version,
      platform: current.platform,
      count: current.count,
      average_rating: current.average,
      low_rating_share: current.low_share,
      first_seen_at: current.first,
      last_seen_at: current.last,
      previous_version: previous && previous.version,
      average_delta: average_delta,
      low_rating_share_delta: low_delta,
      signal: signal
    }

    [row | health_rows(older)]
  end

  defp to_int(nil), do: 0
  defp to_int(%Decimal{} = d), do: Decimal.to_integer(d)
  defp to_int(n) when is_integer(n), do: n
  defp to_int(n), do: trunc(n)

  defp to_float(nil), do: 0.0
  defp to_float(%Decimal{} = d), do: Decimal.to_float(d)
  defp to_float(n), do: n * 1.0
end
