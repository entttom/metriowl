defmodule MetriOwlWeb.Support.AnonymousController do
  @moduledoc """
  Announcements for apps that create no installation id (`/api/v0/support/anonymous/*`, pipeline `:machine_api`). Only
  the public `App-Key` is checked. The request carries nothing that identifies a device, and nothing about it is stored:
  the app remembers itself which announcements the user has seen.

  | Route | Answer |
  |---|---|
  | `GET /announcements` (`platform`, `app_version`; `Accept-Language`) | 200 `{announcements: [...]}`, oldest first, at most 20; entries as in `GET /state` |
  | `POST /announcements/:id/receipt` (`kind`: `shown`, `dismissed` or `clicked`) | 200 `{id, kind}`; raises a sum by one, the app sends each kind once; 404 for unknown, draft and foreign announcements |
  | `GET /announcements/:id/image` | see `MetriOwlWeb.Support.AttachmentController` |

  Announcements restricted by country or feature flag are not listed, because neither is known here. Errors as in
  `MetriOwlWeb.Support.AppController`.
  """
  use MetriOwlWeb, :controller

  require Logger

  alias MetriOwl.Support.{Announcements, RateLimit}
  alias MetriOwlWeb.Support.{AppAuth, Body, Respond}

  @base "/api/v0/support/anonymous/announcements"

  plug AppAuth, installation: false

  def index(conn, params) do
    guard(conn, fn ->
      %{tenant_id: tenant_id, app_id: app_id} = conn.assigns.support
      language = Announcements.language(Body.header(conn, "accept-language"), nil)
      facts = %{platform: text(params["platform"]), app_version: text(params["app_version"]), language: language}

      announcements =
        tenant_id
        |> Announcements.anonymous_list(app_id, facts)
        |> Enum.map(&Announcements.state_json(&1, language, @base))

      Respond.json_resp(conn, 200, %{announcements: announcements})
    end)
  end

  def receipt(conn, %{"id" => id}) do
    guard(conn, fn ->
      %{tenant_id: tenant_id, app_id: app_id, key: key} = conn.assigns.support

      with :ok <- RateLimit.check(:anonymous_receipts, key.id),
           {:ok, params, conn} <- Body.read(conn),
           :ok <- Announcements.anonymous_receipt(tenant_id, app_id, id, params["kind"]) do
        Respond.json_resp(conn, 200, %{id: id, kind: params["kind"]})
      else
        {:error, retry_after} when is_integer(retry_after) -> Respond.rate_limited(conn, retry_after)
        {:error, code} -> Respond.error(conn, code)
      end
    end)
  end

  defp text(value) when is_binary(value), do: String.slice(value, 0, 32)
  defp text(_), do: nil

  # Nothing of an unexpected failure (exception text, SQL, file paths) reaches the app.
  defp guard(conn, fun) do
    fun.()
  rescue
    exception ->
      Logger.error("[support] anonymous endpoint failed: #{inspect(exception.__struct__)}")
      Respond.error(conn, :internal_error)
  end
end
