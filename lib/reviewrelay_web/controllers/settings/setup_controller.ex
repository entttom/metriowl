defmodule ReviewRelayWeb.SetupController do
  @moduledoc """
  `POST /setup` (port of `src/app/api/setup/route.ts`): validates the first-run form, creates the first server
  administrator atomically, stores the poll interval, signs the administrator in (session cookie + language
  cookie) and redirects to `/server/tenants?welcome=1`.

  When `REVIEWRELAY_SETUP_TOKEN` is set, the form must carry it as `setupToken` (security review finding 13).
  """
  use ReviewRelayWeb, :controller

  alias ReviewRelay.Settings.Setup
  alias ReviewRelay.UserError

  @max_body 32_000
  @year 365 * 24 * 60 * 60

  def create(conn, params) do
    cond do
      not Setup.required?() ->
        conn
        |> put_flash(:error, text(conn, "ReviewRelay ist bereits eingerichtet.", "ReviewRelay is already set up."))
        |> see_other("/server/login")

      not ReviewRelayWeb.RequestInfo.same_origin?(conn) ->
        send_resp(conn, 403, "Forbidden")

      content_length(conn) > @max_body ->
        send_resp(conn, 413, "Payload too large")

      not token_ok?(conn, params) ->
        conn
        |> put_flash(
          :error,
          text(conn, "Der Einrichtungs-Token ist nicht korrekt.", "The setup token is incorrect.")
        )
        |> see_other("/setup")

      true ->
        do_create(conn, params)
    end
  end

  defp do_create(conn, params) do
    case Setup.bootstrap(params) do
      {:ok, admin, locale} ->
        conn
        |> ReviewRelayWeb.UserAuth.log_in_server_admin(admin.id)
        |> put_session("locale", locale)
        |> put_resp_cookie("reviewrelay_locale", locale,
          http_only: false,
          same_site: "Lax",
          secure: ReviewRelayWeb.RequestInfo.https?(conn),
          max_age: @year
        )
        |> see_other("/server/tenants?welcome=1")

      {:error, :already_completed} ->
        conn
        |> put_flash(
          :error,
          text(conn, "ReviewRelay wurde bereits eingerichtet.", "ReviewRelay has already been set up.")
        )
        |> see_other("/server/login")

      {:error, %UserError{} = error, locale} ->
        conn |> put_flash(:error, UserError.localized(error, locale)) |> see_other("/setup")
    end
  rescue
    error ->
      require Logger
      Logger.error("[setup] first-run setup failed: #{Exception.message(error)}")
      locale = if params["locale"] == "en", do: "en", else: "de"
      conn |> put_flash(:error, ReviewRelayWeb.Feedback.friendly_error(error, :generic, locale)) |> see_other("/setup")
  end

  # Security review finding 13: optional REVIEWRELAY_SETUP_TOKEN; wrong tokens count in the per-IP login bucket.
  defp token_ok?(conn, params) do
    ip = ReviewRelay.Auth.ClientIP.from_conn(conn)

    cond do
      not Setup.token_required?() ->
        true

      ReviewRelay.Auth.IpThrottle.status("login", ip).blocked ->
        false

      Setup.token_valid?(params["setupToken"]) ->
        true

      true ->
        ReviewRelay.Auth.IpThrottle.record("login", ip)
        false
    end
  end

  defp see_other(conn, path), do: conn |> put_status(303) |> redirect(to: path)

  defp text(conn, de, en), do: if(get_session(conn, "locale") == "en", do: en, else: de)

  defp content_length(conn) do
    case get_req_header(conn, "content-length") do
      [value | _] ->
        case Integer.parse(value) do
          {n, _} -> n
          _ -> 0
        end

      _ ->
        0
    end
  end
end
