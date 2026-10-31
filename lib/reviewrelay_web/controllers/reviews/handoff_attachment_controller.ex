defmodule ReviewRelayWeb.HandoffAttachmentController do
  @moduledoc """
  `GET /api/reviews/handoff/attachment/:submission_id` (`src/app/api/reviews/handoff/attachment/[submissionId]/route.ts`):
  downloads a support hand-off attachment of a review the user can access. The file must lie under
  `tenant-files/<tenant>/handoff`, be at most 8 MB; only png/jpeg/webp/pdf keep their type (else octet-stream);
  `nosniff`, `private, no-store`.
  """
  use ReviewRelayWeb, :controller

  alias ReviewRelay.Actor
  alias ReviewRelay.Reviews.{Context, Records}

  @max_bytes 8 * 1024 * 1024

  def show(conn, %{"submission_id" => id}) do
    case conn.assigns[:current_actor] do
      %Actor{kind: :user} = actor -> download(conn, actor, id)
      _ -> conn |> put_status(401) |> text("Unauthorized")
    end
  end

  defp download(conn, actor, id) do
    with %{attachment_path: path, handoff: %{review_id: review_id}} = submission when is_binary(path) <-
           Context.submission(actor.tenant_id, id),
         {:ok, _review} <- Records.review_for(actor, review_id),
         {:ok, file} <- safe_path(actor.tenant_id, path),
         {:ok, body} <- read_attachment(file) do
      conn
      |> attachment_type(submission.attachment_content_type)
      |> put_resp_header("content-disposition", content_disposition(submission.attachment_name || "attachment"))
      |> put_resp_header("cache-control", "private, no-store")
      |> put_resp_header("x-content-type-options", "nosniff")
      |> send_attachment(body)
    else
      _ -> conn |> put_status(404) |> text("Not found")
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

  # `file` is already confined to tenant-files/<tenant>/handoff by safe_path/2. Regular files up to 8 MB only.
  defp read_attachment(file) do
    path = String.to_charlist(file)

    case :file.read_file_info(path) do
      {:ok, info} when elem(info, 1) <= @max_bytes and elem(info, 2) == :regular -> :file.read_file(path)
      _ -> :error
    end
  end

  defp safe_path(tenant_id, path) do
    root = Path.expand(Path.join(ReviewRelay.Env.tenant_files_dir(tenant_id), "handoff"))
    file = Path.expand(path)

    if String.starts_with?(file, root <> "/") do
      {:ok, file}
    else
      require Logger
      Logger.warning("[handoff] rejected attachment path outside tenant root")
      :error
    end
  end

  defp content_disposition(name) do
    safe = name |> String.replace(~r/[\r\n"\\]/, "_") |> String.slice(0, 180)
    safe = if safe == "", do: "attachment", else: safe

    ~s(attachment; filename="#{safe}"; filename*=UTF-8''#{URI.encode(String.slice(name, 0, 240), &URI.char_unreserved?/1)})
  end
end
