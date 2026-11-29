defmodule MetriOwlWeb.HandoffAttachmentController do
  @moduledoc """
  `GET /api/reviews/handoff/attachment/:submission_id` (`src/app/api/reviews/handoff/attachment/[submissionId]/route.ts`):
  downloads a support hand-off attachment of a review the user can access. The checks (tenant root, 8 MB, allowed
  content types png/jpeg/webp/pdf, else octet-stream) live in `MetriOwl.Reviews.HandoffAttachments`; the answer is
  always an attachment with `nosniff` and `private, no-store`.
  """
  use MetriOwlWeb, :controller

  alias MetriOwl.Actor
  alias MetriOwl.Reviews.HandoffAttachments

  def show(conn, %{"submission_id" => id}) do
    case conn.assigns[:current_actor] do
      %Actor{kind: :user} = actor -> download(conn, actor, id)
      _ -> conn |> put_status(401) |> text("Unauthorized")
    end
  end

  defp download(conn, actor, id) do
    case HandoffAttachments.fetch(actor, id) do
      {:ok, attachment} ->
        conn
        |> attachment_type(attachment.content_type)
        |> put_resp_header("content-disposition", content_disposition(attachment.name))
        |> put_resp_header("cache-control", "private, no-store")
        |> put_resp_header("x-content-type-options", "nosniff")
        |> send_attachment(attachment.body)

      :error ->
        conn |> put_status(404) |> text("Not found")
    end
  end

  # Always an attachment download (content-disposition) with nosniff and a fixed allow-list of content types.
  defp send_attachment(conn, body) do
    conn = send_chunked(conn, 200)

    case chunk(conn, body) do
      {:ok, conn} -> conn
      {:error, _} -> conn
    end
  end

  # Only these types are served as such; everything else is a download.
  defp attachment_type(conn, "image/png"), do: put_resp_content_type(conn, "image/png", nil)
  defp attachment_type(conn, "image/jpeg"), do: put_resp_content_type(conn, "image/jpeg", nil)
  defp attachment_type(conn, "image/webp"), do: put_resp_content_type(conn, "image/webp", nil)
  defp attachment_type(conn, "application/pdf"), do: put_resp_content_type(conn, "application/pdf", nil)
  defp attachment_type(conn, _other), do: put_resp_content_type(conn, "application/octet-stream", nil)

  defp content_disposition(name) do
    safe = name |> String.replace(~r/[\r\n"\\]/, "_") |> String.slice(0, 180)
    safe = if safe == "", do: "attachment", else: safe

    ~s(attachment; filename="#{safe}"; filename*=UTF-8''#{URI.encode(String.slice(name, 0, 240), &URI.char_unreserved?/1)})
  end
end
