defmodule ReviewRelayWeb.SalesExportController do
  @moduledoc """
  `GET /api/sales/export?kind=daily|countries|platforms|products|funnel|installs|combined|payouts&<filters>`: the CSV of a sales
  view for the same filters as the pages (`from`, `to`, `granularity`, `compare`, `apps`, `store`, `country`,
  `platform`, `currency`). The filters are normalised and limited to the apps the user may access; money columns exist only for
  financial actors (and `payouts` is refused for everybody else) because `Sales.Export` builds on the access-checked
  metrics. Streamed in chunks (UTF-8 with BOM, CRLF), `no-store`, audited as `sales.exported`. No step-up: an export
  contains what the user may already see on screen.

  `RequestOrigin` lets every `GET` through, and the SameSite=Lax session cookie accompanies a cross-site top-level
  navigation. Because an export runs the heavy queries and writes an audit entry, it is only answered for the app's
  own pages (`Sec-Fetch-Site` `same-origin`, or `none` for a typed URL/bookmark, or no such header with no foreign
  `Origin`): a link on another site can neither trigger it nor fill the audit log.
  """
  use ReviewRelayWeb, :controller

  alias ReviewRelay.{Actor, Audit}
  alias ReviewRelay.Sales.{Access, Export}
  alias ReviewRelayWeb.I18n
  alias ReviewRelayWeb.SalesLive.State

  @bom "﻿"

  def export(conn, params) do
    case conn.assigns[:current_actor] do
      %Actor{kind: :user} = actor ->
        if ReviewRelayWeb.RequestInfo.same_origin?(conn) do
          run(conn, actor, params)
        else
          conn
          |> put_resp_header("cache-control", "no-store")
          |> put_status(403)
          |> text(
            I18n.tr(
              conn.assigns[:locale] || "de",
              "Websiteübergreifende Anfrage blockiert. Bitte den Export auf der Seite starten.",
              "Cross-site request blocked. Please start the export from the page."
            )
          )
        end

      _ ->
        conn |> put_status(401) |> text("Unauthorized")
    end
  end

  defp run(conn, actor, params) do
    locale = conn.assigns[:locale] || "de"
    kind = Enum.find(Export.kinds(), &(Atom.to_string(&1) == to_string(params["kind"] || "daily")))

    cond do
      is_nil(kind) ->
        conn |> put_status(400) |> text(I18n.tr(locale, "Unbekannte Exportart.", "Unknown export type."))

      Export.financial_kind?(kind) and not Access.financial?(actor) ->
        conn
        |> put_status(403)
        |> text(I18n.tr(locale, "Dafür fehlt die Berechtigung.", "You do not have permission for this export."))

      true ->
        filters = State.parse(params, actor, apps: State.accessible_apps(actor))

        case Export.csv_stream(actor, kind, filters) do
          {:ok, stream, filename} -> send_csv(conn, actor, kind, filters, stream, filename)
          {:error, error} -> conn |> put_status(422) |> text(I18n.error_message(error, locale))
        end
    end
  end

  defp send_csv(conn, actor, kind, filters, stream, filename) do
    Audit.log(actor.tenant_id, "sales.exported",
      entity_type: "sales_export",
      entity_id: Atom.to_string(kind),
      actor: actor,
      detail: %{
        kind: Atom.to_string(kind),
        from: Date.to_iso8601(filters.from),
        to: Date.to_iso8601(filters.to),
        apps: filters.app_ids,
        country: filters.country,
        platform: filters.platform,
        store: filters.store,
        currency: filters.currency,
        financial: Access.financial?(actor)
      }
    )

    conn =
      conn
      |> put_resp_content_type("text/csv", "utf-8")
      |> put_resp_header("content-disposition", ~s(attachment; filename="#{safe_filename(filename)}"))
      |> put_resp_header("cache-control", "no-store")
      |> send_chunked(200)

    case chunk(conn, @bom) do
      {:ok, conn} ->
        Enum.reduce_while(stream, conn, fn line, conn ->
          case chunk(conn, line) do
            {:ok, conn} -> {:cont, conn}
            {:error, _} -> {:halt, conn}
          end
        end)

      _ ->
        conn
    end
  end

  defp safe_filename(name), do: String.replace(to_string(name), ~r/[^A-Za-z0-9._-]/, "_")
end
