defmodule MetriOwl.Support.Checks.ParentApp do
  @moduledoc """
  Write check for rows that hang below another support row (a message below a conversation, an attachment below a
  message): the parent exists in the tenant of the changeset, belongs to the same app as the new row (`app_id`) and
  that app is accessible to the actor. A row therefore can never be attached to a conversation of an app the actor
  cannot reach, nor claim a different app than its parent.

      authorize_if {MetriOwl.Support.Checks.ParentApp, parent: MetriOwl.Support.Conversation, key: :conversation_id}
  """
  use Ash.Policy.SimpleCheck
  require Ash.Query

  @impl true
  def describe(opts), do: "#{opts[:key]} belongs to an accessible app and the same app as the row"

  @impl true
  def match?(%MetriOwl.Actor{} = actor, %{changeset: %Ash.Changeset{tenant: tenant} = changeset}, opts)
      when is_binary(tenant) do
    parent_id = Ash.Changeset.get_attribute(changeset, opts[:key])
    app_id = Ash.Changeset.get_attribute(changeset, :app_id)

    with true <- is_binary(parent_id) and is_binary(app_id),
         parent_app when is_binary(parent_app) <- parent_app(opts[:parent], parent_id, tenant) do
      parent_app == app_id and MetriOwl.Actor.can_access_app?(actor, app_id)
    else
      _ -> false
    end
  end

  def match?(_actor, _context, _opts), do: false

  defp parent_app(resource, id, tenant) do
    opts = [actor: MetriOwl.Actor.system(), tenant: tenant]

    resource
    |> Ash.Query.for_read(:read, %{include_hidden: true}, opts)
    |> Ash.Query.filter(id == ^id)
    |> Ash.Query.select([:app_id])
    |> Ash.read_one(opts)
    |> case do
      {:ok, %{app_id: app_id}} -> app_id
      _ -> nil
    end
  end
end
