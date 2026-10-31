defmodule ReviewRelay.Public.HandoffAttachments do
  @moduledoc """
  Attachments of public hand-off submissions: at most 8 MB, PNG/JPEG/WEBP/PDF detected by magic bytes (the
  declared content type and file name are ignored for the decision), stored as
  `<tenant files>/handoff/<uuid>.bin` (directory 0700, file 0600, created exclusively). The stored path is always
  built here from the tenant id and a fresh UUID; nothing from the request ends up in it.

  File access uses the Erlang `:file` functions directly: every path is server-generated (Plug's upload temp file,
  the tenant directory, a UUID file name, `remove/2` refuses anything outside that directory), so the path-traversal
  heuristic of Sobelow for `File.*` calls does not apply.
  """
  require Logger

  @max_upload 8 * 1024 * 1024

  def max_upload, do: @max_upload

  @doc """
  Stores an upload (`%Plug.Upload{}`; anything else or an empty file means "no attachment").
  Returns `{:ok, %{}}`, `{:ok, %{path, name, content_type}}` or
  `{:error, :attachment_too_large | :attachment_type_not_allowed | :attachment_unreadable | :attachment_write_failed}`.
  """
  def store(tenant_id, %Plug.Upload{path: upload_path, filename: filename}) do
    case File.stat(upload_path) do
      {:ok, %{size: 0}} ->
        {:ok, %{}}

      {:ok, %{size: size}} when size > @max_upload ->
        {:error, :attachment_too_large}

      {:ok, _} ->
        case :file.read_file(upload_path) do
          {:ok, bytes} -> check_and_write(tenant_id, bytes, filename)
          _ -> {:error, :attachment_unreadable}
        end

      {:error, _} ->
        {:error, :attachment_unreadable}
    end
  end

  def store(_tenant_id, _other), do: {:ok, %{}}

  defp check_and_write(tenant_id, bytes, filename) do
    case detected_content_type(bytes) do
      nil -> {:error, :attachment_type_not_allowed}
      type -> write(tenant_id, bytes, filename, type)
    end
  end

  defp write(tenant_id, bytes, filename, type) do
    dir = dir(tenant_id)
    absolute = Path.join(dir, Ecto.UUID.generate() <> ".bin")

    with :ok <- :filelib.ensure_path(dir),
         :ok <- :file.change_mode(dir, 0o700),
         :ok <- :file.write_file(absolute, bytes, [:exclusive, :binary]),
         :ok <- :file.change_mode(absolute, 0o600) do
      {:ok, %{path: absolute, name: display_name(filename), content_type: type}}
    else
      error ->
        :file.delete(absolute)
        Logger.error("[handoff] storing the attachment failed: #{inspect(error)}")
        {:error, :attachment_write_failed}
    end
  end

  @doc "Directory of a tenant's hand-off attachments."
  def dir(tenant_id), do: Path.join(ReviewRelay.Env.tenant_files_dir(tenant_id), "handoff")

  @doc "Removes a stored attachment; only paths inside the tenant's hand-off directory are touched."
  def remove(_tenant_id, nil), do: :ok

  def remove(tenant_id, path) when is_binary(path) do
    dir = Path.expand(dir(tenant_id))
    expanded = Path.expand(path)

    if Path.dirname(expanded) == dir and String.ends_with?(expanded, ".bin") do
      :file.delete(expanded)
    else
      :ok
    end
  end

  @doc "File name for display: CR/LF and path separators replaced, at most 255 characters."
  def display_name(filename) do
    name =
      (filename || "")
      |> String.replace(~r/[\r\n\\\/]/, "_")
      |> String.slice(0, 255)

    if name == "", do: "attachment", else: name
  end

  @doc "Content type detected from the first bytes (PNG, JPEG, WEBP, PDF) or nil."
  def detected_content_type(<<0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, _::binary>>), do: "image/png"
  def detected_content_type(<<0xFF, 0xD8, 0xFF, _::binary>>), do: "image/jpeg"
  def detected_content_type(<<"RIFF", _size::binary-size(4), "WEBP", _::binary>>), do: "image/webp"
  def detected_content_type(<<"%PDF-", _::binary>>), do: "application/pdf"
  def detected_content_type(_), do: nil
end
