defmodule MetriOwl.ProductAnalytics.Privacy do
  @moduledoc """
  Deletion on request (admins, audited):

  * `erase_installation/3` – every raw event, session and the installation row of one installation id of an app
    (a user who reset the id in the app and asks for deletion of the old one, a data subject request). Aggregates
    contain no installation ids and stay. The audit entry stores only a digest prefix of the id.
  * `erase_app/2` – every analytics row of an app (raw and aggregated), e.g. before an app is handed over. Keys stay.

  The admin check runs first; the deletion itself is system work in the tenant schema. Both functions also call
  `MetriOwl.Support.Privacy` (area `support`), so the registration, conversations, messages, attachments, push tokens
  and announcement receipts of the same installation or app go in the same step; its counts are returned under
  `:support` (`erase_installation/3`) and written to the audit entry.
  """

  import MetriOwl.ProductAnalytics.SQLMacros

  alias MetriOwl.{Actor, Audit, Support, UserError}
  alias MetriOwl.Insights.SQL
  alias MetriOwl.ProductAnalytics.{Config, Query}

  @installation ~r/^[A-Za-z0-9_-]{8,64}$/

  @doc """
  Deletes the data of one installation id, including the error reports of its sessions.
  `{:ok, %{events, sessions, installations, errors, support}}` (`support`: counts of `MetriOwl.Support.Privacy`) or
  `{:error, UserError}`.
  """
  def erase_installation(%Actor{} = actor, app_id, installation_id) do
    id = installation_id |> to_string() |> String.trim() |> String.downcase()

    with :ok <- Config.require_admin(actor),
         %{} <- Query.accessible_app(actor, to_string(app_id)) || {:error, app_not_found()},
         true <- Regex.match?(@installation, id) || {:error, invalid_id()} do
      counts =
        SQL.run(actor.tenant_id, fn ->
          errors =
            sql(
              """
              DELETE FROM pa_errors x USING pa_sessions s
              WHERE x.app_id = $1 AND s.app_id = $1 AND s.installation_id = $2 AND x.session_id = s.session_id
              RETURNING 1
              """,
              [app_id, id]
            )

          events =
            sql("DELETE FROM pa_events WHERE app_id = $1 AND installation_id = $2 RETURNING 1", [app_id, id])

          sessions =
            sql("DELETE FROM pa_sessions WHERE app_id = $1 AND installation_id = $2 RETURNING 1", [app_id, id])

          installations =
            sql("DELETE FROM pa_installations WHERE app_id = $1 AND installation_id = $2 RETURNING 1", [app_id, id])

          %{
            events: length(events),
            sessions: length(sessions),
            installations: length(installations),
            errors: length(errors)
          }
        end)

      counts = Map.put(counts, :support, Support.Privacy.erase_installation(actor.tenant_id, app_id, id))

      Audit.log(actor.tenant_id, "product_analytics.installation_erased",
        entity_type: "app",
        entity_id: app_id,
        detail: Map.put(counts, :installation_digest, MetriOwl.Crypto.sha256_hex(id) |> binary_part(0, 12)),
        actor: actor
      )

      {:ok, counts}
    end
  end

  @doc "Deletes all analytics data (raw and aggregated) of an app. `{:ok, rows}` or `{:error, UserError}`."
  def erase_app(%Actor{} = actor, app_id) do
    with :ok <- Config.require_admin(actor),
         %{} <- Query.accessible_app(actor, to_string(app_id)) || {:error, app_not_found()} do
      rows =
        SQL.run(actor.tenant_id, fn ->
          [
            sql("DELETE FROM pa_events WHERE app_id = $1 RETURNING 1", [app_id]),
            sql("DELETE FROM pa_sessions WHERE app_id = $1 RETURNING 1", [app_id]),
            sql("DELETE FROM pa_installations WHERE app_id = $1 RETURNING 1", [app_id]),
            sql("DELETE FROM pa_daily_rollups WHERE app_id = $1 RETURNING 1", [app_id]),
            sql("DELETE FROM pa_daily_event_rollups WHERE app_id = $1 RETURNING 1", [app_id]),
            sql("DELETE FROM pa_feature_daily WHERE app_id = $1 RETURNING 1", [app_id]),
            sql("DELETE FROM pa_retention_cohorts WHERE app_id = $1 RETURNING 1", [app_id]),
            sql("DELETE FROM pa_errors WHERE app_id = $1 RETURNING 1", [app_id]),
            sql("DELETE FROM pa_daily_salts WHERE app_id = $1 RETURNING 1", [app_id])
          ]
          |> Enum.map(&length/1)
          |> Enum.sum()
        end)

      support = Support.Privacy.erase_app(actor.tenant_id, app_id)

      Audit.log(actor.tenant_id, "product_analytics.app_data_erased",
        entity_type: "app",
        entity_id: app_id,
        detail: %{rows: rows, support: support},
        actor: actor
      )

      {:ok, rows}
    end
  end

  defp app_not_found, do: UserError.new("App nicht gefunden.", "App not found.")

  defp invalid_id,
    do:
      UserError.new(
        "Installationskennung: 8–64 Zeichen A–Z, a–z, 0–9, _ oder -.",
        "Installation id: 8–64 characters A–Z, a–z, 0–9, _ or -."
      )
end
