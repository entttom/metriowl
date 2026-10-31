defmodule ReviewRelay.Notifications.Changes.Audit do
  @moduledoc """
  Writes the audit entry of an admin action after it succeeded (`event:` name as in the Node.js version,
  `entity_type:`). `detail:` may be a function of the record. The actor of the action is the audit actor.
  """
  use Ash.Resource.Change

  @impl true
  def change(changeset, opts, context) do
    Ash.Changeset.after_action(changeset, fn changeset, record ->
      tenant_id = ReviewRelay.Tenancy.tenant_id_from_prefix(changeset.tenant)
      detail = if is_function(opts[:detail], 1), do: opts[:detail].(record), else: opts[:detail]

      ReviewRelay.Audit.log(tenant_id, Keyword.fetch!(opts, :event),
        entity_type: Keyword.fetch!(opts, :entity_type),
        entity_id: to_string(Map.get(record, :id)),
        actor: context.actor || "system",
        detail: detail
      )

      {:ok, record}
    end)
  end
end
