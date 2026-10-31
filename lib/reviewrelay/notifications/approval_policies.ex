defmodule ReviewRelay.Notifications.ApprovalPolicies do
  @moduledoc """
  Approval decision (owner: Notifications, port of src/lib/approval-policies.ts). Used by the web publish route,
  the REST API and Telegram.

  Enabled policies of the review's app or global ones are checked in `priority_order, name` order; the first policy
  whose conditions all match decides (app, min/max rating, author role, triage route, label slug, quality status of
  the draft's latest gate result). Without a match the app's `requires_admin_approval` decides.

  Policies are managed with the Ash actions `ApprovalPolicy` `:save`/`:edit`/`:remove` (admin, audited);
  `save/2` and `delete/2` wrap them for forms.
  """

  import Ecto.Query, only: [from: 2]
  require Ash.Query
  alias ReviewRelay.{Actor, Tenancy}
  alias ReviewRelay.Notifications.{ApprovalPolicy, Data, InvalidInput}

  @doc """
  Returns `%{required: boolean, policy_id: String.t() | nil, reason: String.t() | nil}` for publishing a draft.
  `reason` is the matching policy's name (nil for the app default). `review` and `draft` may be structs or ids;
  `actor_role` is "admin" | "editor" | "viewer".
  """
  def decide(tenant_id, review, draft, actor_role) do
    review = if is_binary(review), do: Data.review(tenant_id, review), else: review
    draft_id = draft_id(draft)
    app = review && Data.app(tenant_id, review.app_id)

    if is_nil(review) or is_nil(app) do
      %{required: false, policy_id: nil, reason: nil}
    else
      tenant_id
      |> policies_for(app.id)
      |> Enum.find(&matches?(tenant_id, &1, review, draft_id, to_string(actor_role)))
      |> case do
        nil -> %{required: app.requires_admin_approval == true, policy_id: nil, reason: nil}
        policy -> %{required: policy.require_admin, policy_id: policy.id, reason: policy.name}
      end
    end
  end

  defp draft_id(%{id: id}), do: id
  defp draft_id(id) when is_binary(id), do: id
  defp draft_id(_), do: nil

  defp policies_for(tenant_id, app_id) do
    ApprovalPolicy
    |> Ash.Query.filter(enabled == true and (is_nil(app_id) or app_id == ^app_id))
    |> Ash.Query.sort(priority_order: :asc, name: :asc)
    |> Ash.read!(Data.opts(tenant_id))
  end

  defp matches?(tenant_id, policy, review, draft_id, role) do
    Enum.all?(
      [
        is_nil(policy.app_id) or policy.app_id == review.app_id,
        is_nil(policy.min_rating) or review.rating >= policy.min_rating,
        is_nil(policy.max_rating) or review.rating <= policy.max_rating,
        is_nil(policy.author_role) or policy.author_role == role,
        fn -> is_nil(policy.route) or triage_route(tenant_id, review.id) == policy.route end,
        fn -> is_nil(policy.label_slug) or has_label?(tenant_id, review.id, policy.label_slug) end,
        fn ->
          is_nil(policy.quality_status) or
            (draft_id != nil and latest_gate_status(tenant_id, draft_id) == policy.quality_status)
        end
      ],
      fn
        check when is_function(check, 0) -> check.()
        value -> value
      end
    )
  end

  defp triage_route(tenant_id, review_id) do
    ReviewRelay.Repo.one(
      from(t in "review_triage_state", where: t.review_id == ^review_id, select: t.route),
      prefix: Tenancy.prefix(tenant_id)
    )
  end

  defp has_label?(tenant_id, review_id, slug) do
    ReviewRelay.Repo.exists?(
      from(a in "review_label_assignments",
        join: l in "review_labels",
        on: l.id == a.label_id,
        where: a.review_id == ^review_id and l.slug == ^slug
      ),
      prefix: Tenancy.prefix(tenant_id)
    )
  end

  defp latest_gate_status(tenant_id, draft_id) do
    ReviewRelay.Repo.one(
      from(q in "quality_gate_results",
        where: q.draft_id == ^draft_id,
        order_by: [desc: q.checked_at],
        limit: 1,
        select: q.status
      ),
      prefix: Tenancy.prefix(tenant_id)
    )
  end

  # ------------------------------------------------------------------------------------------- management

  @doc "Policies ordered by priority and name (admin)."
  def list(%Actor{} = actor) do
    ApprovalPolicy |> Ash.Query.sort(priority_order: :asc, name: :asc) |> Ash.read!(Tenancy.opts(actor))
  end

  @doc """
  Creates or updates a policy from form params (`id`, `app_id`, `name`, `enabled`, `priority_order`, `min_rating`,
  `max_rating`, `label_slug`, `route`, `quality_status`, `author_role`, `require_admin`). Returns `{:ok, id}`.
  """
  def save(%Actor{tenant_id: tenant_id} = actor, params) do
    params = Map.new(params, fn {k, v} -> {to_string(k), v} end)

    input = %{
      app_id: params["app_id"],
      name: to_string(params["name"] || ""),
      enabled: params["enabled"] != false,
      priority_order: params["priority_order"],
      min_rating: params["min_rating"],
      max_rating: params["max_rating"],
      label_slug: params["label_slug"],
      route: params["route"],
      quality_status: params["quality_status"],
      author_role: params["author_role"],
      require_admin: params["require_admin"] == true
    }

    existing = params["id"] not in [nil, ""] && Data.get(ApprovalPolicy, tenant_id, params["id"])

    result =
      if existing,
        do: existing |> Ash.Changeset.for_update(:edit, input, Tenancy.opts(actor)) |> Ash.update(),
        else: ApprovalPolicy |> Ash.Changeset.for_create(:save, input, Tenancy.opts(actor)) |> Ash.create()

    case result do
      {:ok, policy} -> {:ok, policy.id}
      {:error, error} -> {:error, InvalidInput.to_user_error(error)}
    end
  end

  @doc "Deletes a policy (admin, audited)."
  def delete(%Actor{tenant_id: tenant_id} = actor, id) do
    case Data.get(ApprovalPolicy, tenant_id, id) do
      nil -> :ok
      policy -> Ash.destroy(policy, Tenancy.opts(actor, action: :remove))
    end
  end
end
