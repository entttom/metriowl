defmodule ReviewRelayWeb.CollaborationController do
  @moduledoc """
  Slack / Teams collaboration callbacks (port of src/app/api/collaboration/action/route.ts and
  src/app/api/collaboration/slack/[tenant]/[channelId]/route.ts).

  * `confirm` (GET) renders a confirmation form and never mutates: Slack/Teams links are top-level navigations that
    SameSite=Lax cookies accompany, and link scanners/prefetchers follow them too. Only `perform` (POST) acts.
  * `slack` is a machine endpoint (no session, no CSRF/origin check): the request is authenticated by the channel's
    Slack signing secret over the raw body, inside the tenant addressed by its slug.
  """
  use ReviewRelayWeb, :controller

  require Logger

  alias ReviewRelay.Actor
  alias ReviewRelay.Notifications.Collaboration
  alias ReviewRelayWeb.I18n

  @labels %{
    "ai_draft" => {"KI-Entwurf erstellen", "Create AI draft"},
    "assign" => {"Review mir zuweisen", "Assign review to me"},
    "escalate_support" => {"An Support eskalieren", "Escalate to support"},
    "approve" => {"Neuesten Entwurf freigeben und veröffentlichen", "Approve and publish latest draft"}
  }
  @max_action_body 4096
  @max_slack_body 256 * 1024

  def confirm(conn, params) do
    with_user(conn, fn _actor, _user ->
      locale = locale(conn)
      token = to_string(params["token"] || "")
      action = to_string(params["action"] || "")

      if valid_request?(token, action) do
        {de, en} = @labels[action]

        conn
        |> no_store()
        |> put_view(html: ReviewRelayWeb.CollaborationHTML)
        |> render(:confirm,
          locale: locale,
          token: token,
          action: action,
          label: I18n.tr(locale, de, en)
        )
      else
        page(conn, 400, I18n.tr(locale, "Aktion nicht ausgeführt", "Action not performed"), invalid_token(locale))
      end
    end)
  end

  def perform(conn, params) do
    with_user(conn, fn actor, user ->
      locale = locale(conn)
      failed = I18n.tr(locale, "Aktion nicht ausgeführt", "Action not performed")
      token = to_string(params["token"] || "")
      action = to_string(params["action"] || "")

      cond do
        content_length(conn) > @max_action_body ->
          page(conn, 413, failed, I18n.tr(locale, "Anfrage zu groß.", "Request too large."))

        not valid_request?(token, action) ->
          page(conn, 400, failed, invalid_token(locale))

        true ->
          case Collaboration.perform_token_action(actor.tenant_id, token, action, user) do
            {:ok, message} ->
              page(conn, 200, I18n.tr(locale, "Aktion ausgeführt", "Action performed"), message)

            {:error, error} ->
              page(conn, 400, failed, I18n.error_message(error, locale))
          end
      end
    end)
  end

  def slack(conn, %{"tenant" => slug, "channel_id" => channel_id}) do
    if content_length(conn) > @max_slack_body do
      slack_json(conn, 413, "Request too large")
    else
      case ReviewRelay.Tenants.get_by_slug(slug) do
        {:ok, %{enabled: true} = tenant} ->
          case raw_body(conn) do
            {:ok, raw, conn} -> handle_slack(conn, tenant.id, channel_id, raw)
            {:error, conn} -> slack_json(conn, 413, "Request too large")
          end

        _ ->
          slack_json(conn, 404, "Not found")
      end
    end
  end

  def slack_missing_channel(conn, _params), do: slack_json(conn, 404, "Tenant-scoped Slack callback required.")

  defp handle_slack(conn, tenant_id, channel_id, raw) do
    case Collaboration.handle_slack(tenant_id, channel_id, raw, conn.req_headers) do
      {:ok, response} ->
        conn |> put_resp_header("cache-control", "no-store") |> json(response)

      {:error, reason} ->
        Logger.warning("[collaboration] Slack interaction rejected: #{inspect(reason)}")
        slack_json(conn, 403, "Die Aktion konnte nicht verifiziert oder ausgeführt werden.")
    end
  end

  # Form-encoded bodies were read by Plug.Parsers through ReviewRelayWeb.RawBody; other content types are read here.
  defp raw_body(conn) do
    case conn.assigns[:raw_body] do
      raw when is_binary(raw) ->
        if byte_size(raw) > @max_slack_body, do: {:error, conn}, else: {:ok, raw, conn}

      _ ->
        case ReviewRelayWeb.Plugs.BodyLimit.read_limited_body(conn, @max_slack_body) do
          {:ok, raw, conn} -> {:ok, raw, conn}
          {:error, _, conn} -> {:error, conn}
        end
    end
  end

  defp slack_json(conn, status, text) do
    conn
    |> put_resp_header("cache-control", "no-store")
    |> put_status(status)
    |> json(%{response_type: "ephemeral", text: text})
  end

  defp with_user(conn, fun) do
    case conn.assigns[:current_actor] do
      %Actor{kind: :user} = actor ->
        fun.(actor, conn.assigns[:current_user] || actor.user)

      _ ->
        conn
        |> put_flash(
          :error,
          I18n.tr(
            locale(conn),
            "Bitte anmelden und den Collaboration-Button danach erneut öffnen.",
            "Please sign in and then open the collaboration button again."
          )
        )
        |> redirect(to: "/login")
    end
  end

  defp valid_request?(token, action),
    do: token != "" and String.length(token) <= 200 and Map.has_key?(@labels, action)

  defp invalid_token(locale),
    do:
      I18n.tr(
        locale,
        "Aktionstoken ungültig, abgelaufen oder bereits verwendet.",
        "Action token invalid, expired or already used."
      )

  defp page(conn, status, title, body) do
    conn
    |> no_store()
    |> put_status(status)
    |> put_view(html: ReviewRelayWeb.CollaborationHTML)
    |> render(:message, locale: locale(conn), title: title, body: body)
  end

  defp no_store(conn) do
    conn
    |> put_format("html")
    |> put_root_layout(false)
    |> put_layout(false)
    |> put_resp_header("cache-control", "no-store")
    |> put_resp_header("referrer-policy", "no-referrer")
  end

  defp content_length(conn) do
    with [value | _] <- get_req_header(conn, "content-length"),
         {n, ""} <- Integer.parse(value) do
      n
    else
      _ -> 0
    end
  end

  defp locale(conn), do: conn.assigns[:locale] || "de"
end
