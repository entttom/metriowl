defmodule MetriOwl.Reviews.Actions do
  @moduledoc """
  Single-review work actions shared by the workspace, the tools tab and bulk actions (`src/lib/review-actions.ts`):
  assign/claim/release with the optimistic `edit_version`, manual labels and manual triage priority. Role rules,
  audit events and notifications are identical no matter where an action starts.

  Results: `{:ok, %{changed: boolean, edit_version: integer, assigned_user_id: …, assigned_at: …}}` or
  `{:error, reason}` with reason `:forbidden | :already_assigned | :not_own | :admin_only | :invalid_assignee |
  :conflict | :label_unavailable`.
  """

  require Ash.Query

  alias MetriOwl.Accounts.User
  alias MetriOwl.Actor
  alias MetriOwl.Auth.Access
  alias MetriOwl.Intelligence.ReviewTriageState
  alias MetriOwl.Reviews.{Collaboration, Deps, Records, ReviewLabelAssignment}
  alias MetriOwl.Tenancy

  @priorities ~w(urgent high normal low)

  def priority_values, do: @priorities

  @doc """
  Claim (unless someone else holds it; admins may take over), release (own only unless admin) or assign to someone
  (admin only; the assignee must be an enabled editor/admin with access to the app). Options: `:assigned_user_id`,
  `:expected_version`, `:skip_unchanged`, `:actor_label` and `:takeover?` (default true): with `false` even an admin
  cannot claim a review someone else holds (`:already_assigned`) or release someone else's assignment (`:not_own`);
  the API passes it for credentials without `reviews:manage`.
  """
  def assign(tenant_id, %Actor{} = actor, review, app, action, opts \\ []) do
    with :ok <- can_edit(actor),
         {:ok, target} <- assign_target(actor, review, action, opts),
         :ok <- valid_assignee(tenant_id, actor, app, target) do
      if opts[:skip_unchanged] && review.assigned_user_id == target do
        {:ok,
         %{
           changed: false,
           edit_version: review.edit_version,
           assigned_user_id: target,
           assigned_at: review.assigned_at
         }}
      else
        write_assignment(tenant_id, actor, review, target, opts)
      end
    end
  end

  defp can_edit(%Actor{} = actor) do
    if Access.can_edit_reviews?(actor) and enabled?(actor), do: :ok, else: {:error, :forbidden}
  end

  defp enabled?(%Actor{user: %User{enabled: enabled}}), do: enabled
  defp enabled?(_), do: true

  defp assign_target(actor, review, :claim, opts) do
    if review.assigned_user_id && review.assigned_user_id != actor.user_id && not takeover?(actor, opts),
      do: {:error, :already_assigned},
      else: {:ok, actor.user_id}
  end

  defp assign_target(actor, review, :release, opts) do
    if review.assigned_user_id != actor.user_id and not takeover?(actor, opts),
      do: {:error, :not_own},
      else: {:ok, nil}
  end

  defp assign_target(actor, _review, :assign, opts) do
    if actor.role != "admin" do
      {:error, :admin_only}
    else
      case opts[:assigned_user_id] do
        id when is_binary(id) and id != "" -> {:ok, id}
        _ -> {:ok, nil}
      end
    end
  end

  # Admins may take over or release reviews of others unless the caller switched it off.
  defp takeover?(actor, opts), do: actor.role == "admin" and Keyword.get(opts, :takeover?, true) != false

  defp valid_assignee(_tenant_id, _actor, _app, nil), do: :ok

  defp valid_assignee(tenant_id, actor, app, target) do
    assignee =
      if target == actor.user_id and is_struct(actor.user, User),
        do: actor.user,
        else: Ash.get!(User, target, Tenancy.system_opts(tenant_id, error?: false))

    if assignee && assignee.enabled && assignee.role != "viewer" &&
         Access.user_can_access_app?(tenant_id, assignee, app.id),
       do: :ok,
       else: {:error, :invalid_assignee}
  rescue
    _ -> {:error, :invalid_assignee}
  end

  defp write_assignment(tenant_id, actor, review, target, opts) do
    expected = opts[:expected_version] || review.edit_version
    now = Records.now()
    assigned_at = if target, do: now

    case Records.claim_version(tenant_id, review.id, expected, %{assigned_user_id: target, assigned_at: assigned_at}) do
      {:ok, updated} ->
        MetriOwl.Audit.log(tenant_id, if(target, do: "review.assigned", else: "review.unassigned"),
          entity_type: "review",
          entity_id: review.id,
          user_id: actor.user_id,
          actor: opts[:actor_label] || Records.actor_label(actor),
          detail: %{assignedUserId: target}
        )

        if target && target != actor.user_id do
          Deps.notifications().notify_assignment(tenant_id, updated, target, actor)
        end

        {:ok, %{changed: true, edit_version: expected + 1, assigned_user_id: target, assigned_at: assigned_at}}

      :conflict ->
        {:error, :conflict}
    end
  end

  @doc "Adds/removes a manual label. Only the assigned editor or an admin may change labels (same rule as drafting)."
  def set_label(tenant_id, %Actor{} = actor, review, label, mode, opts \\ []) do
    cond do
      is_nil(label) or not label.enabled ->
        {:error, :label_unavailable}

      not Collaboration.user_can_work_on_review?(tenant_id, actor, review) ->
        {:error, :forbidden}

      true ->
        sys = Tenancy.system_opts(tenant_id)
        review_id = review.id
        label_id = label.id

        existing =
          ReviewLabelAssignment
          |> Ash.Query.filter(review_id == ^review_id and label_id == ^label_id)
          |> Ash.read_one!(sys)

        cond do
          mode == :remove and is_nil(existing) ->
            {:ok, %{changed: false, edit_version: review.edit_version}}

          mode == :add and existing != nil ->
            {:ok, %{changed: false, edit_version: review.edit_version}}

          true ->
            if mode == :remove do
              Ash.destroy!(existing, sys)
            else
              Records.create!(tenant_id, ReviewLabelAssignment, %{
                review_id: review.id,
                label_id: label.id,
                source: "manual",
                created_by_user_id: actor.user_id
              })
            end

            MetriOwl.Audit.log(
              tenant_id,
              if(mode == :remove, do: "review.label_removed", else: "review.label_added"),
              entity_type: "review",
              entity_id: review.id,
              user_id: actor.user_id,
              actor: opts[:actor_label] || Records.actor_label(actor),
              detail: %{labelId: label.id, slug: label.slug}
            )

            {:ok, %{changed: true, edit_version: review.edit_version}}
        end
    end
  end

  @doc """
  Manual triage priority, stored with rule_id NULL like an automatic escalation so triage rules never silently
  downgrade a human decision. New rows default to route "general". Same work rule as labels.
  """
  def set_priority(tenant_id, %Actor{} = actor, review, priority, opts \\ []) do
    cond do
      priority not in @priorities ->
        {:error, :forbidden}

      not Collaboration.user_can_work_on_review?(tenant_id, actor, review) ->
        {:error, :forbidden}

      true ->
        sys = Tenancy.system_opts(tenant_id)
        current = Ash.get!(ReviewTriageState, review.id, Keyword.put(sys, :error?, false))

        if current && current.priority == priority && is_nil(current.rule_id) do
          {:ok, %{changed: false, edit_version: review.edit_version}}
        else
          now = Records.now()

          if current do
            Records.update!(tenant_id, current, %{rule_id: nil, priority: priority, applied_at: now})
          else
            Records.create!(tenant_id, ReviewTriageState, %{
              review_id: review.id,
              rule_id: nil,
              priority: priority,
              route: "general",
              applied_at: now
            })
          end

          MetriOwl.Audit.log(tenant_id, "review.priority_set",
            entity_type: "review",
            entity_id: review.id,
            user_id: actor.user_id,
            actor: opts[:actor_label] || Records.actor_label(actor),
            detail: %{priority: priority, previous: current && current.priority}
          )

          {:ok, %{changed: true, edit_version: review.edit_version}}
        end
    end
  end
end
