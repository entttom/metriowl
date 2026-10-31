defmodule RevadraWeb.HandoffAttachmentController do
  @moduledoc """
  `GET /api/reviews/handoff/attachment/:submission_id` (`src/app/api/reviews/handoff/attachment/[submissionId]/route.ts`):
  downloads a support hand-off attachment of a review the user can access. The file must lie under
  `tenant-files/<tenant>/handoff`, be at most 8 MB; only png/jpeg/webp/pdf keep their type (else octet-stream);
  `nosniff`, `private, no-store`.
  """
  use RevadraWeb, :controller

  alias Revadra.Actor
  alias Revadra.Reviews.{Context, Records}

  @max_bytes 8 * 1024 * 1024
  @allowed_types ~w(image/png image/jpeg image/webp application/pdf)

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
         {:ok, %File.Stat{type: :regular, size: size}} when size <= @max_bytes <- File.stat(file) do
      type = if submission.attachment_content_type in @allowed_types, do: submission.attachment_content_type, else: "application/octet-stream"

      conn
      |> put_resp_content_type(type, nil)
      |> put_resp_header("content-disposition", content_disposition(submission.attachment_name || "attachment"))
      |> put_resp_header("cache-control", "private, no-store")
      |> put_resp_header("x-content-type-options", "nosniff")
      |> send_file(200, file)
    else
      _ -> conn |> put_status(404) |> text("Not found")
    end
  end

  defp safe_path(tenant_id, path) do
    root = Path.expand(Path.join(Revadra.Env.tenant_files_dir(tenant_id), "handoff"))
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
