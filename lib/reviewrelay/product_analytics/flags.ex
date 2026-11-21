defmodule ReviewRelay.ProductAnalytics.Flags do
  @moduledoc """
  Feature flags (`pa_feature_flags`): admin management (audited as `product_analytics.flag_*`) and delivery to apps.

  Delivery (Aptabase-compatible, `GET /api/v0/feature-flags` and `/api/v0/feature-flags/{key}` with the `App-Key`
  header): enabled flags of the key's app whose environment is `""` (all builds) or matches the build – `debug` when
  the request says so (query `environment=debug`, or a JSON body `{"systemProps": {"isDebug": true}}` as the Aptabase
  server accepts), otherwise `release`. A flag defined for the build's environment overrides the one for all builds.
  At most 50 flags are delivered (as the Aptabase server).

  Values are visible to anyone who has the public app key: flags are for configuration and gradual rollouts, never
  for secrets or for access control.
  """

  require Ash.Query

  alias ReviewRelay.{Actor, Audit, Tenancy, UserError}
  alias ReviewRelay.Insights.SQL
  alias ReviewRelay.ProductAnalytics.{Config, FeatureFlag, Query}

  @key ~r/^[A-Za-z0-9][A-Za-z0-9_.:-]{0,49}$/
  @max_value 1000
  @max_flags_per_app 50

  @doc "Flags of the tenant (optionally one app) visible to the actor, by app and key."
  def list(%Actor{} = actor, app_id \\ nil) do
    FeatureFlag
    |> then(fn q -> if app_id, do: Ash.Query.filter(q, app_id == ^app_id), else: q end)
    |> Ash.Query.sort(app_id: :asc, key: :asc, environment: :asc)
    |> Ash.read!(Tenancy.opts(actor))
  rescue
    _ -> []
  end

  @doc """
  Creates or updates a flag (admins). `attrs`: `id` (update), `app_id`, `key` (1–50 characters `A-Za-z0-9_.:-`),
  `value` (≤ 1000 characters), `environment` (`""`, `debug`, `release`), `description`, `enabled`.
  """
  def save(%Actor{} = actor, attrs) when is_map(attrs) do
    attrs = Map.new(attrs, fn {k, v} -> {to_string(k), v} end)

    with :ok <- Config.require_admin(actor),
         {:ok, existing} <- existing(actor, attrs["id"]),
         {:ok, values} <- values(actor, attrs, existing),
         :ok <- below_limit(actor, existing, values.app_id) do
      opts = Tenancy.opts(actor)

      result =
        if existing,
          do: existing |> Ash.Changeset.for_update(:update, values) |> Ash.update(opts),
          else: FeatureFlag |> Ash.Changeset.for_create(:create, values) |> Ash.create(opts)

      case result do
        {:ok, flag} ->
          event = if existing, do: "product_analytics.flag_updated", else: "product_analytics.flag_created"
          audit(actor, event, flag)
          {:ok, flag}

        {:error, error} ->
          message = Exception.message(error)

          {:error,
           if(String.contains?(message, "unique") or String.contains?(message, "already been taken"),
             do:
               UserError.new(
                 "Diesen Flag gibt es für diese App und Umgebung schon.",
                 "This flag already exists for this app and environment."
               ),
             else: UserError.new("Der Flag konnte nicht gespeichert werden.", "The flag could not be saved.")
           )}
      end
    end
  end

  @doc "Deletes a flag (admins)."
  def delete(%Actor{} = actor, id) do
    with :ok <- Config.require_admin(actor),
         {:ok, %FeatureFlag{} = flag} <- existing(actor, id),
         :ok <- Ash.destroy(flag, Tenancy.opts(actor)) do
      audit(actor, "product_analytics.flag_deleted", flag)
      :ok
    else
      {:error, %UserError{}} = error -> error
      _ -> {:error, not_found()}
    end
  end

  @doc """
  Flags for a resolved app key (`Keys.resolve/1`): `[%{key, value, environment}]` (at most 50), or one flag with
  `key`. `environment` is `"debug"` or `"release"`.
  """
  def deliver(%{tenant_id: tenant_id, key: %{app_id: app_id}}, environment, key \\ nil)
      when environment in ["debug", "release"] do
    rows =
      SQL.run(tenant_id, fn ->
        """
        SELECT DISTINCT ON (key) key, value, environment FROM pa_feature_flags
        WHERE app_id = $1 AND enabled AND environment IN ('', $2) AND ($3::text IS NULL OR key = $3::text)
        ORDER BY key, environment DESC
        LIMIT 50
        """
        |> ReviewRelay.Repo.query!([app_id, environment, key])
        |> SQL.rows()
      end)

    Enum.map(rows, &%{key: &1["key"], value: &1["value"], environment: &1["environment"]})
  end

  defp existing(_actor, id) when id in [nil, ""], do: {:ok, nil}

  defp existing(actor, id) when is_binary(id) do
    case Ash.get(FeatureFlag, id, Tenancy.opts(actor, not_found_error?: false)) do
      {:ok, %FeatureFlag{} = flag} -> {:ok, flag}
      _ -> {:error, not_found()}
    end
  end

  defp existing(_actor, _id), do: {:error, not_found()}

  defp values(actor, attrs, existing) do
    app_id = Map.get(attrs, "app_id", existing && existing.app_id)
    key = attrs |> Map.get("key", existing && existing.key) |> to_string() |> String.trim()
    value = attrs |> Map.get("value", existing && existing.value) |> to_string()
    environment = attrs |> Map.get("environment", existing && existing.environment) |> to_string()

    cond do
      not is_binary(app_id) or is_nil(Query.accessible_app(actor, app_id)) ->
        {:error, UserError.new("Bitte eine App auswählen.", "Please choose an app.")}

      not Regex.match?(@key, key) ->
        {:error,
         UserError.new(
           "Schlüssel: 1–50 Zeichen A–Z, a–z, 0–9, _ . : -",
           "Key: 1–50 characters A–Z, a–z, 0–9, _ . : -"
         )}

      String.length(value) > @max_value ->
        {:error, UserError.new("Wert: höchstens 1000 Zeichen.", "Value: at most 1000 characters.")}

      environment not in ["", "debug", "release"] ->
        {:error, UserError.new("Unbekannte Umgebung.", "Unknown environment.")}

      true ->
        {:ok,
         %{
           app_id: app_id,
           key: key,
           value: value,
           environment: environment,
           description: blank(Map.get(attrs, "description", existing && existing.description)),
           enabled:
             Map.get(attrs, "enabled", if(existing, do: existing.enabled, else: true)) not in [false, "false", "0", nil]
         }}
    end
  end

  defp blank(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      text -> String.slice(text, 0, 300)
    end
  end

  defp blank(_), do: nil

  defp below_limit(_actor, %FeatureFlag{}, _app_id), do: :ok

  defp below_limit(actor, nil, app_id) do
    count = FeatureFlag |> Ash.Query.filter(app_id == ^app_id) |> Ash.count!(Tenancy.opts(actor))

    if count < @max_flags_per_app,
      do: :ok,
      else: {:error, UserError.new("Höchstens 50 Flags pro App.", "At most 50 flags per app.")}
  end

  defp audit(actor, event, flag) do
    Audit.log(actor.tenant_id, event,
      entity_type: "product_analytics_flag",
      entity_id: flag.id,
      detail: %{key: flag.key, app_id: flag.app_id, environment: flag.environment, enabled: flag.enabled},
      actor: actor
    )
  end

  defp not_found, do: UserError.new("Flag nicht gefunden.", "Flag not found.")
end
