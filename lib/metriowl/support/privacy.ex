defmodule MetriOwl.Support.Privacy do
  @moduledoc """
  Deletion of support data together with the usage data (interface for `MetriOwl.ProductAnalytics.Privacy`, which
  calls it from `erase_installation/3` and `erase_app/2` after its own admin check, so both go in one step):

  * `erase_installation/3` – the registration of one installation of an app with everything below it:
    conversations, messages, attachments (rows and files), push tokens and announcement receipts (these hang below the
    installation and go with it through the foreign keys), and the feedback hub entries of its conversations.
  * `erase_app/2` – the same for every installation of an app. The support settings of the app stay (they are
    configuration, not personal data); they go with the app itself.

  System work: the caller has verified the actor. The ids are matched like the usage analytics does (trimmed,
  lower-case installation ids).
  """

  alias MetriOwl.Insights.SQL
  alias MetriOwl.Intelligence.FeedbackHub
  alias MetriOwl.Support.Storage

  @installation ~r/^[A-Za-z0-9_-]{8,64}$/

  @type counts :: %{
          installations: non_neg_integer(),
          conversations: non_neg_integer(),
          messages: non_neg_integer(),
          attachments: non_neg_integer(),
          push_tokens: non_neg_integer(),
          announcement_receipts: non_neg_integer(),
          feedback_items: non_neg_integer()
        }

  @doc "Deletes the support data of one installation id of an app. Returns the counts of what was removed."
  @spec erase_installation(String.t(), String.t(), String.t()) :: counts()
  def erase_installation(tenant_id, app_id, installation_id) when is_binary(tenant_id) and is_binary(app_id) do
    id = installation_id |> to_string() |> String.trim() |> String.downcase()
    if Regex.match?(@installation, id), do: erase(tenant_id, app_id, id), else: empty()
  end

  @doc "Deletes the support data of every installation of an app. Returns the counts of what was removed."
  @spec erase_app(String.t(), String.t()) :: counts()
  def erase_app(tenant_id, app_id) when is_binary(tenant_id) and is_binary(app_id), do: erase(tenant_id, app_id, nil)

  # `$2` is the installation id, or NULL for every installation of the app. Every statement is a literal.
  defp erase(tenant_id, app_id, installation_id) do
    params = [app_id, installation_id]

    {counts, paths, feedback_ids} =
      SQL.run(tenant_id, fn ->
        feedback_ids =
          values(
            MetriOwl.Repo.query!(
              """
              SELECT c.feedback_item_id AS value FROM support_conversations c
              JOIN support_installations i ON i.id = c.installation_ref
              WHERE i.app_id = $1 AND ($2::text IS NULL OR i.installation_id = $2) AND c.feedback_item_id IS NOT NULL
              """,
              params
            )
          )

        paths =
          values(
            MetriOwl.Repo.query!(
              """
              SELECT a.path AS value FROM support_attachments a
              JOIN support_messages m ON m.id = a.message_id
              JOIN support_conversations c ON c.id = m.conversation_id
              JOIN support_installations i ON i.id = c.installation_ref
              WHERE i.app_id = $1 AND ($2::text IS NULL OR i.installation_id = $2)
              """,
              params
            )
          )

        conversations =
          count(
            MetriOwl.Repo.query!(
              """
              SELECT count(*) FROM support_conversations c JOIN support_installations i ON i.id = c.installation_ref
              WHERE i.app_id = $1 AND ($2::text IS NULL OR i.installation_id = $2)
              """,
              params
            )
          )

        messages =
          count(
            MetriOwl.Repo.query!(
              """
              SELECT count(*) FROM support_messages m
              JOIN support_conversations c ON c.id = m.conversation_id
              JOIN support_installations i ON i.id = c.installation_ref
              WHERE i.app_id = $1 AND ($2::text IS NULL OR i.installation_id = $2)
              """,
              params
            )
          )

        push_tokens =
          count(
            MetriOwl.Repo.query!(
              """
              SELECT count(*) FROM support_push_tokens t JOIN support_installations i ON i.id = t.installation_ref
              WHERE i.app_id = $1 AND ($2::text IS NULL OR i.installation_id = $2)
              """,
              params
            )
          )

        receipts =
          count(
            MetriOwl.Repo.query!(
              """
              SELECT count(*) FROM support_announcement_receipts r
              JOIN support_installations i ON i.id = r.installation_ref
              WHERE i.app_id = $1 AND ($2::text IS NULL OR i.installation_id = $2)
              """,
              params
            )
          )

        # The foreign keys cascade to conversations, messages, attachments, push tokens and announcement receipts.
        installations =
          MetriOwl.Repo.query!(
            """
            DELETE FROM support_installations i
            WHERE i.app_id = $1 AND ($2::text IS NULL OR i.installation_id = $2) RETURNING i.id AS value
            """,
            params
          )
          |> values()
          |> length()

        counts = %{
          installations: installations,
          conversations: conversations,
          messages: messages,
          attachments: length(paths),
          push_tokens: push_tokens,
          announcement_receipts: receipts
        }

        {counts, paths, feedback_ids}
      end)

    Storage.delete_files(tenant_id, paths)
    Map.put(counts, :feedback_items, FeedbackHub.delete_system_feedback(tenant_id, feedback_ids))
  end

  defp values(result), do: result |> SQL.rows() |> Enum.map(& &1["value"])

  defp count(result), do: SQL.scalar(result)

  defp empty,
    do: %{
      installations: 0,
      conversations: 0,
      messages: 0,
      attachments: 0,
      push_tokens: 0,
      announcement_receipts: 0,
      feedback_items: 0
    }
end
