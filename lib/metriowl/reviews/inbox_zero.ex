defmodule MetriOwl.Reviews.InboxZero do
  @moduledoc """
  Inbox Zero focus mode (`src/lib/inbox-zero.ts`): queue (access filtered in SQL before LIMIT), decision rules,
  applying a decision (+ `inbox_actions` row and audit) and the "done today" count.
  """

  require Ash.Query
  require Ash.Sort

  alias MetriOwl.Accounts.{AuditLog, User}
  alias MetriOwl.Actor
  alias MetriOwl.Reviews.{Display, InboxAction, Records, Review, WorkQueue}
  alias MetriOwl.Tenancy
  alias MetriOwl.UserError

  @actions ~w(claim no_reply ignore snooze unsnooze)
  @resolution_actions ~w(no_reply ignore)
  @published_events ~w(review.web_published review.api_published review.collaboration_published)

  def actions, do: @actions
  def resolution_actions, do: @resolution_actions

  @doc "Open, not snoozed reviews of accessible apps: SLA breached → SLA running → lowest rating → oldest."
  def queue(%Actor{} = actor, limit \\ 100) do
    if enabled?(actor) do
      now = Records.now()
      closed = Display.closed_statuses()

      Review
      |> Ash.Query.filter(status not in ^closed and (is_nil(snoozed_until) or snoozed_until <= ^now))
      |> Ash.Query.sort([
        {Ash.Sort.expr_sort(
           if(is_nil(sla_breached_at), do: if(is_nil(sla_due_at), do: 2, else: 1), else: 0),
           :integer
         ), :asc},
        {:rating, :asc},
        {Ash.Sort.expr_sort(sla_due_at || created_at, :utc_datetime_usec), :asc}
      ])
      |> Ash.Query.limit(max(1, limit))
      |> Ash.Query.load(:app)
      |> Ash.read!(Tenancy.opts(actor))
    else
      []
    end
  end

  defp enabled?(%Actor{user: %User{enabled: enabled}}), do: enabled
  defp enabled?(%Actor{}), do: true

  @doc "Why a decision cannot apply to a review in its current status (nil = allowed)."
  def blocker(_review, action) when action in ["claim", "unsnooze"], do: nil

  def blocker(%{status: status}, action) do
    cond do
      Display.closed_status?(status) ->
        if (action == "no_reply" and status == "no_reply") or (action == "ignore" and status == "ignored"),
          do: nil,
          else: :closed

      status == "awaiting_approval" ->
        :awaiting_approval

      true ->
        nil
    end
  end

  @doc "Admins always; editors for unassigned reviews and reviews assigned to them."
  def decision_permitted?(%Actor{} = actor, review) do
    cond do
      not enabled?(actor) -> false
      actor.role == "admin" -> true
      actor.role != "editor" -> false
      true -> is_nil(review.assigned_user_id) or review.assigned_user_id == actor.user_id
    end
  end

  @doc """
  Applies a decision. Returns `:ok` or `{:error, %UserError{} | :not_found | :already_assigned | :invalid_action}`.
  Options: `:snooze_hours`, `:snooze_until` (a future `DateTime`, at most 720 hours ahead; wins over
  `:snooze_hours`), `:actor_label`, `:detail` (extra audit detail) and `:takeover?` (default true; with `false` an
  admin cannot claim a review someone else holds).
  """
  def apply(tenant_id, %Actor{} = actor, review_id, action, opts \\ []) do
    with :ok <- can_edit(actor),
         :ok <- valid_action(action),
         {:ok, review} <- Records.review_for(actor, review_id),
         :ok <- check_blocker(review, action),
         :ok <- check_permission(actor, review, action) do
      do_apply(tenant_id, actor, review, action, opts)
    end
  end

  # TS /api/reviews/inbox-zero: canEditReviews(user) before any action (viewers get 403 "Keine Berechtigung.").
  defp can_edit(actor) do
    if MetriOwl.Auth.Access.can_edit_reviews?(actor),
      do: :ok,
      else: {:error, UserError.new("Keine Berechtigung.", "No permission.")}
  end

  defp valid_action(action) when action in @actions, do: :ok
  defp valid_action(_), do: {:error, :invalid_action}

  defp check_blocker(review, action) do
    case blocker(review, action) do
      :closed ->
        {:error, UserError.new("Dieser Review ist bereits abgeschlossen.", "This review is already closed.")}

      :awaiting_approval ->
        {:error, UserError.new("Dieser Review wartet auf Admin-Freigabe.", "This review is awaiting admin approval.")}

      nil ->
        :ok
    end
  end

  defp check_permission(_actor, _review, "claim"), do: :ok

  defp check_permission(actor, review, _action) do
    if decision_permitted?(actor, review),
      do: :ok,
      else:
        {:error,
         %UserError{
           de:
             "Dieser Review ist einem anderen Bearbeiter zugewiesen. Nur der zugewiesene Bearbeiter oder ein Admin kann darüber entscheiden.",
           en: "This review is assigned to another editor. Only the assigned editor or an admin can decide on it."
         }}
  end

  @doc "Snooze hours clamped to 1–720 (default 24)."
  def snooze_hours(value) do
    hours =
      case value do
        n when is_integer(n) -> n
        n when is_float(n) -> trunc(n)
        s when is_binary(s) -> parse_int(s, 24)
        _ -> 24
      end

    hours = if hours == 0, do: 24, else: hours
    hours |> max(1) |> min(720)
  end

  defp parse_int(s, default) do
    case Integer.parse(String.trim(s)) do
      {n, _} -> n
      :error -> default
    end
  end

  defp do_apply(tenant_id, actor, review, "claim", opts) do
    takeover? = actor.role == "admin" and Keyword.get(opts, :takeover?, true) != false

    if review.assigned_user_id && review.assigned_user_id != actor.user_id && not takeover? do
      {:error, :already_assigned}
    else
      now = Records.now()
      {:ok, _} = Records.bump_version(tenant_id, review.id, %{assigned_user_id: actor.user_id, assigned_at: now})
      record(tenant_id, actor, review, "claim", opts)
    end
  end

  defp do_apply(tenant_id, actor, review, action, opts) when action in ["no_reply", "ignore"] do
    status = if action == "ignore", do: "ignored", else: "no_reply"
    {:ok, _} = Records.bump_version(tenant_id, review.id, %{status: status, snoozed_until: nil})
    # The status before marking, so `reopen/4` can restore it.
    detail = Map.put(Map.new(opts[:detail] || %{}), :previousStatus, review.status)
    record(tenant_id, actor, review, action, Keyword.put(opts, :detail, detail))
  end

  defp do_apply(tenant_id, actor, review, "snooze", opts) do
    {hours, until} = snooze_target(opts)
    {:ok, _} = Records.bump_version(tenant_id, review.id, %{snoozed_until: until})
    record(tenant_id, actor, review, "snooze", Keyword.put(opts, :snooze_detail, hours))
  end

  defp do_apply(tenant_id, actor, review, "unsnooze", opts) do
    {:ok, _} = Records.bump_version(tenant_id, review.id, %{snoozed_until: nil})
    record(tenant_id, actor, review, "unsnooze", opts)
  end

  defp snooze_target(opts) do
    now = Records.now()

    case opts[:snooze_until] do
      %DateTime{} = until ->
        until = Enum.min([until, DateTime.add(now, 720 * 3600, :second)], DateTime)
        until = Enum.max([until, DateTime.add(now, 60, :second)], DateTime)
        {max(1, ceil(DateTime.diff(until, now, :second) / 3600)), until}

      _ ->
        hours = snooze_hours(opts[:snooze_hours])
        {hours, DateTime.add(now, hours * 3600, :second)}
    end
  end

  defp record(tenant_id, actor, review, action, opts) do
    Records.create!(tenant_id, InboxAction, %{review_id: review.id, user_id: actor.user_id, action: action})

    detail =
      %{action: action}
      |> then(&if(opts[:snooze_detail], do: Map.put(&1, :snoozeHours, opts[:snooze_detail]), else: &1))
      |> Map.merge(Map.new(opts[:detail] || %{}))

    MetriOwl.Audit.log(tenant_id, "review.inbox_zero_action",
      entity_type: "review",
      entity_id: review.id,
      user_id: actor.user_id,
      actor: opts[:actor_label] || Records.actor_label(actor),
      detail: detail
    )

    :ok
  end

  @doc """
  Reopens a review that was marked done without a response (`no_reply` or `ignored`): it gets back the status it had
  before it was marked (from the audit entry of that decision; without one `draft_ready` with open drafts, `notified`
  after a delivery, else `new`) and is open in the work queue again. Same rules as a decision: editors and admins,
  app access, an editor only for unassigned reviews and their own. Audit `review.reopened`. Returns `:ok` or
  `{:error, %UserError{} | :not_found}`.
  """
  def reopen(tenant_id, %Actor{} = actor, review_id, opts \\ []) do
    with :ok <- can_edit(actor),
         {:ok, review} <- Records.review_for(actor, review_id),
         :ok <- reopenable(review),
         :ok <- check_permission(actor, review, "reopen") do
      status = previous_status(tenant_id, review)
      {:ok, _} = Records.bump_version(tenant_id, review.id, %{status: status, snoozed_until: nil})

      MetriOwl.Audit.log(tenant_id, "review.reopened",
        entity_type: "review",
        entity_id: review.id,
        user_id: actor.user_id,
        actor: opts[:actor_label] || Records.actor_label(actor),
        detail: %{from: review.status, to: status}
      )

      :ok
    end
  end

  defp reopenable(%{status: status}) when status in ["no_reply", "ignored"], do: :ok

  defp reopenable(_review),
    do:
      {:error,
       UserError.new(
         "Dieser Review ist nicht als erledigt ohne Antwort markiert.",
         "This review is not marked done without a response."
       )}

  defp previous_status(tenant_id, review) do
    review_id = review.id
    closed = Display.closed_statuses()

    AuditLog
    |> Ash.Query.filter(event == "review.inbox_zero_action" and entity_id == ^review_id)
    |> Ash.Query.sort(created_at: :desc)
    |> Ash.Query.limit(20)
    |> Ash.read!(Tenancy.system_opts(tenant_id))
    |> Enum.find_value(fn entry ->
      case Jason.decode(entry.detail || "") do
        {:ok, %{"action" => action, "previousStatus" => status}}
        when action in @resolution_actions and is_binary(status) ->
          if status in closed or status == "awaiting_approval", do: nil, else: status

        _ ->
          nil
      end
    end) || derived_status(tenant_id, review_id)
  end

  # Like the end of a deleted draft (`Workspace`): open drafts → draft_ready, a delivery → notified, else new.
  defp derived_status(tenant_id, review_id) do
    sys = Tenancy.system_opts(tenant_id)

    drafts? =
      MetriOwl.Reviews.ReviewDraft
      |> Ash.Query.filter(review_id == ^review_id and status in ["draft", "approved"])
      |> Ash.exists?(sys)

    cond do
      drafts? -> "draft_ready"
      MetriOwl.Reviews.ReviewDelivery |> Ash.Query.filter(review_id == ^review_id) |> Ash.exists?(sys) -> "notified"
      true -> "new"
    end
  end

  @doc "Distinct reviews the user resolved since `since` (no reply / ignored or a published response). Snoozes do not count."
  def done_today(tenant_id, user_id, %DateTime{} = since) do
    sys = Tenancy.system_opts(tenant_id)
    resolutions = @resolution_actions
    events = @published_events

    inbox =
      InboxAction
      |> Ash.Query.filter(user_id == ^user_id and action in ^resolutions and created_at >= ^since)
      |> Ash.Query.select([:review_id])
      |> Ash.read!(sys)
      |> Enum.map(& &1.review_id)

    published =
      AuditLog
      |> Ash.Query.filter(user_id == ^user_id and event in ^events and created_at >= ^since)
      |> Ash.Query.select([:entity_id])
      |> Ash.read!(sys)
      |> Enum.map(& &1.entity_id)

    (inbox ++ published) |> Enum.reject(&is_nil/1) |> MapSet.new() |> MapSet.size()
  end

  @doc "Header counts (same definitions as the work-queue scope tabs)."
  def stats(%Actor{} = actor) do
    if enabled?(actor) do
      summary = WorkQueue.summary(actor)
      Map.take(summary, [:open, :overdue, :due_soon, :unassigned, :mine])
    else
      %{open: 0, overdue: 0, due_soon: 0, unassigned: 0, mine: 0}
    end
  end
end
