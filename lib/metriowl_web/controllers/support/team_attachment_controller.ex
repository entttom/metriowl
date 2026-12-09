defmodule MetriOwlWeb.Support.TeamAttachmentController do
  @moduledoc """
  `GET /api/support/attachments/:id` (session API): an image of a conversation for the team inbox. The attachment is
  read with the Ash policies of the signed-in user, so members only get images of apps they can access; images of
  blocked installations (`?hidden=1`) only for tenant admins. Unknown, foreign and hidden attachments and paths that
  would leave the support directory are 404. Headers as for the app endpoint: `nosniff` and a CSP that allows nothing
  but the image itself.

  `GET /api/support/announcements/:id/image` (`announcement/2`) serves the image of an announcement to members who can
  access its app (any status, so drafts can be previewed), with the same headers.
  """
  use MetriOwlWeb, :controller

  require Ash.Query

  alias MetriOwl.{Actor, Tenancy}
  alias MetriOwl.Support.{Attachment, Storage}

  @csp "default-src 'none'; img-src 'self'; style-src 'none'; sandbox"

  def show(conn, %{"id" => id} = params) do
    case conn.assigns[:current_actor] do
      %Actor{kind: :user} = actor ->
        with {:ok, attachment} <- read(actor, id, params["hidden"] == "1"),
             {:ok, data} <- Storage.read(actor.tenant_id, attachment.path) do
          send_image(conn, attachment, data)
        else
          _ -> conn |> put_status(404) |> text("Not found")
        end

      _ ->
        conn |> put_status(401) |> text("Unauthorized")
    end
  end

  @doc "`GET /api/support/announcements/:id/image`: the image of an announcement of an app the member can access."
  def announcement(conn, %{"id" => id}) do
    case conn.assigns[:current_actor] do
      %Actor{kind: :user} = actor ->
        with {:ok, announcement} <- MetriOwl.Support.Announcements.get(actor, id),
             path when is_binary(path) <- announcement.image_path,
             {:ok, data} <- Storage.read(actor.tenant_id, path) do
          content_type = if String.ends_with?(path, ".png"), do: "image/png", else: "image/jpeg"
          send_image(conn, %{id: announcement.id, content_type: content_type}, data)
        else
          _ -> conn |> put_status(404) |> text("Not found")
        end

      _ ->
        conn |> put_status(401) |> text("Unauthorized")
    end
  end

  defp read(actor, id, hidden?) do
    query = Attachment |> Ash.Query.for_read(:read, %{include_hidden: hidden?}, Tenancy.opts(actor))

    case query |> Ash.Query.filter(id == ^id) |> Ash.read_one() do
      {:ok, %Attachment{} = attachment} -> {:ok, attachment}
      _ -> :error
    end
  end

  defp send_image(conn, attachment, data) do
    {type, extension} =
      case attachment.content_type do
        "image/png" -> {"image/png", "png"}
        _ -> {"image/jpeg", "jpg"}
      end

    conn
    |> put_resp_header("cache-control", "private, max-age=3600")
    |> put_resp_header("x-content-type-options", "nosniff")
    |> put_resp_header("content-security-policy", @csp)
    |> send_download({:binary, data},
      filename: "#{attachment.id}.#{extension}",
      content_type: type,
      disposition: :inline
    )
  end
end
