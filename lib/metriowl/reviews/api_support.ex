defmodule MetriOwl.Reviews.APISupport do
  @moduledoc """
  Shared helpers of the review API operations (`MetriOwl.Reviews.APIOperations`): loading a review for reading or
  writing (an inaccessible review is `forbidden` for writes, like the earlier v1 write routes), the work rule with a
  readable reason, work-queue filters from API input, the JSON shapes of reviews, drafts and notes and the mapping of
  `MetriOwl.Reviews.Feedback` results to the return values of `MetriOwl.Public.Operation`.
  """

  alias MetriOwl.{Actor, Tenancy, UserError}
  alias MetriOwl.Reviews.{Collaboration, Records, Review, ReviewDraft, WorkQueue, Workspace}

  # ------------------------------------------------------------------------------------------------ loading

  @doc "Review and app the actor may read: `{:ok, review, app}` or `{:error, :not_found}`."
  def readable(%Actor{} = actor, review_id) do
    case Records.review_and_app(actor, review_id) do
      {:ok, review, app} -> {:ok, review, app}
      _ -> {:error, :not_found}
    end
  end

  @doc """
  Review and app for a write: missing → `:not_found`, a review of an app the actor cannot access → `forbidden`
  (the earlier v1 routes answer the same), otherwise `{:ok, review, app}`.
  """
  def writable(%Actor{} = actor, review_id) do
    case Records.get_review(actor.tenant_id, review_id) do
      %Review{} = review ->
        if Actor.can_access_app?(actor, review.app_id),
          do: readable(actor, review.id),
          else: {:error, {:forbidden, UserError.new("Kein Zugriff auf diese App.", "No access to this app.")}}

      _ ->
        {:error, :not_found}
    end
  end

  @doc "The work rule of the web workspace (`Collaboration.user_can_work_on_review?/3`) with the reason as 403."
  def ensure_work(%Actor{} = actor, review) do
    cond do
      Collaboration.user_can_work_on_review?(actor.tenant_id, actor, review) ->
        :ok

      not Actor.editor?(actor) ->
        forbidden("Mit Leserechten können keine Reviews bearbeitet werden.", "Read-only users cannot work on reviews.")

      review.status == "awaiting_approval" ->
        forbidden(
          "Dieser Review wartet auf Admin-Freigabe; bis dahin kann ihn nur ein Admin bearbeiten.",
          "This review is awaiting admin approval; until then only an admin can work on it."
        )

      is_nil(review.assigned_user_id) ->
        forbidden(
          "Dieser Review ist dir nicht zugewiesen. Übernimm ihn zuerst (POST /v1/reviews/{id}/claim).",
          "This review is not assigned to you. Claim it first (POST /v1/reviews/{id}/claim)."
        )

      true ->
        forbidden(
          "Dieser Review ist einem anderen Bearbeiter zugewiesen. Nur der zugewiesene Bearbeiter oder ein Admin kann ihn bearbeiten.",
          "This review is assigned to another editor. Only the assigned editor or an admin can work on it."
        )
    end
  end

  def forbidden(de, en), do: {:error, {:forbidden, UserError.new(de, en)}}

  @doc "The edit version sent by the client, else the current one of the review."
  def edit_version(input, review) do
    case input["editVersion"] do
      n when is_integer(n) -> n
      _ -> review.edit_version
    end
  end

  @doc "True when the actor may take over or release reviews of others (`reviews:manage`)."
  def takeover?(%Actor{} = actor), do: Actor.permitted?(actor, "reviews:manage")

  # ------------------------------------------------------------------------------------------------ filters

  @filter_props %{
    scope: %{type: "string", enum: WorkQueue.scopes(), description: "Work-queue tab"},
    q: %{type: "string", maxLength: 200, description: "Search text (also status, priority and route labels)"},
    appId: %{type: "string", maxLength: 200},
    appVersion: %{type: "string", maxLength: 200},
    rating: %{type: "integer", minimum: 1, maximum: 5},
    status: %{type: "string", maxLength: 40},
    assigneeId: %{type: "string", maxLength: 200, description: "User id or \"unassigned\""},
    labelId: %{type: "string", maxLength: 200},
    language: %{
      type: "string",
      maxLength: 20,
      description: "Language code of the review (\"de\" also matches \"de-AT\"); values in the summary's languages"
    },
    priority: %{type: "string", enum: ~w(low normal high urgent)},
    route: %{type: "string", enum: ~w(general support development)},
    sort: %{type: "string", enum: WorkQueue.sorts()},
    locale: %{type: "string", enum: ["de", "en"], description: "Language of the search aliases (default en)"}
  }

  @doc "JSON-Schema properties of the work-queue filters."
  def filter_props, do: @filter_props

  @doc "Work-queue filters (`WorkQueue.parse_params/2`) from API input; `default_scope` when none is given."
  def filters(input, default_scope) do
    %{
      "scope" => input["scope"] || default_scope,
      "q" => input["q"],
      "app" => input["appId"],
      "version" => input["appVersion"],
      "rating" => input["rating"],
      "status" => input["status"],
      "assignee" => input["assigneeId"],
      "label" => input["labelId"],
      "language" => input["language"],
      "priority" => input["priority"],
      "route" => input["route"],
      "sort" => input["sort"]
    }
    |> Map.new(fn {k, v} -> {k, if(is_nil(v), do: "", else: to_string(v))} end)
    |> WorkQueue.parse_params(input["locale"] || "en")
  end

  # ------------------------------------------------------------------------------------------------ JSON

  @doc "A review as returned by the API (snake_case keys, cleaned to camelCase by the executor)."
  def review(%Review{} = review, opts \\ []) do
    app = loaded(review.app)
    assignee = loaded(review.assigned_user)
    triage = loaded(review.triage_state)
    body = review.body || ""
    max = opts[:body_max]

    %{
      id: review.id,
      app_id: review.app_id,
      app_name: (app && app.name) || opts[:app_name],
      source: review.source,
      rating: review.rating,
      title: review.title,
      body: if(max, do: String.slice(body, 0, max), else: body),
      reviewer: review.reviewer_nickname,
      territory: review.territory,
      language: review.detected_language,
      device: review.device,
      app_version: review.app_version,
      platform: review.platform,
      status: review.status,
      review_date: review.apple_created_at || review.created_at,
      imported_at: review.created_at,
      edit_version: review.edit_version,
      assigned_user_id: review.assigned_user_id,
      assignee_name: assignee && assignee.display_name,
      assigned_at: review.assigned_at,
      snoozed_until: review.snoozed_until,
      sla_due_at: review.sla_due_at,
      sla_breached_at: review.sla_breached_at,
      priority: triage && triage.priority,
      route: triage && triage.route,
      labels: labels(review),
      spam_state: review.spam_state,
      published_response: blank(review.published_response_body),
      published_response_state: review.published_response_state
    }
  end

  defp labels(%Review{label_assignments: list}) when is_list(list) do
    list
    |> Enum.map(&loaded(&1.label))
    |> Enum.filter(&(&1 && &1.enabled))
    |> Enum.map(&%{id: &1.id, name: &1.name, slug: &1.slug})
    |> Enum.sort_by(&String.downcase(&1.name))
  end

  defp labels(_review), do: nil

  @doc "A draft with its latest quality-gate result (`gates` = `QualityGate.latest_for_drafts/2`)."
  def draft(%ReviewDraft{} = draft, gates \\ %{}) do
    %{
      id: draft.id,
      review_id: draft.review_id,
      version: draft.version_number,
      status: draft.status,
      source: draft.source,
      ai_generated: Workspace.ai_draft?(draft),
      body: draft.body,
      created_by_user_id: draft.created_by_user_id,
      created_at: draft.created_at,
      approval_requested_by_user_id: draft.approval_requested_by_user_id,
      approval_requested_at: draft.approval_requested_at,
      approved_by_user_id: draft.approved_by_user_id,
      approved_at: draft.approved_at,
      quality_gate: gate(Map.get(gates, draft.id))
    }
  end

  @doc "A quality-gate result (nil when the draft was not checked yet)."
  def gate(nil), do: nil

  def gate(result) do
    issues =
      case Map.get(result, :issues) do
        list when is_list(list) -> list
        _ -> MetriOwl.Reviews.QualityGate.decode_issues(Map.get(result, :issues_json))
      end

    %{
      id: Map.get(result, :id),
      status: Map.get(result, :status),
      issues: Enum.map(issues, &issue/1),
      checked_at: Map.get(result, :checked_at),
      overridden_at: Map.get(result, :overridden_at),
      override_reason: Map.get(result, :override_reason)
    }
  end

  defp issue(%{} = issue) do
    %{
      severity: issue[:severity] || issue["severity"],
      code: issue[:code] || issue["code"],
      message: issue[:message] || issue["message"]
    }
  end

  defp issue(other), do: %{severity: nil, code: nil, message: to_string(other)}

  @doc "Display names of the tenant's users (`%{id => name}`)."
  def user_names(%Actor{} = actor) do
    MetriOwl.Accounts.User
    |> Ash.Query.select([:id, :display_name])
    |> Ash.read!(Tenancy.system_opts(actor.tenant_id))
    |> Map.new(&{&1.id, &1.display_name})
  end

  def loaded(%Ash.NotLoaded{}), do: nil
  def loaded(value), do: value

  def blank(value) when value in [nil, ""], do: nil
  def blank(value), do: value

  # ------------------------------------------------------------------------------------------------ results

  @doc "Feedback text pair (plus detail) as one `%UserError{}`."
  def user_error({de, en}, nil), do: UserError.new(de, en)
  def user_error({de, en}, {dde, den}), do: UserError.new(de <> " " <> dde, en <> " " <> den)

  @doc "English text of a feedback pair with its detail."
  def message({_de, en}, nil), do: en
  def message({_de, en}, {_dde, den}), do: en <> " " <> den

  @doc """
  Maps a `MetriOwl.Reviews.Feedback` result: success → `{:ok, data + message}` (`{:created, …}` with
  `created: true`), errors by status (403 forbidden, 404 not_found, 409 conflict, 502 upstream_error, else 422).
  """
  def feedback(result, opts \\ [])

  def feedback({:ok, %{text: text, detail: detail, data: data}}, opts) do
    value = data |> Map.new() |> Map.merge(Map.new(opts[:extra] || %{})) |> Map.put(:message, message(text, detail))
    if opts[:created], do: {:created, value}, else: {:ok, value}
  end

  def feedback({:error, %{text: text, detail: detail, status: status}}, _opts), do: feedback_error(text, detail, status)

  def feedback({:ok, {_de, _en} = text}, opts), do: feedback({:ok, %{text: text, detail: nil, data: %{}}}, opts)
  def feedback({:error, {_de, _en} = text}, _opts), do: {:error, user_error(text, nil)}

  defp feedback_error(text, detail, status) do
    error = user_error(text, detail)

    case status do
      403 -> {:error, {:forbidden, error}}
      404 -> {:error, {:status, 404, "not_found", error}}
      409 -> {:error, {:status, 409, "conflict", error}}
      502 -> {:error, {:status, 502, "upstream_error", error}}
      _ -> {:error, error}
    end
  end
end
