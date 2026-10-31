defmodule Revadra.Intelligence.ApprovalRules do
  @moduledoc """
  The approval-rules section of `/intelligence/automation` (`saveApprovalPolicy` / `deleteApprovalPolicy` of
  `src/lib/approval-policies.ts`). Rows live in `Revadra.Notifications.ApprovalPolicy` and are written through that
  resource's actions with the acting admin; the decision logic stays with Notifications.
  """

  alias Revadra.Intelligence.Util
  alias Revadra.Notifications.ApprovalPolicy
  alias Revadra.UserError

  @doc "Policies ordered by priority order and name."
  def list(tenant_id, actor \\ nil) do
    ApprovalPolicy
    |> Ash.Query.sort(priority_order: :asc, name: :asc)
    |> Ash.read!(Util.ash_opts(tenant_id, actor))
  end

  defp num(value, min, max) do
    case value do
      nil -> nil
      "" -> nil
      n when is_integer(n) and n >= min and n <= max -> n
      s when is_binary(s) -> parse(String.trim(s), min, max)
      _ -> nil
    end
  end

  defp parse(s, min, max) do
    case Integer.parse(s) do
      {n, ""} when n >= min and n <= max -> n
      _ -> nil
    end
  end

  @doc "Creates or updates a policy. Returns `{:ok, id}`."
  def save(tenant_id, input, actor) do
    name = String.trim(input[:name] || "")
    min_rating = num(input[:min_rating], 1, 5)
    max_rating = num(input[:max_rating], 1, 5)

    cond do
      name == "" ->
        {:error,
         UserError.new(
           "Bitte einen Namen für die Freigaberegel eingeben.",
           "Please enter a name for the approval rule."
         )}

      min_rating && max_rating && min_rating > max_rating ->
        {:error,
         UserError.new(
           "Die minimale Bewertung darf nicht größer als die maximale sein.",
           "The minimum rating must not be greater than the maximum rating."
         )}

      true ->
        attrs = %{
          app_id: Util.clean(input[:app_id]),
          name: name,
          enabled: input[:enabled] != false,
          priority_order: num(input[:priority_order], 1, 10_000) || 100,
          min_rating: min_rating,
          max_rating: max_rating,
          label_slug: input[:label_slug] |> Util.clean() |> then(&(&1 && String.downcase(&1))),
          route: if(input[:route] in ~w(general support development), do: input[:route]),
          quality_status: if(input[:quality_status] in ~w(pass warning block), do: input[:quality_status]),
          author_role: if(input[:author_role] in ~w(admin editor viewer), do: input[:author_role]),
          require_admin: input[:require_admin] == true
        }

        persist(tenant_id, input[:id], attrs, actor)
    end
  end

  defp persist(tenant_id, id, attrs, actor) do
    opts = Util.ash_opts(tenant_id, actor)
    existing = existing(tenant_id, id)

    result =
      if existing,
        do: existing |> Ash.Changeset.for_update(:update, attrs) |> Ash.update(opts),
        else: ApprovalPolicy |> Ash.Changeset.for_create(:create, attrs) |> Ash.create(opts)

    with {:ok, policy} <- result do
      Util.audit(tenant_id, if(existing, do: "approval_policy.updated", else: "approval_policy.created"),
        entity_type: "approval_policy",
        entity_id: policy.id,
        actor: actor
      )

      {:ok, policy.id}
    end
  end

  defp existing(tenant_id, id) when is_binary(id) and id != "" do
    case Ash.get(ApprovalPolicy, id, Util.system(tenant_id, not_found_error?: false)) do
      {:ok, policy} -> policy
      _ -> nil
    end
  end

  defp existing(_tenant_id, _id), do: nil

  @doc "Deletes a policy."
  def delete(tenant_id, id, actor) do
    with %ApprovalPolicy{} = policy <- existing(tenant_id, id),
         :ok <- Ash.destroy(policy, Util.ash_opts(tenant_id, actor)) do
      :ok
    else
      nil -> :ok
      error -> error
    end
    |> case do
      :ok ->
        Util.audit(tenant_id, "approval_policy.deleted", entity_type: "approval_policy", entity_id: id, actor: actor)
        :ok

      error ->
        error
    end
  end
end
