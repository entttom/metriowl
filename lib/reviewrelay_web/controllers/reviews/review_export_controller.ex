defmodule ReviewRelayWeb.ReviewExportController do
  @moduledoc """
  `GET /api/reviews/export` (`src/app/api/reviews/export/route.ts`): streams the filtered work queue as CSV (BOM,
  quoted cells, CRLF) or JSON. The ordered id list is taken once; full rows are loaded in chunks of 500. Audited as
  `reviews.exported`; responses are `no-store`.
  """
  use ReviewRelayWeb, :controller

  alias ReviewRelay.Actor
  alias ReviewRelay.Reviews.{Export, Records, WorkQueue}

  def export(conn, params) do
    case conn.assigns[:current_actor] do
      %Actor{kind: :user} = actor -> stream(conn, actor, params)
      _ -> conn |> put_status(401) |> text("Unauthorized")
    end
  end

  defp stream(conn, actor, params) do
    locale = conn.assigns[:locale] || "de"
    format = if params["format"] == "json", do: "json", else: "csv"
    scope = WorkQueue.parse_scope(params["scope"] || "all")
    filters = params |> WorkQueue.parse_params(locale) |> Map.put(:scope, scope)
    exported_at = DateTime.utc_now()
    ids = WorkQueue.export_ids(actor, filters)

    ReviewRelay.Audit.log(actor.tenant_id, "reviews.exported",
      entity_type: "review_export",
      user_id: actor.user_id,
      actor: Records.actor_label(actor),
      detail: %{format: format, count: length(ids), filters: Map.drop(params, ["_csrf_token"])}
    )

    stamp = Export.stamp(exported_at)
    extension = if format == "json", do: "json", else: "csv"

    conn =
      conn
      |> content_type(format)
      |> put_resp_header("content-disposition", ~s(attachment; filename="reviewrelay-reviews-#{stamp}.#{extension}"))
      |> put_resp_header("cache-control", "no-store")
      |> send_chunked(200)

    rows = WorkQueue.export_stream(actor, ids)

    if format == "json",
      do: send_json(conn, rows, DateTime.to_iso8601(exported_at), length(ids)),
      else: send_csv(conn, rows)
  end

  defp content_type(conn, "json"), do: put_resp_content_type(conn, "application/json", "utf-8")
  defp content_type(conn, _csv), do: put_resp_content_type(conn, "text/csv", "utf-8")

  defp send_csv(conn, rows) do
    case chunk(conn, Export.csv_header()) do
      {:ok, conn} ->
        Enum.reduce_while(rows, conn, fn review, conn ->
          case chunk(conn, Export.csv_line(review)) do
            {:ok, conn} -> {:cont, conn}
            {:error, _} -> {:halt, conn}
          end
        end)

      _ ->
        conn
    end
  end

  defp send_json(conn, rows, exported_at, count) do
    case chunk(conn, Export.json_prefix(exported_at, count)) do
      {:ok, conn} -> send_json_rows(conn, rows)
      _ -> conn
    end
  end

  defp send_json_rows(conn, rows) do
    {conn, _first} =
      Enum.reduce_while(rows, {conn, true}, fn review, {conn, first?} ->
        case chunk(conn, Export.json_row(review, first?)) do
          {:ok, conn} -> {:cont, {conn, false}}
          {:error, _} -> {:halt, {conn, false}}
        end
      end)

    case chunk(conn, Export.json_suffix()) do
      {:ok, conn} -> conn
      _ -> conn
    end
  end
end
