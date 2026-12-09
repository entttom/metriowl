defmodule MetriOwlWeb.Support.AttachmentController do
  @moduledoc """
  Images for the app (app key and installation secret as for every support endpoint):

  * `GET /api/v0/support/attachments/:id` – an image of the installation's own conversations. Foreign, internal and
    unknown attachments and paths that would leave the support directory are 404.
  * `GET /api/v0/support/announcements/:id/image` – the image of an announcement of the installation's app (not of a
    draft), 404 for everything else.

  The image is sent inline with its stored content type (only `image/jpeg` and `image/png`; anything else is a download
  as `application/octet-stream`), `X-Content-Type-Options: nosniff` and a CSP that allows nothing but the image itself,
  so even a wrong file could not run script.
  """
  use MetriOwlWeb, :controller

  alias MetriOwl.Support.{Announcements, AppConversations}
  alias MetriOwlWeb.Support.{AppAuth, Respond}

  @csp "default-src 'none'; img-src 'self'; style-src 'none'; sandbox"

  plug AppAuth, installation: true

  def show(conn, %{"id" => id}) do
    ctx = ctx(conn)

    case AppConversations.attachment(ctx, id) do
      {:ok, attachment, data} -> send_image(conn, data, attachment.content_type, attachment.id)
      {:error, code} -> Respond.error(conn, code)
    end
  end

  def announcement(conn, %{"id" => id}) do
    case Announcements.image(ctx(conn), id) do
      {:ok, announcement, data} ->
        type = if String.ends_with?(announcement.image_path, ".png"), do: "image/png", else: "image/jpeg"
        send_image(conn, data, type, announcement.id)

      {:error, code} ->
        Respond.error(conn, code)
    end
  end

  defp ctx(conn), do: Map.take(conn.assigns.support, [:tenant_id, :installation])

  defp send_image(conn, data, content_type, name) do
    {type, disposition, extension} =
      case content_type do
        "image/jpeg" -> {"image/jpeg", :inline, "jpg"}
        "image/png" -> {"image/png", :inline, "png"}
        _other -> {"application/octet-stream", :attachment, "bin"}
      end

    conn
    |> put_resp_header("cache-control", if(disposition == :inline, do: "private, max-age=3600", else: "no-store"))
    |> put_resp_header("x-content-type-options", "nosniff")
    |> put_resp_header("content-security-policy", @csp)
    |> send_download({:binary, data}, filename: "#{name}.#{extension}", content_type: type, disposition: disposition)
  end
end
