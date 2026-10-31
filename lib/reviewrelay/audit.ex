defmodule ReviewRelay.Audit do
  @moduledoc """
  Tenant audit log (`src/lib/audit.ts`). Every admin and security action writes one `audit_logs` row:
  `{id, event, entity_type, entity_id, detail (JSON string), actor, user_id, created_at}`.

  Actor labels follow the Node.js version: `web:<email|username>`, `passkey:<user>`, `oidc:<email>`,
  `telegram:<id>`, `api:<tokenId>`, `mcp:<tokenId>`, `system`.
  """

  require Ash.Query
  alias ReviewRelay.Accounts.{AuditLog, User}
  alias ReviewRelay.Reviews.ReviewDraft

  @doc """
  Writes an audit entry in the tenant. Options: `:entity_type`, `:entity_id`, `:detail` (string or term, encoded as
  JSON), `:actor` (string or `%ReviewRelay.Actor{}`), `:user_id`.
  """
  def log(tenant_id, event, opts \\ []) when is_binary(tenant_id) and is_binary(event) do
    {actor_label, user_id} = actor_and_user(tenant_id, opts)
    detail = encode_detail(opts[:detail])

    result =
      AuditLog
      |> Ash.Changeset.for_create(:create, %{
        event: event,
        entity_type: opts[:entity_type],
        entity_id: opts[:entity_id] && to_string(opts[:entity_id]),
        detail: detail,
        actor: actor_label,
        user_id: user_id
      })
      |> Ash.create(ReviewRelay.Tenancy.system_opts(tenant_id))

    if user_id && opts[:entity_type] == "review" && opts[:entity_id] &&
         event in ["review.draft_created", "review.manual_draft_created"] do
      attribute_latest_draft(tenant_id, to_string(opts[:entity_id]), user_id)
    end

    result
  end

  defp actor_and_user(tenant_id, opts) do
    case opts[:actor] do
      %ReviewRelay.Actor{} = actor ->
        {ReviewRelay.Actor.audit_label(actor), opts[:user_id] || actor.user_id}

      "telegram:" <> telegram_id = label ->
        {label, opts[:user_id] || user_id_for_telegram(tenant_id, telegram_id)}

      label ->
        {label, opts[:user_id]}
    end
  end

  defp user_id_for_telegram(tenant_id, telegram_id) do
    User
    |> Ash.Query.filter(telegram_user_id == ^telegram_id)
    |> Ash.Query.select([:id])
    |> Ash.read_one(ReviewRelay.Tenancy.system_opts(tenant_id))
    |> case do
      {:ok, %{id: id}} -> id
      _ -> nil
    end
  end

  defp attribute_latest_draft(tenant_id, review_id, user_id) do
    opts = ReviewRelay.Tenancy.system_opts(tenant_id)

    ReviewDraft
    |> Ash.Query.filter(review_id == ^review_id)
    |> Ash.Query.sort(created_at: :desc)
    |> Ash.Query.limit(1)
    |> Ash.read_one(opts)
    |> case do
      {:ok, %{created_by_user_id: nil, status: status} = draft} when status not in ["manual_input", "consumed"] ->
        draft |> Ash.Changeset.for_update(:update, %{created_by_user_id: user_id}) |> Ash.update(opts)

      _ ->
        :ok
    end
  end

  defp encode_detail(nil), do: nil
  defp encode_detail(detail) when is_binary(detail), do: detail
  defp encode_detail(detail), do: Jason.encode!(detail)
end
