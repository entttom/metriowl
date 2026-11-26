defmodule MetriOwlWeb.ProductAnalytics.ExportController do
  @moduledoc """
  `GET /api/usage/export?kind=daily|events|versions|os|features|retention&<filters>` (session API): the CSV of a
  product analytics view for the same filters as `/usage`, limited to the apps the user may access. UTF-8 with BOM,
  CRLF, `no-store`, audited as `product_analytics.exported`. Like the sales export it is only answered for requests
  from the app's own pages (`MetriOwlWeb.RequestInfo.same_origin?/1`).
  """
  use MetriOwlWeb, :controller

  alias MetriOwl.{Actor, Audit}
  alias MetriOwl.ProductAnalytics.{Export, Filters}
  alias MetriOwlWeb.I18n

  @bom "﻿"

  def export(conn, params) do
    locale = conn.assigns[:locale] || "de"

    case conn.assigns[:current_actor] do
      %Actor{kind: :user} = actor ->
        if MetriOwlWeb.RequestInfo.same_origin?(conn),
          do: run(conn, actor, params, locale),
          else:
            fail(
              conn,
              403,
              I18n.tr(
                locale,
                "Websiteübergreifende Anfrage blockiert. Bitte den Export auf der Seite starten.",
                "Cross-site request blocked. Please start the export from the page."
              )
            )

      _ ->
        conn |> put_status(401) |> text("Unauthorized")
    end
  end

  @doc """
  `GET /api/usage/export/raw?format=csv|json&<filters>`: raw events of the filtered range for admins (session and
  installation ids included), streamed in chunks, audited as `product_analytics.raw_exported`.
  """
  def raw(conn, params) do
    locale = conn.assigns[:locale] || "de"

    with %Actor{kind: :user} = actor <- conn.assigns[:current_actor],
         true <- MetriOwlWeb.RequestInfo.same_origin?(conn) do
      filters = MetriOwl.ProductAnalytics.Metrics.resolve(actor, Filters.parse(params))
      format = if params["format"] == "json", do: "json", else: "csv"

      case Export.raw_stream(actor, filters, format) do
        {:ok, stream, filename} ->
          Audit.log(actor.tenant_id, "product_analytics.raw_exported",
            entity_type: "product_analytics_export",
            entity_id: "raw",
            actor: actor,
            detail: %{
              format: format,
              from: Date.to_iso8601(filters.from),
              to: Date.to_iso8601(filters.to),
              app_id: filters.app_id
            }
          )

          conn =
            conn
            |> raw_content_type(format)
            |> put_resp_header("content-disposition", ~s(attachment; filename="#{safe_filename(filename)}"))
            |> put_resp_header("cache-control", "no-store")
            |> send_chunked(200)

          {:ok, conn} = if format == "csv", do: chunk(conn, @bom), else: {:ok, conn}

          Enum.reduce_while(stream, conn, fn line, conn ->
            case chunk(conn, line) do
              {:ok, conn} -> {:cont, conn}
              {:error, _} -> {:halt, conn}
            end
          end)

        {:error, :forbidden} ->
          fail(
            conn,
            403,
            I18n.tr(
              locale,
              "Nur Administratoren dürfen Rohdaten exportieren.",
              "Only administrators can export raw events."
            )
          )

        {:error, _} ->
          fail(conn, 404, I18n.tr(locale, "Nicht gefunden.", "Not found."))
      end
    else
      false ->
        fail(
          conn,
          403,
          I18n.tr(
            locale,
            "Websiteübergreifende Anfrage blockiert. Bitte den Export auf der Seite starten.",
            "Cross-site request blocked. Please start the export from the page."
          )
        )

      _ ->
        conn |> put_status(401) |> text("Unauthorized")
    end
  end

  defp raw_content_type(conn, "csv"), do: put_resp_content_type(conn, "text/csv", "utf-8")
  defp raw_content_type(conn, _json), do: put_resp_content_type(conn, "application/x-ndjson", "utf-8")

  defp run(conn, actor, params, locale) do
    filters = MetriOwl.ProductAnalytics.Metrics.resolve(actor, Filters.parse(params))
    kind = to_string(params["kind"] || "daily")

    case Export.rows(actor, kind, filters) do
      {:ok, rows, filename} ->
        Audit.log(actor.tenant_id, "product_analytics.exported",
          entity_type: "product_analytics_export",
          entity_id: kind,
          actor: actor,
          detail: %{
            kind: kind,
            from: Date.to_iso8601(filters.from),
            to: Date.to_iso8601(filters.to),
            app_id: filters.app_id
          }
        )

        conn
        |> put_resp_content_type("text/csv", "utf-8")
        |> put_resp_header("content-disposition", ~s(attachment; filename="#{safe_filename(filename)}"))
        |> put_resp_header("cache-control", "no-store")
        |> send_resp(200, [@bom | Export.encode(rows)])

      {:error, :unknown_kind} ->
        fail(conn, 400, I18n.tr(locale, "Unbekannte Exportart.", "Unknown export type."))

      {:error, :app_required} ->
        fail(conn, 400, I18n.tr(locale, "Bitte eine App auswählen.", "Please choose an app."))

      {:error, _} ->
        fail(conn, 404, I18n.tr(locale, "Nicht gefunden.", "Not found."))
    end
  end

  defp fail(conn, status, text),
    do: conn |> put_resp_header("cache-control", "no-store") |> put_status(status) |> text(text)

  defp safe_filename(name), do: String.replace(to_string(name), ~r/[^A-Za-z0-9._-]/, "_")
end
