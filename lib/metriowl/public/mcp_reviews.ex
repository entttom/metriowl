defmodule MetriOwl.Public.MCPReviews do
  @moduledoc """
  Review tools of the MCP endpoint (`MetriOwl.Public.MCP`): list and filter reviews, read one review with its
  drafts and the app's response rules, list the apps with their GitHub repository and issue integrations, and write
  a response.

  Responding follows the rules of the web workspace (`MetriOwl.Reviews.Workspace.save_manual_draft/4` and
  `MetriOwl.Reviews.Publishing.publish_draft/5`): viewers cannot respond; admins and editors save a draft and,
  when asked, publish it. Admins publish at once; for editors the approval policies decide whether the response goes
  out or waits for an admin's approval (`awaiting_approval`). The quality gate runs before publishing: a warning
  needs `acknowledgeWarning`, a block an admin with `overrideReason`. Assignment rules apply as in the web UI; an
  editor claims an open review by responding to it.

  Functions return values for the tool result or raise `MetriOwl.Public.MCP.ToolError` with an English message
  the calling model can read.
  """

  require Ash.Query
  require Ash.Sort

  alias MetriOwl.{Actor, Tenancy, UserError}
  alias MetriOwl.Public.API
  alias MetriOwl.Public.MCP.ToolError
  alias MetriOwl.Reviews.{Review, ReviewDraft, Workspace}

  @statuses ~w(imported new notified draft_ready awaiting_approval approved pending_publish published snoozed ignored no_reply failed error publish_failed)
  @answered ~w(published pending_publish awaiting_approval ignored no_reply)
  @body_max 4000

  # ------------------------------------------------------------------------------------------- reviews_list

  @doc "`reviews_list`: newest first, filtered; `%{reviews: [...], nextBefore: cursor | nil}`."
  def list(args, %Actor{} = actor, apps) do
    app_ids = Enum.map(apps, & &1.id)
    names = Map.new(apps, &{&1.id, &1.name})
    limit = int(args["limit"], 25, 1, 100)
    app_id = text(args["appId"], 200)

    if app_id != "" and app_id not in app_ids, do: fail!("App not found or not authorized")

    query =
      Review
      |> Ash.Query.filter(app_id in ^app_ids)
      |> maybe(app_id != "", &Ash.Query.filter(&1, app_id == ^app_id))
      |> rating_filter(args)
      |> date_filter(args)
      |> status_filter(args)
      |> equal_filter(:source, args["source"], ~w(app_store google_play))
      |> equal_filter(:territory, args["territory"])
      |> equal_filter(:detected_language, args["language"])
      |> equal_filter(:app_version, args["appVersion"])
      |> text_filter(args["text"])
      |> cursor_filter(args["before"])
      |> Ash.Query.sort([
        {Ash.Sort.expr_sort(fragment("COALESCE(?, ?)", apple_created_at, created_at), :utc_datetime_usec), :desc},
        {:id, :desc}
      ])
      |> Ash.Query.limit(limit)

    rows = Ash.read!(query, Tenancy.opts(actor))

    next =
      case List.last(rows) do
        %Review{} = last when length(rows) == limit -> "#{DateTime.to_iso8601(effective_date(last))}|#{last.id}"
        _ -> nil
      end

    %{reviews: Enum.map(rows, &review_json(&1, names, true)), nextBefore: next}
  end

  defp maybe(query, true, fun), do: fun.(query)
  defp maybe(query, false, _fun), do: query

  defp rating_filter(query, args) do
    min = int(args["ratingMin"], 1, 1, 5)
    max = int(args["ratingMax"], 5, 1, 5)
    if min > max, do: fail!("ratingMin must not be greater than ratingMax")

    query
    |> maybe(min > 1, &Ash.Query.filter(&1, rating >= ^min))
    |> maybe(max < 5, &Ash.Query.filter(&1, rating <= ^max))
  end

  defp date_filter(query, args) do
    query
    |> then(fn q ->
      case date(args["since"], "since", :start) do
        nil -> q
        since -> Ash.Query.filter(q, fragment("COALESCE(?, ?)", apple_created_at, created_at) >= ^since)
      end
    end)
    |> then(fn q ->
      case date(args["until"], "until", :end) do
        nil -> q
        until -> Ash.Query.filter(q, fragment("COALESCE(?, ?)", apple_created_at, created_at) <= ^until)
      end
    end)
  end

  defp status_filter(query, args) do
    statuses = args["status"] |> List.wrap() |> Enum.map(&text(&1, 40)) |> Enum.reject(&(&1 == ""))
    unknown = statuses -- @statuses
    if unknown != [], do: fail!("Unknown status #{Enum.join(unknown, ", ")}; allowed: #{Enum.join(@statuses, ", ")}")

    query
    |> maybe(statuses != [], &Ash.Query.filter(&1, status in ^statuses))
    |> maybe(
      args["unanswered"] == true,
      &Ash.Query.filter(
        &1,
        status not in ^@answered and (is_nil(published_response_body) or published_response_body == "")
      )
    )
  end

  defp equal_filter(query, field, value, allowed \\ nil) do
    case text(value, 40) do
      "" ->
        query

      value ->
        if allowed && value not in allowed, do: fail!("#{field} must be one of #{Enum.join(allowed, ", ")}")
        Ash.Query.do_filter(query, [{field, value}])
    end
  end

  defp text_filter(query, value) do
    case text(value, 200) do
      "" ->
        query

      value ->
        pattern = "%" <> String.replace(value, ["\\", "%", "_"], &("\\" <> &1)) <> "%"

        Ash.Query.filter(
          query,
          fragment("? ILIKE ?", body, ^pattern) or fragment("COALESCE(?, '') ILIKE ?", title, ^pattern)
        )
    end
  end

  defp cursor_filter(query, value) do
    case text(value, 200) do
      "" ->
        query

      raw ->
        {stamp, id} =
          case String.split(raw, "|", parts: 2) do
            [stamp, id] -> {stamp, id}
            [stamp] -> {stamp, nil}
          end

        case DateTime.from_iso8601(stamp) do
          {:ok, before, _} when is_nil(id) ->
            Ash.Query.filter(query, fragment("COALESCE(?, ?)", apple_created_at, created_at) < ^before)

          {:ok, before, _} ->
            Ash.Query.filter(
              query,
              fragment("COALESCE(?, ?)", apple_created_at, created_at) < ^before or
                (fragment("COALESCE(?, ?)", apple_created_at, created_at) == ^before and id < ^id)
            )

          _ ->
            fail!("before must be the nextBefore value of a previous call")
        end
    end
  end

  # ------------------------------------------------------------------------------------------- review_get

  @doc "`review_get`: one review with its latest drafts and the response rules of its app."
  def get(args, %Actor{} = actor, apps) do
    {review, app} = review_and_app!(args, actor, apps)

    drafts =
      ReviewDraft
      |> Ash.Query.filter(review_id == ^review.id)
      |> Ash.Query.sort(version_number: :desc)
      |> Ash.Query.limit(5)
      |> Ash.read!(Tenancy.system_opts(actor.tenant_id))
      |> Enum.map(
        &%{
          id: &1.id,
          version: &1.version_number,
          status: &1.status,
          source: &1.source,
          body: &1.body,
          createdAt: API.iso(&1.created_at)
        }
      )

    review
    |> review_json(%{app.id => app.name}, false)
    |> Map.merge(%{
      drafts: drafts,
      responseRules: %{
        maxChars: app.response_max_chars || 5970,
        allowedClaims: blank_to_nil(app.allowed_claims),
        forbiddenClaims: blank_to_nil(app.forbidden_claims),
        knownIssues: blank_to_nil(app.known_issues),
        requiresAdminApproval: app.requires_admin_approval
      },
      youCan: %{
        respond: Actor.editor?(actor) and "responses:write" in actor.scopes,
        publishDirectly: actor.role == "admin" and "responses:write" in actor.scopes
      }
    })
  end

  # ------------------------------------------------------------------------------------------- apps_list

  @doc """
  `apps_list`: accessible apps with store identifiers, GitHub repositories (`githubRepository` is the default one)
  and issue integrations.
  """
  def apps(%Actor{} = actor, apps) do
    ids = Enum.map(apps, & &1.id)
    repositories = MetriOwl.Reviews.Repositories.by_app(actor.tenant_id, ids)

    integrations =
      MetriOwl.Settings.IssueIntegration
      |> Ash.Query.filter(app_id in ^ids)
      |> Ash.Query.select([:app_id, :provider, :name, :repo, :project_key, :base_url, :enabled])
      |> Ash.read!(Tenancy.system_opts(actor.tenant_id))
      |> Enum.group_by(& &1.app_id)

    Enum.map(apps, fn app ->
      issue = Map.get(integrations, app.id, [])
      repos = Map.get(repositories, app.id, [])

      github =
        Enum.find_value(repos, &(&1.is_default && &1.repo)) ||
          Enum.find_value(issue, &(&1.provider == "github" and &1.enabled and blank_to_nil(&1.repo)))

      %{
        id: app.id,
        name: app.name,
        bundleId: app.bundle_id,
        githubRepository: github,
        githubConnected: not is_nil(github),
        githubRepositories:
          Enum.map(repos, &%{repository: &1.repo, role: &1.role, label: &1.label, default: &1.is_default}),
        issueIntegrations:
          Enum.map(issue, fn integration ->
            %{
              provider: integration.provider,
              name: integration.name,
              repository: blank_to_nil(integration.repo),
              project: blank_to_nil(integration.project_key),
              enabled: integration.enabled
            }
          end)
      }
    end)
  end

  # ------------------------------------------------------------------------------------------- review_respond

  @doc """
  `review_respond`: saves `body` as a new draft (or takes `draftId`) and, with `publish` (default true), publishes
  it as far as the role allows. Returns `%{draftId, version, state, ...}`.
  """
  def respond(args, %Actor{} = actor, apps) do
    if not Actor.editor?(actor), do: fail!("Viewer accounts cannot respond to reviews")
    {review, app} = review_and_app!(args, actor, apps)
    review = claim_if_open!(actor, review, app)
    publish? = args["publish"] != false

    {draft_id, version, edit_version} =
      case text(args["draftId"], 200) do
        "" -> save_draft!(actor, review, text(args["body"], 20_000))
        draft_id -> existing_draft!(actor, review, draft_id)
      end

    if publish? do
      publish!(actor, review, draft_id, version, edit_version, args)
    else
      %{
        draftId: draft_id,
        version: version,
        state: "draft_ready",
        published: false,
        message: "Draft saved in MetriOwl. Publish it with review_respond and this draftId, or in the web app."
      }
    end
  end

  # Editors work on reviews assigned to them (web rule). An open review is claimed first, like "Claim" in the web
  # app; one assigned to a colleague stays refused (Workspace answers with the reason).
  defp claim_if_open!(%Actor{role: "editor"} = actor, %Review{assigned_user_id: nil} = review, app) do
    case MetriOwl.Reviews.Actions.assign(actor.tenant_id, actor, review, app, :claim,
           expected_version: review.edit_version
         ) do
      {:ok, _} -> API.get_review(actor, review.id) || fail!("Review not found or not authorized")
      {:error, _} -> fail!("The review could not be claimed; it may have just been changed or assigned. Try again.")
    end
  end

  defp claim_if_open!(_actor, review, _app), do: review

  defp save_draft!(_actor, _review, ""), do: fail!("body is required (or draftId of a draft)")

  defp save_draft!(actor, review, body) do
    case Workspace.save_manual_draft(actor, review.id, review.edit_version, body) do
      {:ok, %{data: data}} -> {data.draft_id, data.version_number, data.edit_version}
      {:error, feedback} -> fail!(feedback_message(feedback))
    end
  end

  defp existing_draft!(actor, review, draft_id) do
    case Ash.get(ReviewDraft, draft_id, Tenancy.system_opts(actor.tenant_id, not_found_error?: false)) do
      {:ok, %ReviewDraft{review_id: review_id, status: status} = draft}
      when review_id == review.id and status in ["draft", "awaiting_approval"] ->
        {draft.id, draft.version_number, review.edit_version}

      {:ok, %ReviewDraft{review_id: review_id}} when review_id == review.id ->
        fail!("This draft can no longer be published")

      _ ->
        fail!("Draft not found for this review")
    end
  end

  defp publish!(actor, review, draft_id, version, edit_version, args) do
    opts = [
      source: "api",
      edit_version: edit_version,
      acknowledge_warning: args["acknowledgeWarning"] == true,
      override_reason: override_reason(actor, args)
    ]

    case MetriOwl.Public.Contracts.publishing().publish_draft(actor.tenant_id, actor, review.id, draft_id, opts) do
      {:ok, result} ->
        %{
          draftId: draft_id,
          version: version,
          state: result.state,
          published: result.state in ["published", "pending_publish"],
          storeState: result.store_state,
          approval: result.approval,
          message: state_message(result.state)
        }

      {:error, :quality_gate_warning} ->
        fail!(
          "Quality gate warning for draft #{draft_id}: #{gate_issues(actor, draft_id)}. The draft is saved. " <>
            "After a human checked the text, call review_respond with draftId and acknowledgeWarning: true, " <>
            "or send a revised body."
        )

      {:error, :quality_gate_block} ->
        fail!(
          "Quality gate blocked draft #{draft_id}: #{gate_issues(actor, draft_id)}. The draft is saved. " <>
            "Revise the text, or an admin repeats with draftId and an overrideReason (at least 8 characters)."
        )

      {:error, %UserError{} = error} ->
        fail!("Draft #{draft_id} saved but not published: " <> UserError.localized(error, "en"))
    end
  end

  defp override_reason(actor, args) do
    reason = args["overrideReason"] |> text(500) |> String.replace(<<0>>, "")

    cond do
      reason == "" -> nil
      actor.role != "admin" -> fail!("Only admins can override a blocking quality gate")
      String.length(reason) < 8 -> fail!("overrideReason needs at least 8 characters")
      true -> reason
    end
  end

  defp state_message("published"), do: "Response published in the store."
  defp state_message("pending_publish"), do: "Response sent; the store shows it after its review."

  defp state_message("awaiting_approval"),
    do: "Response waits for an admin's approval in MetriOwl (approval policy); it is not public yet."

  defp state_message(state), do: "Response state: #{state}."

  defp gate_issues(actor, draft_id) do
    MetriOwl.Reviews.QualityGateResult
    |> Ash.Query.filter(draft_id == ^draft_id)
    |> Ash.Query.sort(checked_at: :desc)
    |> Ash.Query.limit(1)
    |> Ash.read_one(Tenancy.system_opts(actor.tenant_id))
    |> case do
      {:ok, %{issues_json: json}} when is_binary(json) ->
        case Jason.decode(json) do
          {:ok, issues} when is_list(issues) and issues != [] ->
            issues |> Enum.map(&issue_text/1) |> Enum.reject(&(&1 == "")) |> Enum.take(5) |> Enum.join("; ")

          _ ->
            "see MetriOwl"
        end

      _ ->
        "see MetriOwl"
    end
  end

  defp issue_text(%{} = issue),
    do:
      issue
      |> Map.take(["message", "title", "text", "reason"])
      |> Map.values()
      |> Enum.join(" ")
      |> String.slice(0, 300)

  defp issue_text(issue) when is_binary(issue), do: String.slice(issue, 0, 300)
  defp issue_text(_), do: ""

  defp feedback_message(%{text: {_de, en}, detail: {_dde, den}}), do: en <> " " <> den
  defp feedback_message(%{text: {_de, en}}), do: en
  defp feedback_message(_), do: "The action could not be completed"

  # ------------------------------------------------------------------------------------------- helpers

  defp review_and_app!(args, actor, apps) do
    review_id = text(args["reviewId"], 200)
    if review_id == "", do: fail!("reviewId is required")
    review = API.get_review(actor, review_id)
    app = review && Enum.find(apps, &(&1.id == review.app_id))
    if is_nil(app), do: fail!("Review not found or not authorized")
    {review, app}
  end

  defp review_json(review, names, short?) do
    body = review.body || ""

    %{
      id: review.id,
      appId: review.app_id,
      appName: Map.get(names, review.app_id),
      source: review.source,
      rating: review.rating,
      title: review.title,
      body: if(short?, do: String.slice(body, 0, @body_max), else: body),
      reviewer: review.reviewer_nickname,
      territory: review.territory,
      language: review.detected_language,
      appVersion: review.app_version,
      platform: review.platform,
      status: review.status,
      createdAt: API.iso(effective_date(review)),
      publishedResponse: blank_to_nil(review.published_response_body)
    }
  end

  defp effective_date(review), do: review.apple_created_at || review.created_at

  defp date(value, name, edge) do
    case text(value, 40) do
      "" ->
        nil

      raw ->
        case DateTime.from_iso8601(raw) do
          {:ok, dt, _} ->
            dt

          _ ->
            case Date.from_iso8601(raw) do
              {:ok, day} when edge == :start -> DateTime.new!(day, ~T[00:00:00], "Etc/UTC")
              {:ok, day} -> DateTime.new!(day, ~T[23:59:59.999999], "Etc/UTC")
              _ -> fail!("#{name} must be a date (YYYY-MM-DD) or an ISO 8601 timestamp")
            end
        end
    end
  end

  defp blank_to_nil(value) when value in [nil, ""], do: nil
  defp blank_to_nil(value), do: value

  defp int(value, fallback, min, max) do
    n =
      cond do
        is_integer(value) -> value
        is_float(value) -> trunc(value)
        is_binary(value) -> parse_int(value, fallback)
        true -> fallback
      end

    n |> max(min) |> min(max)
  end

  defp parse_int(value, fallback) do
    case Integer.parse(String.trim(value)) do
      {n, _} -> n
      _ -> fallback
    end
  end

  defp text(nil, _max), do: ""

  defp text(value, max) when is_binary(value) do
    value = String.trim(value)
    if String.length(value) > max, do: fail!("Value is too long (max #{max} characters)")
    value
  end

  defp text(value, max) when is_number(value), do: text(to_string(value), max)
  defp text(_value, _max), do: fail!("Invalid value")

  defp fail!(message), do: raise(ToolError, message: message)
end
