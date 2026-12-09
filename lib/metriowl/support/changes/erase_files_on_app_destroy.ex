defmodule MetriOwl.Support.Changes.EraseFilesOnAppDestroy do
  @moduledoc """
  Change of the destroy action of `MetriOwl.Reviews.App`: the database cascade removes the support rows of a deleted
  app (installations, conversations, messages, attachments, announcements, push credentials and tokens), but not the
  attachment files and the images of announcements. This change reads the file
  paths before the delete and removes the files once the delete committed. Files of apps deleted by other means (a
  connection removal, a cascade, a failed run) are caught by the retention job (`MetriOwl.Support.Retention`).
  """
  use Ash.Resource.Change

  alias MetriOwl.Insights.SQL
  alias MetriOwl.Support.Storage

  @impl true
  def change(changeset, _opts, _context) do
    changeset
    |> Ash.Changeset.before_action(fn changeset ->
      case tenant_id(changeset) do
        nil ->
          changeset

        tenant_id ->
          Ash.Changeset.put_context(changeset, :support_paths, {tenant_id, paths(tenant_id, changeset.data.id)})
      end
    end)
    |> Ash.Changeset.after_transaction(fn changeset, result ->
      with {:ok, _record} <- result,
           {tenant_id, paths} <- changeset.context[:support_paths] do
        Storage.delete_files(tenant_id, paths)
      end

      result
    end)
  end

  @impl true
  def atomic(changeset, opts, context), do: {:ok, change(changeset, opts, context)}

  defp tenant_id(%{tenant: prefix}) when is_binary(prefix), do: MetriOwl.Tenancy.tenant_id_from_prefix(prefix)
  defp tenant_id(_), do: nil

  defp paths(tenant_id, app_id) do
    SQL.run(tenant_id, fn ->
      MetriOwl.Repo.query!(
        """
        SELECT path AS value FROM support_attachments WHERE app_id = $1
        UNION ALL
        SELECT image_path AS value FROM support_announcements WHERE app_id = $1 AND image_path IS NOT NULL
        """,
        [app_id]
      )
      |> SQL.rows()
      |> Enum.map(& &1["value"])
    end)
  end
end
