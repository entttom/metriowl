defmodule ReviewRelay.Public.API do
  @moduledoc """
  Data of the public REST API (`/api/v1/*`) and the MCP tools, for an `%ReviewRelay.Actor{kind: :api_token}`.

  Reads run with the token's actor (tenant policies apply) and are additionally restricted to the apps the token
  user may access (`actor.app_ids`), exactly like `accessibleAppIds` in the Node.js routes. Notes are written after
  the same explicit checks as in the Node.js version (editor role + app access); the write itself runs as the system
  actor because `review_notes` belongs to the Reviews area.
  """

  require Ash.Query
  require Ash.Sort
  alias ReviewRelay.Actor
  alias ReviewRelay.Insights.{AppHealthScore, ExecutiveBrief, IncidentIntelligence}
  alias ReviewRelay.Intelligence.Incident
  alias ReviewRelay.Reviews.{App, Review, ReviewNote}
  alias ReviewRelay.Tenancy

  @doc "Apps the actor may access (all apps of the tenant filtered by `Actor.can_access_app?/2`)."
  def accessible_apps(%Actor{} = actor) do
    App
    |> Ash.Query.sort(name: :asc)
    |> Ash.read!(Tenancy.opts(actor))
    |> Enum.filter(&Actor.can_access_app?(actor, &1.id))
  end

  defp app_filter(query, %Actor{app_ids: :all}, _attribute), do: query

  defp app_filter(query, %Actor{app_ids: ids}, :app_id) when is_list(ids),
    do: Ash.Query.filter(query, app_id in ^ids)

  @doc """
  `GET /api/v1/reviews`. Options: `:limit` (1..200), `:before` (`"<createdAt>|<id>"` or a bare timestamp),
  `:app_id`, `:source`. Returns `%{data: [map], nextBefore: String.t() | nil}`.
  """
  def reviews_page(%Actor{} = actor, opts) do
    limit = opts[:limit]
    app_id = opts[:app_id]

    with :ok <- check_app(actor, app_id),
         {:ok, cursor} <- parse_cursor(opts[:before]) do
      rows =
        Review
        |> app_filter(actor, :app_id)
        |> then(fn q -> if app_id, do: Ash.Query.filter(q, app_id == ^app_id), else: q end)
        |> then(fn q -> if opts[:source], do: Ash.Query.filter(q, source == ^opts[:source]), else: q end)
        |> cursor_filter(cursor)
        |> Ash.Query.sort([
          {Ash.Sort.expr_sort(fragment("COALESCE(?, ?)", apple_created_at, created_at), :utc_datetime_usec), :desc},
          {:id, :desc}
        ])
        |> Ash.Query.limit(limit)
        |> Ash.read!(Tenancy.opts(actor))

      data = Enum.map(rows, &review_json/1)

      # The cursor keeps the full stored precision (createdAt is shown with milliseconds like TS; a millisecond
      # cursor would skip rows whose timestamps differ only in the microseconds).
      next =
        case List.last(rows) do
          %{id: id} = last when length(rows) == limit ->
            "#{DateTime.to_iso8601(last.apple_created_at || last.created_at)}|#{id}"

          _ ->
            nil
        end

      %{data: data, nextBefore: next}
    else
      :empty -> %{data: [], nextBefore: nil}
    end
  end

  defp check_app(_actor, nil), do: :ok
  defp check_app(%Actor{app_ids: :all}, _app_id), do: :ok
  defp check_app(%Actor{app_ids: ids}, app_id), do: if(app_id in ids, do: :ok, else: :empty)

  defp parse_cursor(nil), do: {:ok, nil}
  defp parse_cursor(""), do: {:ok, nil}

  defp parse_cursor(raw) do
    {timestamp, id} =
      case :binary.matches(raw, "|") do
        [] ->
          {raw, nil}

        matches ->
          {pos, _} = List.last(matches)
          {binary_part(raw, 0, pos), binary_part(raw, pos + 1, byte_size(raw) - pos - 1)}
      end

    case DateTime.from_iso8601(timestamp) do
      {:ok, dt, _} -> {:ok, {dt, id}}
      # TS compared the cursor as text with the stored ISO strings; an unparsable value keeps that semantics
      _ -> {:ok, {:text, timestamp, id}}
    end
  end

  defp cursor_filter(query, nil), do: query

  defp cursor_filter(query, {:text, before, nil}) do
    Ash.Query.filter(
      query,
      fragment(~s{to_char(COALESCE(?, ?), 'YYYY-MM-DD"T"HH24:MI:SS.MS"Z"')}, apple_created_at, created_at) < ^before
    )
  end

  defp cursor_filter(query, {:text, before, before_id}) do
    Ash.Query.filter(
      query,
      fragment(~s{to_char(COALESCE(?, ?), 'YYYY-MM-DD"T"HH24:MI:SS.MS"Z"')}, apple_created_at, created_at) < ^before or
        (fragment(~s{to_char(COALESCE(?, ?), 'YYYY-MM-DD"T"HH24:MI:SS.MS"Z"')}, apple_created_at, created_at) ==
           ^before and id < ^before_id)
    )
  end

  defp cursor_filter(query, {before, nil}),
    do: Ash.Query.filter(query, fragment("COALESCE(?, ?)", apple_created_at, created_at) < ^before)

  defp cursor_filter(query, {before, before_id}) do
    Ash.Query.filter(
      query,
      fragment("COALESCE(?, ?)", apple_created_at, created_at) < ^before or
        (fragment("COALESCE(?, ?)", apple_created_at, created_at) == ^before and id < ^before_id)
    )
  end

  defp review_json(review) do
    %{
      id: review.id,
      appId: review.app_id,
      source: review.source,
      externalReviewId: review.external_review_id,
      rating: review.rating,
      title: review.title,
      body: review.body,
      reviewer: review.reviewer_nickname,
      territory: review.territory,
      appVersion: review.app_version,
      platform: review.platform,
      status: review.status,
      spamState: review.spam_state,
      detectedLanguage: review.detected_language,
      createdAt: iso(review.apple_created_at || review.created_at),
      publishedResponse: review.published_response_body
    }
  end

  @doc "`GET /api/v1/analytics`: per-app aggregates ordered by app name."
  def analytics(%Actor{} = actor) do
    opts = Tenancy.opts(actor)

    for app <- accessible_apps(actor) do
      base = Ash.Query.filter(Review, app_id == ^app.id)
      count = Ash.count!(base, opts)
      low = Ash.count!(Ash.Query.filter(base, rating <= 2), opts)
      responded = Ash.count!(Ash.Query.filter(base, not is_nil(published_response_body)), opts)
      average = if count > 0, do: to_float(Ash.avg!(base, :rating, opts)), else: 0

      %{
        appId: app.id,
        appName: app.name,
        reviewCount: count,
        averageRating: average,
        lowRatingCount: low,
        respondedCount: responded,
        responseRate: if(count > 0, do: responded / count, else: 0),
        lowRatingShare: if(count > 0, do: low / count, else: 0)
      }
    end
  end

  defp to_float(nil), do: 0
  defp to_float(%Decimal{} = value), do: Decimal.to_float(value)
  defp to_float(value) when is_number(value), do: value / 1

  @doc "`GET /api/v1/incidents`: open, then monitoring, then the rest; newest update first; at most 500."
  def incidents(%Actor{} = actor) do
    Incident
    |> app_filter(actor, :app_id)
    |> Ash.Query.sort([
      {Ash.Sort.expr_sort(
         fragment("CASE ? WHEN 'open' THEN 0 WHEN 'monitoring' THEN 1 ELSE 2 END", status),
         :integer
       ), :asc},
      {:updated_at, :desc}
    ])
    |> Ash.Query.limit(500)
    |> Ash.read!(Tenancy.opts(actor))
    |> Enum.map(fn i ->
      %{
        id: i.id,
        appId: i.app_id,
        title: i.title,
        summary: i.summary,
        status: i.status,
        severity: i.severity,
        appVersion: i.app_version,
        reviewCount: i.review_count,
        knownIssueId: i.known_issue_id,
        githubIssueUrl: i.github_issue_url,
        createdAt: iso(i.created_at),
        updatedAt: iso(i.updated_at)
      }
    end)
  end

  @doc "Review by id as seen by the actor's tenant (nil when missing)."
  def get_review(%Actor{} = actor, review_id) when is_binary(review_id) and review_id != "" do
    case Ash.get(Review, review_id, Tenancy.opts(actor, not_found_error?: false)) do
      {:ok, review} -> review
      _ -> nil
    end
  end

  def get_review(_actor, _review_id), do: nil

  @doc """
  Review by id in the actor's tenant **without** the per-app read policy (nil when missing). Only for the v1 write
  routes, which then check `Actor.can_access_app?/2` themselves and answer 403 like the Node.js routes (an
  inaccessible review is "forbidden", not "not found").
  """
  def find_review(%Actor{tenant_id: tenant_id}, review_id) when is_binary(review_id) and review_id != "" do
    case Ash.get(Review, review_id, Tenancy.system_opts(tenant_id, not_found_error?: false)) do
      {:ok, review} -> review
      _ -> nil
    end
  end

  def find_review(_actor, _review_id), do: nil

  @doc "App by id without the per-app read policy (see `find_review/2`); nil when missing."
  def find_app(%Actor{tenant_id: tenant_id}, app_id) when is_binary(app_id) and app_id != "" do
    case Ash.get(App, app_id, Tenancy.system_opts(tenant_id, not_found_error?: false)) do
      {:ok, app} -> app
      _ -> nil
    end
  end

  def find_app(_actor, _app_id), do: nil

  @doc "App by id (nil when missing)."
  def get_app(%Actor{} = actor, app_id) do
    case Ash.get(App, app_id, Tenancy.opts(actor, not_found_error?: false)) do
      {:ok, app} -> app
      _ -> nil
    end
  end

  @doc """
  Adds an internal note to a review the caller already checked (editor + app access) and writes
  `review.note_added` with `actor_label` (`api:<tokenId>` or `mcp:<tokenId>`). Returns the note.
  """
  def add_note!(%Actor{} = actor, %Review{} = review, body, actor_label) do
    note =
      ReviewNote
      |> Ash.Changeset.for_create(:create, %{review_id: review.id, user_id: actor.user_id, body: body})
      |> Ash.create!(Tenancy.system_opts(actor.tenant_id))

    ReviewRelay.Audit.log(actor.tenant_id, "review.note_added",
      entity_type: "review",
      entity_id: review.id,
      user_id: actor.user_id,
      actor: actor_label,
      detail: %{noteId: note.id}
    )

    note
  end

  # ------------------------------------------------------------------------------------------------- MCP queries

  @doc "MCP `apps_health`: health scores of accessible apps, lowest score first."
  def apps_health(%Actor{} = actor, apps) do
    names = Map.new(apps, &{&1.id, &1.name})
    ids = Map.keys(names)

    if ids == [] do
      []
    else
      AppHealthScore
      |> Ash.Query.filter(app_id in ^ids)
      |> Ash.Query.sort(score: :asc)
      |> Ash.read!(Tenancy.opts(actor))
      |> Enum.map(fn h ->
        %{
          app_id: h.app_id,
          name: names[h.app_id],
          score: h.score,
          components_json: h.components_json,
          updated_at: iso(h.updated_at)
        }
      end)
    end
  end

  @doc "MCP `incidents_list`: unresolved incidents of accessible apps with incident intelligence."
  def active_incidents(%Actor{} = actor, apps) do
    names = Map.new(apps, &{&1.id, &1.name})
    ids = Map.keys(names)
    opts = Tenancy.opts(actor)

    if ids == [] do
      []
    else
      incidents =
        Incident
        |> Ash.Query.filter(status != "resolved" and app_id in ^ids)
        |> Ash.Query.sort(severity: :desc, review_count: :desc)
        |> Ash.Query.limit(500)
        |> Ash.read!(opts)

      incident_ids = Enum.map(incidents, & &1.id)

      intel =
        IncidentIntelligence
        |> Ash.Query.filter(incident_id in ^incident_ids)
        |> Ash.read!(opts)
        |> Map.new(&{&1.incident_id, &1})

      Enum.map(incidents, fn i ->
        x = intel[i.id]

        %{
          id: i.id,
          app_id: i.app_id,
          app_name: names[i.app_id],
          title: i.title,
          summary: i.summary,
          status: i.status,
          severity: i.severity,
          review_count: i.review_count,
          confidence_score: x && x.confidence_score,
          root_cause_hypothesis: x && x.root_cause_hypothesis
        }
      end)
    end
  end

  @doc "MCP `executive_briefs`: newest 50 briefs of accessible apps."
  def executive_briefs(%Actor{} = actor, apps) do
    names = Map.new(apps, &{&1.id, &1.name})
    ids = Map.keys(names)

    if ids == [] do
      []
    else
      ExecutiveBrief
      |> Ash.Query.filter(app_id in ^ids)
      |> Ash.Query.sort(brief_date: :desc)
      |> Ash.Query.limit(50)
      |> Ash.read!(Tenancy.opts(actor))
      |> Enum.map(fn b ->
        %{
          id: b.id,
          app_id: b.app_id,
          brief_date: b.brief_date,
          body_json: b.body_json,
          created_at: iso(b.created_at),
          app_name: names[b.app_id]
        }
      end)
    end
  end

  @doc "ISO 8601 with milliseconds like the stored TS strings (`2026-01-01T00:00:00.000Z`); nil stays nil."
  def iso(nil), do: nil
  # TS stores ISO strings with milliseconds ("2026-01-01T00:00:00.000Z"); the API answers in the same shape.
  def iso(%DateTime{microsecond: {us, _}} = dt), do: DateTime.to_iso8601(%{dt | microsecond: {div(us, 1000) * 1000, 3}})
  def iso(other), do: to_string(other)
end
