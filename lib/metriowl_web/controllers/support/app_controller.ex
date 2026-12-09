defmodule MetriOwlWeb.Support.AppController do
  @moduledoc """
  App endpoints of the in-app support (`/api/v0/support/*`, pipeline `:machine_api`, no session, no CSRF, no CORS).
  Protocol, limits and examples: `docs/inventory/support.md` (full protocol document in group 10 of the change).

  Headers: `App-Key` (public key of the app), and for everything but `register`: `X-Installation-Id` and
  `X-Installation-Secret`. Optional `Idempotency-Key` on creating a conversation and on sending a message,
  `Accept-Language` (`de…` German, otherwise English texts). Bodies are JSON or `multipart/form-data`; images are sent
  as file parts (any field name, e.g. `images[]`).

  | Route | Answer |
  |---|---|
  | `POST /register` (`installation_id`, `platform`, `locale`) | 201 `{installation_id, secret}`; the secret appears only here |
  | `GET /state` | 200 `{unread, conversations, expected_response, away_text, settings, announcements}` with `ETag`; 304 for a matching `If-None-Match` |
  | `GET /conversations` | 200 `{conversations: [...]}` |
  | `POST /conversations` (`category`, `subject`, `body`, images, diagnostics) | 201 conversation (200 for a repeated `Idempotency-Key`) |
  | `GET /conversations/:id` | 200 conversation with messages; 404 for foreign ones |
  | `POST /conversations/:id/messages` | 201 message (200 repeated) |
  | `POST /conversations/:id/read` | 200 `{id, unread: 0}` |
  | `POST /conversations/:id/rating` (`rating`: `helpful` or `not_helpful`) | 200; 409 unless resolved or already rated |
  | `GET /attachments/:id` | the image (`nosniff`, strict CSP), 404 for foreign ones |
  | `POST /announcements/:id/receipt` (`kind`: `shown`, `dismissed` or `clicked`) | 200 `{id, kind, recorded}`; each kind counts once per installation (`recorded: false` for a repeated report); 404 for unknown, draft and foreign announcements |
  | `GET /announcements/:id/image` | the image of an announcement (like attachments), 404 without one |
  | `PUT /push-token` (`provider` `apns`/`fcm`, `token`, `environment` `production`/`sandbox`, optional `announcements`) | 200 `{provider, environment, announcements}`; replaces the token of the installation; 422 for an invalid token |
  | `DELETE /push-token` | 204, removes the token and the opt-in for announcements |
  | `DELETE /installation` | 204, deletes all support data of the installation |

  Errors: `{"error": code, "detail": text}`, codes in `MetriOwl.Support.AppErrors` (401 key or secret, 404, 409, 413,
  415, 422, 429 with `Retry-After`, 500 `internal_error` without any internal detail).
  """
  use MetriOwlWeb, :controller

  require Logger

  alias MetriOwl.Support.{Announcements, AppConversations, AppErrors, Installations, Push, RateLimit, State}
  alias MetriOwlWeb.Support.{AppAuth, Body, Respond}

  plug AppAuth, [installation: false] when action in [:register]
  plug AppAuth, [installation: true] when action not in [:register]

  def register(conn, _params) do
    guard(conn, fn ->
      %{tenant_id: tenant_id, app_id: app_id, key: key} = conn.assigns.support

      with :ok <- limit(:register, key.id),
           {:ok, params, conn} <- Body.read(conn),
           id = params["installation_id"] || Body.header(conn, "x-installation-id"),
           {:ok, secret} <- Installations.register(tenant_id, app_id, id, params) do
        {:ok, normalized} = Installations.normalize_id(id)
        Respond.json_resp(conn, 201, %{installation_id: normalized, secret: secret})
      else
        {:error, code} when is_atom(code) -> Respond.error(conn, code)
        {:error, :rate_limited, retry_after} -> Respond.rate_limited(conn, retry_after)
      end
    end)
  end

  def state(conn, _params) do
    guard(conn, fn ->
      opts = [
        if_none_match: Body.header(conn, "if-none-match"),
        locale: AppErrors.locale(Body.header(conn, "accept-language")),
        language: Body.header(conn, "accept-language")
      ]

      case State.fetch(ctx(conn), opts) do
        {:ok, :not_modified, etag} -> Respond.not_modified(conn, etag)
        {:ok, body, etag} -> conn |> put_resp_header("etag", etag) |> Respond.json_resp(200, body)
        {:error, :rate_limited, retry_after} -> Respond.rate_limited(conn, retry_after)
      end
    end)
  end

  def index(conn, _params), do: guard(conn, fn -> conn |> Respond.result(AppConversations.list(ctx(conn))) end)

  def create(conn, _params) do
    guard(conn, fn ->
      with_body(conn, fn conn, params ->
        result = AppConversations.create(ctx(conn), params, Body.uploads(params), idempotency_key(conn))
        Respond.result(conn, result)
      end)
    end)
  end

  def show(conn, %{"id" => id}), do: guard(conn, fn -> Respond.result(conn, AppConversations.get(ctx(conn), id)) end)

  def message(conn, %{"id" => id}) do
    guard(conn, fn ->
      with_body(conn, fn conn, params ->
        result = AppConversations.send_message(ctx(conn), id, params, Body.uploads(params), idempotency_key(conn))
        Respond.result(conn, result)
      end)
    end)
  end

  def read(conn, %{"id" => id}),
    do: guard(conn, fn -> Respond.result(conn, AppConversations.mark_read(ctx(conn), id)) end)

  def rating(conn, %{"id" => id}) do
    guard(conn, fn ->
      with_body(conn, fn conn, params ->
        Respond.result(conn, AppConversations.rate(ctx(conn), id, params["rating"]))
      end)
    end)
  end

  def receipt(conn, %{"id" => id}) do
    guard(conn, fn ->
      %{tenant_id: tenant_id, installation: installation} = conn.assigns.support

      with :ok <- limit(:receipts, installation.id),
           {:ok, params, conn} <- Body.read(conn),
           kind = params["kind"],
           {:ok, recorded} <- Announcements.receipt(tenant_id, installation, id, kind) do
        Respond.json_resp(conn, 200, %{id: id, kind: kind, recorded: recorded})
      else
        {:error, code} when is_atom(code) -> Respond.error(conn, code)
        {:error, :rate_limited, retry_after} -> Respond.rate_limited(conn, retry_after)
      end
    end)
  end

  def put_push_token(conn, _params) do
    guard(conn, fn ->
      %{tenant_id: tenant_id, installation: installation} = conn.assigns.support

      with :ok <- limit(:push_token, installation.id),
           {:ok, params, conn} <- Body.read(conn),
           {:ok, status, body} <- Push.put_token(tenant_id, installation, params) do
        Respond.json_resp(conn, status, body)
      else
        {:error, code} when is_atom(code) -> Respond.error(conn, code)
        {:error, :rate_limited, retry_after} -> Respond.rate_limited(conn, retry_after)
      end
    end)
  end

  def delete_push_token(conn, _params) do
    guard(conn, fn ->
      %{tenant_id: tenant_id, installation: installation} = conn.assigns.support

      case limit(:push_token, installation.id) do
        :ok ->
          Push.delete_token(tenant_id, installation)
          conn |> put_resp_header("cache-control", "no-store") |> send_resp(204, "")

        {:error, :rate_limited, retry_after} ->
          Respond.rate_limited(conn, retry_after)
      end
    end)
  end

  def delete_installation(conn, _params) do
    guard(conn, fn ->
      %{tenant_id: tenant_id, installation: installation} = conn.assigns.support
      Installations.delete(tenant_id, installation)
      conn |> put_resp_header("cache-control", "no-store") |> send_resp(204, "")
    end)
  end

  # ------------------------------------------------------------------------------------------------ helpers

  defp ctx(conn), do: Map.take(conn.assigns.support, [:tenant_id, :installation])

  defp idempotency_key(conn), do: [idempotency_key: Body.header(conn, "idempotency-key")]

  defp with_body(conn, fun) do
    case Body.read(conn) do
      {:ok, params, conn} -> fun.(conn, params)
      {:error, code} -> Respond.error(conn, code)
    end
  end

  defp limit(bucket, key) do
    case RateLimit.check(bucket, key) do
      :ok -> :ok
      {:error, retry_after} -> {:error, :rate_limited, retry_after}
    end
  end

  # Nothing of an unexpected failure (exception text, SQL, file paths) reaches the app.
  defp guard(conn, fun) do
    fun.()
  rescue
    exception ->
      Logger.error("[support] app endpoint failed: #{inspect(exception.__struct__)}")
      Respond.error(conn, :internal_error)
  end
end
