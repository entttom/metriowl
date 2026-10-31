defmodule ReviewRelay.Intelligence.Apps do
  @moduledoc "App lookups for the intelligence modules (existence + access of the acting user)."

  require Ash.Query
  alias ReviewRelay.Actor
  alias ReviewRelay.Reviews.App

  @doc "The app if it exists and (for user actors) is accessible. `{:ok, app}` or `{:error, %UserError{}}`."
  def fetch(tenant_id, app_id, actor \\ nil)

  def fetch(tenant_id, app_id, actor) when is_binary(app_id) and app_id != "" do
    case Ash.get(App, app_id, ReviewRelay.Tenancy.system_opts(tenant_id, not_found_error?: false)) do
      {:ok, %App{} = app} ->
        if accessible?(actor, app.id), do: {:ok, app}, else: not_found()

      _ ->
        not_found()
    end
  end

  def fetch(_tenant_id, _app_id, _actor), do: not_found()

  @doc "App or nil (system lookup, no access check)."
  def get(tenant_id, app_id) when is_binary(app_id) do
    case Ash.get(App, app_id, ReviewRelay.Tenancy.system_opts(tenant_id, not_found_error?: false)) do
      {:ok, app} -> app
      _ -> nil
    end
  end

  def get(_tenant_id, _app_id), do: nil

  @doc "True for background actors and for users who may access the app."
  def accessible?(%Actor{kind: kind} = actor, app_id) when kind in [:user, :api_token],
    do: Actor.can_access_app?(actor, app_id)

  def accessible?(_actor, _app_id), do: true

  @doc "Apps visible to the actor, sorted by name (`enabled_only: true` for enabled apps)."
  def list(tenant_id, actor, opts \\ []) do
    App
    |> Ash.Query.sort(name: :asc)
    |> then(fn q -> if opts[:enabled_only], do: Ash.Query.filter(q, enabled == true), else: q end)
    |> Ash.read!(ReviewRelay.Tenancy.system_opts(tenant_id))
    |> Enum.filter(&accessible?(actor, &1.id))
  end

  defp not_found, do: {:error, ReviewRelay.UserError.new("App nicht gefunden.", "App not found.")}
end
