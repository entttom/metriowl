defmodule MetriOwl.Support.Retention do
  @moduledoc """
  Retention of the support data (`MetriOwl.Workers.SupportMaintenance`, hourly per tenant, queue `maintenance`):

  1. **Conversations** whose last message is older than the retention period of the workspace (`support_settings` row
     with `app_id` NULL, `retention_days`, default 365, 7 to 3650) are deleted with their messages, attachments (rows
     and files), diagnostics and feedback hub entries. This applies to every status: resolved and inactive conversations
     alike. Deleted in batches of #{500}.
  2. **Registrations** (`support_installations`) that were not seen for the same period, have no conversation left and
     are not blocked are deleted (push tokens and announcement receipts go with them through the foreign keys). Blocked
     installations stay so the block keeps working.
  3. **Orphaned files:** files below `support/` without an attachment row and older than one day (left behind when an
     app, a connection or a conversation was deleted with its rows by the database cascade, or when a write failed)
     are deleted. The grace period protects files whose row is written right now.
  4. **Unused API uploads** (`MetriOwl.Support.Uploads`, `support/_uploads/<user>/`) older than one hour are deleted.

  `run/2` takes `now:` (a `DateTime`) so tests do not depend on the calendar. Statements are literal SQL with
  parameters and idempotent; a failed run is repeated by the next one.
  """

  alias MetriOwl.Insights.SQL
  alias MetriOwl.Intelligence.FeedbackHub
  alias MetriOwl.Support.Storage

  @default_days 365
  @batch 500
  @max_batches 40
  @orphan_grace_s 86_400

  @doc "Runs all steps for a tenant. Returns the counts of what was deleted."
  @spec run(String.t(), keyword()) :: map()
  def run(tenant_id, opts \\ []) do
    now = Keyword.get_lazy(opts, :now, &DateTime.utc_now/0)
    cutoff = DateTime.add(now, -retention_days(tenant_id) * 86_400, :second)

    conversations = expire_conversations(tenant_id, cutoff, 0, 0)
    installations = expire_installations(tenant_id, cutoff)
    files = sweep_files(tenant_id, now)
    uploads = MetriOwl.Support.Uploads.sweep(tenant_id, now)

    %{conversations: conversations, installations: installations, orphaned_files: files, uploads: uploads}
  end

  @doc "Retention period of the workspace in days."
  @spec retention_days(String.t()) :: pos_integer()
  def retention_days(tenant_id) do
    SQL.run(tenant_id, fn ->
      case MetriOwl.Repo.query!("SELECT retention_days FROM support_settings WHERE app_id IS NULL LIMIT 1") do
        %{rows: [[days]]} when is_integer(days) -> days
        _ -> @default_days
      end
    end)
  end

  defp expire_conversations(_tenant_id, _cutoff, total, @max_batches), do: total

  defp expire_conversations(tenant_id, cutoff, total, batch) do
    {ids, paths, feedback_ids} =
      SQL.run(tenant_id, fn ->
        rows =
          MetriOwl.Repo.query!(
            "SELECT id, feedback_item_id FROM support_conversations WHERE last_message_at < $1 ORDER BY last_message_at LIMIT $2",
            [cutoff, @batch]
          )
          |> SQL.rows()

        ids = Enum.map(rows, & &1["id"])

        if ids == [] do
          {[], [], []}
        else
          paths =
            MetriOwl.Repo.query!(
              """
              SELECT a.path AS value FROM support_attachments a
              JOIN support_messages m ON m.id = a.message_id WHERE m.conversation_id = ANY($1::text[])
              """,
              [ids]
            )
            |> SQL.rows()
            |> Enum.map(& &1["value"])

          # The foreign keys cascade to messages and attachments.
          MetriOwl.Repo.query!("DELETE FROM support_conversations WHERE id = ANY($1::text[])", [ids])
          {ids, paths, rows |> Enum.map(& &1["feedback_item_id"]) |> Enum.filter(&is_binary/1)}
        end
      end)

    Storage.delete_files(tenant_id, paths)
    FeedbackHub.delete_system_feedback(tenant_id, feedback_ids)

    case length(ids) do
      0 -> total
      n when n < @batch -> total + n
      n -> expire_conversations(tenant_id, cutoff, total + n, batch + 1)
    end
  end

  defp expire_installations(tenant_id, cutoff) do
    SQL.run(tenant_id, fn ->
      MetriOwl.Repo.query!(
        """
        DELETE FROM support_installations i
        WHERE i.last_seen_at < $1 AND i.blocked_at IS NULL
          AND NOT EXISTS (SELECT 1 FROM support_conversations c WHERE c.installation_ref = i.id)
        RETURNING i.id AS value
        """,
        [cutoff]
      )
      |> SQL.rows()
      |> length()
    end)
  end

  defp sweep_files(tenant_id, now) do
    limit = DateTime.to_unix(now) - @orphan_grace_s

    case Storage.list_files(tenant_id) do
      [] ->
        0

      files ->
        referenced =
          SQL.run(tenant_id, fn ->
            MetriOwl.Repo.query!("SELECT path AS value FROM support_attachments")
            |> SQL.rows()
            |> MapSet.new(& &1["value"])
          end)

        orphans = for {path, mtime} <- files, mtime < limit, not MapSet.member?(referenced, path), do: path
        Storage.delete_files(tenant_id, orphans)
    end
  end
end
