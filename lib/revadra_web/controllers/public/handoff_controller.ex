defmodule RevadraWeb.Public.HandoffController do
  @moduledoc """
  `POST /api/public/handoff/:tenant/:token` – multipart submission of the public help page (port of the Node.js
  route). No login; the request-origin check of the `:session_api` pipeline applies.

  * request > 9 MB → 413 "Payload too large"; unknown/disabled tenant → 404 "Not found";
    unknown, expired or closed link → 410 "Link expired"
  * attachment (optional) ≤ 8 MB, PNG/JPEG/WEBP/PDF detected by magic bytes (the declared type is ignored), stored
    as `<tenant files>/handoff/<uuid>.bin` with mode 0600
  * otherwise a 303 back to the help page with a flash message (`Referrer-Policy: no-referrer`, no-store)
  """
  use RevadraWeb, :controller

  require Logger
  alias Revadra.Public.SupportHandoffs

  @max_upload 8 * 1024 * 1024
  @max_request 9 * 1024 * 1024

  def submit(conn, %{"tenant" => slug, "token" => token} = params) do
    with {:length, true} <- {:length, RevadraWeb.Public.APIHelpers.content_length(conn) <= @max_request},
         {:tenant, %{id: tenant_id}} <- {:tenant, enabled_tenant(slug)},
         {:link, %{} = handoff} <- {:link, SupportHandoffs.by_token(tenant_id, token)},
         {:available, true} <- {:available, not SupportHandoffs.unavailable?(handoff)} do
      process(conn, tenant_id, slug, token, params)
    else
      {:length, _} -> plain(conn, 413, "Payload too large")
      {:tenant, _} -> plain(conn, 404, "Not found")
      _ -> plain(conn, 410, "Link expired")
    end
  end

  defp process(conn, tenant_id, slug, token, params) do
    case store_attachment(tenant_id, params["attachment"]) do
      {:ok, attachment} ->
        input = %{
          details: field(params["details"]),
          email: field(params["email"]),
          device: field(params["device"]),
          app_version: field(params["appVersion"]),
          attachment_path: attachment[:path],
          attachment_name: attachment[:name],
          attachment_content_type: attachment[:content_type]
        }

        case SupportHandoffs.submit(tenant_id, token, input) do
          {:ok, %{code: code}} ->
            back(
              conn,
              slug,
              token,
              :info,
              dgettext("public", "Thank you. Your information was submitted under %{code}.", code: code)
            )

          {:error, reason} ->
            remove_quietly(attachment[:path])
            Logger.warning("[handoff] public submission rejected: #{inspect(reason)}")
            back(conn, slug, token, :error, error_message(reason))
        end

      {:error, reason} ->
        back(conn, slug, token, :error, error_message(reason))
    end
  end

  defp error_message(reason) when reason in [:attachment_too_large],
    do: dgettext("public", "The attachment is larger than 8 MB.")

  defp error_message(:attachment_type_not_allowed), do: dgettext("public", "This file type is not allowed.")

  defp error_message(reason) when reason in [:rate_limit, :submission_limit],
    do: dgettext("public", "Too many submissions in a short time. Please try again later.")

  defp error_message(_), do: dgettext("public", "The information could not be saved.")

  defp store_attachment(tenant_id, %Plug.Upload{path: path, filename: filename}) do
    case File.stat(path) do
      {:ok, %{size: 0}} ->
        {:ok, %{}}

      {:ok, %{size: size}} when size > @max_upload ->
        {:error, :attachment_too_large}

      {:ok, _} ->
        bytes = File.read!(path)

        case detected_content_type(bytes) do
          nil -> {:error, :attachment_type_not_allowed}
          type -> write_attachment(tenant_id, bytes, filename, type)
        end

      {:error, _} ->
        {:error, :attachment_unreadable}
    end
  end

  defp store_attachment(_tenant_id, _other), do: {:ok, %{}}

  defp write_attachment(tenant_id, bytes, filename, type) do
    dir = Path.join(Revadra.Env.tenant_files_dir(tenant_id), "handoff")
    absolute = Path.join(dir, Ecto.UUID.generate() <> ".bin")

    with :ok <- File.mkdir_p(dir),
         :ok <- File.chmod(dir, 0o700),
         :ok <- File.write(absolute, bytes, [:exclusive, :binary]),
         :ok <- File.chmod(absolute, 0o600) do
      name =
        (filename || "")
        |> String.replace(~r/[\r\n\\\/]/, "_")
        |> String.slice(0, 255)

      {:ok, %{path: absolute, name: if(name == "", do: "attachment", else: name), content_type: type}}
    else
      error ->
        remove_quietly(absolute)
        Logger.error("[handoff] storing the attachment failed: #{inspect(error)}")
        {:error, :attachment_write_failed}
    end
  end

  @doc "Content type detected from the first bytes (PNG, JPEG, WEBP, PDF) or nil."
  def detected_content_type(<<0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, _::binary>>), do: "image/png"
  def detected_content_type(<<0xFF, 0xD8, 0xFF, _::binary>>), do: "image/jpeg"
  def detected_content_type(<<"RIFF", _size::binary-size(4), "WEBP", _::binary>>), do: "image/webp"
  def detected_content_type(<<"%PDF-", _::binary>>), do: "application/pdf"
  def detected_content_type(_), do: nil

  defp remove_quietly(nil), do: :ok
  defp remove_quietly(path), do: File.rm(path)

  defp field(value) when is_binary(value), do: value
  defp field(_), do: ""

  defp enabled_tenant(slug) do
    case Revadra.Tenants.get_by_slug(slug) do
      {:ok, %{enabled: true} = tenant} -> tenant
      _ -> nil
    end
  end

  # Back to the public help page; the result travels in the flash, not in the URL.
  defp back(conn, slug, token, kind, message) do
    conn
    |> put_flash(kind, message)
    |> put_resp_header("cache-control", "no-store")
    |> put_resp_header("referrer-policy", "no-referrer")
    |> put_resp_header("location", help_path(slug, token))
    |> send_resp(303, "")
  end

  @doc "Path of the public help page (`encodeURIComponent` for both segments)."
  def help_path(slug, token), do: "/help/#{encode(slug)}/#{encode(token)}"

  @doc "Form action of the public help page."
  def submit_path(slug, token), do: "/api/public/handoff/#{encode(slug)}/#{encode(token)}"

  defp encode(value), do: URI.encode(to_string(value), &URI.char_unreserved?/1)

  defp plain(conn, status, text) do
    conn
    |> put_resp_header("cache-control", "no-store")
    |> put_resp_content_type("text/plain")
    |> send_resp(status, text)
  end
end
