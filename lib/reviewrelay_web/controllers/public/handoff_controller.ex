defmodule ReviewRelayWeb.Public.HandoffController do
  @moduledoc """
  `POST /api/public/handoff/:tenant/:token` – multipart submission of the public help page (port of the Node.js
  route). No login; the request-origin check of the `:session_api` pipeline applies.

  * request > 9 MB → 413 "Payload too large"; unknown/disabled tenant → 404 "Not found";
    unknown, expired or closed link → 410 "Link expired"
  * attachment (optional) ≤ 8 MB, PNG/JPEG/WEBP/PDF detected by magic bytes (the declared type is ignored), stored
    as `<tenant files>/handoff/<uuid>.bin` with mode 0600
  * otherwise a 303 back to the help page with a flash message (`Referrer-Policy: no-referrer`, no-store)
  """
  use ReviewRelayWeb, :controller

  require Logger
  alias ReviewRelay.Public.{HandoffAttachments, SupportHandoffs}

  @max_request 9 * 1024 * 1024

  def submit(conn, %{"tenant" => slug, "token" => token} = params) do
    with {:length, true} <- {:length, ReviewRelayWeb.Public.APIHelpers.content_length(conn) <= @max_request},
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
    case HandoffAttachments.store(tenant_id, params["attachment"]) do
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
            HandoffAttachments.remove(tenant_id, attachment[:path])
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

  defp error_message(:invalid_details),
    do: dgettext("public", "Please briefly describe what happens (at most 10,000 characters).")

  defp error_message(:invalid_email),
    do: dgettext("public", "Please enter a valid email address or leave the field empty.")

  defp error_message(_), do: dgettext("public", "The information could not be saved.")

  defp field(value) when is_binary(value), do: value
  defp field(_), do: ""

  defp enabled_tenant(slug) do
    case ReviewRelay.Tenants.get_by_slug(slug) do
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
