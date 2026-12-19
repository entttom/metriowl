defmodule MetriOwlWeb.GithubUserOAuthController do
  @moduledoc """
  Connecting a member's own GitHub account through the tenant's GitHub App (change `add-github-issues-inbox`).

  * `start` (`GET /api/github-app/oauth/start?return_to=/…`) – signed-in members only; redirects to GitHub's
    authorization page with a signed, single-use state (`MetriOwl.Settings.GithubUserAuth`). Without a GitHub App or
    client secret it returns to the page with an error.
  * `callback` (`GET /api/github-app/oauth/callback`) – the address registered at GitHub for every tenant of this
    instance; the tenant and member come from the session and must match the state. Exchanges the code, stores the
    connection and returns to the page the member came from with a flash.

  Errors never contain GitHub's wording.
  """
  use MetriOwlWeb, :controller

  alias MetriOwl.Actor
  alias MetriOwl.Settings.GithubUserAuth
  alias MetriOwlWeb.Feedback

  def start(conn, params) do
    return_to = GithubUserAuth.safe_return(params["return_to"])

    case conn.assigns[:current_actor] do
      %Actor{kind: :user} = actor ->
        case GithubUserAuth.authorize_url(actor, return_to, origin(conn)) do
          {:ok, url} ->
            conn |> put_resp_header("cache-control", "no-store") |> redirect(external: url)

          {:error, error} ->
            conn |> Feedback.put_error(error) |> see_other(return_to)
        end

      _ ->
        send_resp(conn, 403, "Forbidden")
    end
  end

  def callback(conn, params) do
    case conn.assigns[:current_actor] do
      %Actor{kind: :user} = actor -> complete(conn, actor, params)
      _ -> send_resp(conn, 403, "Forbidden")
    end
  end

  defp complete(conn, actor, params) do
    case GithubUserAuth.consume_state(to_string(params["state"] || ""), actor.tenant_id, actor.user_id) do
      {:ok, return_to} ->
        code = to_string(params["code"] || "")

        if code == "" do
          conn
          |> Feedback.put_error_text(
            {"GitHub wurde nicht verbunden: Die Zustimmung bei GitHub fehlt.",
             "GitHub was not connected: the consent at GitHub is missing."}
          )
          |> see_other(return_to)
        else
          case GithubUserAuth.complete(actor, code, origin(conn)) do
            {:ok, connection} ->
              conn
              |> Feedback.put_success(
                {"GitHub verbunden als @#{connection.github_login}.",
                 "GitHub connected as @#{connection.github_login}."}
              )
              |> see_other(return_to)

            {:error, error} ->
              conn |> Feedback.put_error(error) |> see_other(return_to)
          end
        end

      :error ->
        conn
        |> Feedback.put_error_text(
          {"Ungültige oder abgelaufene GitHub-Verbindung. Bitte erneut verbinden.",
           "Invalid or expired GitHub connection. Please connect again."}
        )
        |> see_other("/security")
    end
  end

  # The callback address must be the one registered at GitHub: the configured base URL, else this request's origin.
  defp origin(conn), do: MetriOwlWeb.PublicURL.base_url(conn)

  defp see_other(conn, path), do: conn |> put_status(303) |> redirect(to: path)
end
