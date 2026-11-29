defmodule MetriOwl.Reviews.HandoffAttachments do
  @moduledoc """
  Attachments of support hand-off submissions (shared by `MetriOwlWeb.HandoffAttachmentController` and the API).
  The submission must belong to a review the actor can read, the file must lie under
  `tenant-files/<tenant>/handoff`, be a regular file and at most 8 MB. Only png/jpeg/webp/pdf keep their content type;
  everything else is served as `application/octet-stream`.
  """

  require Logger

  alias MetriOwl.Actor
  alias MetriOwl.Reviews.{Context, Records}

  @max_bytes 8 * 1024 * 1024
  @types ~w(image/png image/jpeg image/webp application/pdf)

  def max_bytes, do: @max_bytes

  @doc """
  `{:ok, %{review_id, name, content_type, body}}` or `:error` (missing, no access, outside the tenant root, too
  large). With `review_id:` the submission must belong to that review.
  """
  def fetch(%Actor{} = actor, submission_id, opts \\ []) do
    with %{attachment_path: path, handoff: %{review_id: review_id}} = submission when is_binary(path) <-
           Context.submission(actor.tenant_id, submission_id),
         true <- opts[:review_id] in [nil, review_id],
         {:ok, _review} <- Records.review_for(actor, review_id),
         {:ok, file} <- safe_path(actor.tenant_id, path),
         {:ok, body} <- read(file) do
      {:ok,
       %{
         review_id: review_id,
         name: submission.attachment_name || "attachment",
         content_type: content_type(submission.attachment_content_type),
         body: body
       }}
    else
      _ -> :error
    end
  end

  @doc "The served content type: one of the allowed types, else `application/octet-stream`."
  def content_type(type) when type in @types, do: type
  def content_type(_type), do: "application/octet-stream"

  # Regular files up to 8 MB only; `file` is already confined to the tenant root.
  defp read(file) do
    path = String.to_charlist(file)

    case :file.read_file_info(path) do
      {:ok, info} when elem(info, 1) <= @max_bytes and elem(info, 2) == :regular -> :file.read_file(path)
      _ -> :error
    end
  end

  defp safe_path(tenant_id, path) do
    root = Path.expand(Path.join(MetriOwl.Env.tenant_files_dir(tenant_id), "handoff"))
    file = Path.expand(path)

    if String.starts_with?(file, root <> "/") do
      {:ok, file}
    else
      Logger.warning("[handoff] rejected attachment path outside tenant root")
      :error
    end
  end
end
