defmodule MetriOwlWeb.Support.AppAuth do
  @moduledoc """
  Authentication of the app endpoints (`/api/v0/support/*`): the public `App-Key` (resolved with
  `MetriOwl.ProductAnalytics.Keys.resolve/1`, which gives tenant and app) plus, for everything but the registration,
  the installation secret (`X-Installation-Id`, `X-Installation-Secret`, compared in constant time). An unknown,
  disabled or revoked key is 401 `invalid_app_key` (nothing is created); an unknown installation and a wrong secret
  are the same 401 `invalid_installation`.

  Sets `conn.assigns.support` to `%{tenant_id, app_id, key, installation}` (`installation` is nil without
  `installation: true`). The secret is never logged or echoed.
  """
  import Plug.Conn

  alias MetriOwl.ProductAnalytics.Keys
  alias MetriOwl.Support.Installations
  alias MetriOwlWeb.Support.Respond

  def init(opts), do: Keyword.get(opts, :installation, true)

  def call(conn, installation?) do
    with {:ok, resolved} <- resolve(conn),
         {:ok, installation} <- installation(conn, resolved, installation?) do
      assign(conn, :support, %{
        tenant_id: resolved.tenant_id,
        app_id: resolved.key.app_id,
        key: resolved.key,
        installation: installation
      })
    else
      {:error, code} -> Respond.error(conn, code)
    end
  end

  defp resolve(conn) do
    case conn |> get_req_header("app-key") |> List.first("") |> Keys.resolve() do
      {:ok, resolved} -> {:ok, resolved}
      {:error, :missing_key} -> {:error, :missing_app_key}
      {:error, _invalid_or_disabled} -> {:error, :invalid_app_key}
    end
  end

  defp installation(_conn, _resolved, false), do: {:ok, nil}

  defp installation(conn, resolved, true) do
    id = conn |> get_req_header("x-installation-id") |> List.first()
    secret = conn |> get_req_header("x-installation-secret") |> List.first()

    case Installations.authenticate(resolved.tenant_id, resolved.key.app_id, id, secret) do
      {:ok, installation} -> {:ok, installation}
      :error -> {:error, :invalid_installation}
    end
  end
end
