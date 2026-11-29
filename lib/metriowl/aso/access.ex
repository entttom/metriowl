defmodule MetriOwl.ASO.Access do
  @moduledoc """
  Actor and app checks shared by the ASO context modules. **Owner: ASO agent (4).**

  Reads go through Ash with the actor (the resource policies `TenantMember` + `AccessibleApp` decide). The ASO
  resources only allow admins to write, while the product contract lets editors save listings, run analyses and decide
  on suggestions; those writes therefore pass an explicit gate here (`require_editor/1` + `fetch_app/2`, i.e. role and
  app access) and are executed as the system actor of the actor's own tenant. Viewers, other tenants, server
  administrators and users without access to the app never reach a write.
  """

  alias MetriOwl.{Actor, Tenancy, UserError}
  alias MetriOwl.Reviews.App

  @doc "The tenant id of a tenant actor (`:user`, `:api_token`)."
  @spec tenant_id(Actor.t() | term()) :: {:ok, String.t()} | :error
  def tenant_id(%Actor{kind: kind, tenant_id: tenant_id}) when kind in [:user, :api_token] and is_binary(tenant_id),
    do: {:ok, tenant_id}

  def tenant_id(_), do: :error

  @doc "Ash options of the actor, or `nil` when the actor has no tenant."
  @spec read_opts(Actor.t() | term(), keyword()) :: keyword() | nil
  def read_opts(actor, extra \\ []) do
    case tenant_id(actor) do
      {:ok, _} -> Tenancy.opts(actor, extra)
      :error -> nil
    end
  rescue
    ArgumentError -> nil
  end

  @doc "System options of the actor's tenant (for gated writes), or `nil`."
  @spec write_opts(Actor.t() | term(), keyword()) :: keyword() | nil
  def write_opts(actor, extra \\ []) do
    case tenant_id(actor) do
      {:ok, tenant_id} -> Tenancy.system_opts(tenant_id, extra)
      :error -> nil
    end
  end

  @doc "The app when it exists in the actor's tenant and the actor may access it; otherwise the \"not found\" error."
  @spec fetch_app(Actor.t() | term(), String.t() | term()) :: {:ok, App.t()} | {:error, UserError.t()}
  def fetch_app(actor, app_id) when is_binary(app_id) and app_id != "" do
    with {:ok, tenant_id} <- tenant_id(actor),
         true <- Actor.can_access_app?(actor, app_id),
         {:ok, %App{} = app} <- Ash.get(App, app_id, Tenancy.system_opts(tenant_id, not_found_error?: false)) do
      {:ok, app}
    else
      _ -> not_found()
    end
  rescue
    # a malformed tenant id behaves like an unknown app
    ArgumentError -> not_found()
  end

  def fetch_app(_actor, _app_id), do: not_found()

  @doc "The apps of the actor's tenant the actor may access, by name (empty for actors without a tenant)."
  @spec accessible_apps(Actor.t() | term()) :: [App.t()]
  def accessible_apps(actor) do
    case read_opts(actor) do
      nil ->
        []

      opts ->
        App
        |> Ash.Query.sort(name: :asc)
        |> Ash.read!(opts)
        |> Enum.filter(&Actor.can_access_app?(actor, &1.id))
    end
  rescue
    Ash.Error.Forbidden -> []
  end

  @doc "`:ok` for editors and admins of a tenant; otherwise a user error."
  @spec require_editor(Actor.t() | term()) :: :ok | {:error, UserError.t()}
  def require_editor(actor) do
    if Actor.editor?(actor), do: :ok, else: forbidden()
  end

  @doc "App lookup plus editor gate."
  @spec fetch_app_for_edit(Actor.t() | term(), String.t() | term()) :: {:ok, App.t()} | {:error, UserError.t()}
  def fetch_app_for_edit(actor, app_id) do
    with {:ok, app} <- fetch_app(actor, app_id),
         :ok <- require_editor(actor) do
      {:ok, app}
    end
  end

  @doc "The \"app not found\" error (also used for apps the actor may not access)."
  @spec not_found() :: {:error, UserError.t()}
  def not_found, do: {:error, UserError.new("App nicht gefunden.", "App not found.")}

  @doc "The \"no permission\" error."
  @spec forbidden() :: {:error, UserError.t()}
  def forbidden,
    do:
      {:error,
       UserError.new(
         "Dafür fehlen dir die Rechte (Editor oder Admin nötig).",
         "You do not have permission for this (editor or admin role required)."
       )}

  @doc "Audit label helper: writes an audit entry without ever raising."
  @spec audit(String.t(), String.t(), keyword()) :: :ok
  def audit(tenant_id, event, opts) do
    MetriOwl.Audit.log(tenant_id, event, opts)
    :ok
  rescue
    _ -> :ok
  end
end
