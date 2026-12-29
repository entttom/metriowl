defmodule MetriOwl.ProductAnalytics.APIOperations do
  @moduledoc """
  API operations for managing product analytics (REST `/api/v1/usage/…` and MCP), see `MetriOwl.Public.Operations`:
  app keys, feature definitions, feature flags, settings and deletion on request – what `/settings/usage` offers.

  The three reads of one app (`usage_app_overview_get`, `usage_app_versions_get`, `usage_app_errors_list`, `usage:read`,
  every role) serve the MetriOwl apps: an app without product analytics answers `configured: false`, an app the
  caller cannot access 404.

  Every other operation needs `usage:manage` and the admin role; the domain modules (`Keys`, `Features`, `Flags`, `Config`,
  `Privacy`) check the role again (`Config.require_admin/1`) and write the audit log. The reading endpoints and MCP
  tools of the usage data (`GET /api/v1/usage/overview` …, `usage_*`) stay in `MetriOwlWeb.API.V1.UsageController`
  and `MetriOwl.ProductAnalytics.Tools`.

  * An app key is returned in full (`appKey`) exactly once: in the answer of `usage_key_create` and
    `usage_key_rotate`. Lists and other answers carry only `keyPrefix`.
  * Deleting usage data needs `confirm` with the app id in the body; without it nothing is deleted (422).
  """

  require Ash.Query

  alias MetriOwl.ProductAnalytics.{AppKey, Config, Errors, Feature, FeatureFlag, Features, Filters, Flags, Geo, Keys}
  alias MetriOwl.ProductAnalytics.{Metrics, Privacy, Query, Rejections}
  alias MetriOwl.Public.Operation
  alias MetriOwl.{Tenancy, UserError}

  @manage ["usage:manage"]
  @ranges ~w(last_day today 7d 14d 30d 90d 180d 365d)

  defp id, do: %{type: "string"}
  defp app_id, do: %{type: "string", description: "App id"}

  def operations, do: reads() ++ keys() ++ features() ++ flags() ++ settings() ++ erase()

  # ------------------------------------------------------------------------------------------------ directory

  defp op(opts) do
    Operation.new(Keyword.merge([permissions: @manage, min_role: "admin", read_only?: false], opts))
  end

  # Usage figures of one app for the MetriOwl apps (`usage:read`, every role). The other reading endpoints stay
  # `GET /v1/usage/*` and the `usage_*` MCP tools.
  defp reads do
    range = %{
      type: "string",
      enum: @ranges,
      description:
        "Period ending today (UTC), default 30d; last_day (capability last-day) is the last report day of the stores"
    }

    read = fn opts -> Operation.new(Keyword.merge([method: :get, permissions: ["usage:read"]], opts)) end

    [
      read.(
        name: "usage_app_overview_get",
        path: "/v1/usage/apps/:app_id/overview",
        summary: "Usage overview of one app: active installations (1/7/30/90 days), sessions, events and change",
        description:
          "`configured: false` (and no figures) when product analytics is not set up for the app: no app key and " <>
            "no data. Active installations are distinct installations per window; never sum daily values.",
        input: %{type: "object", properties: %{app_id: app_id(), range: range}, required: ["app_id"]},
        run: &__MODULE__.app_overview/2
      ),
      read.(
        name: "usage_app_versions_get",
        path: "/v1/usage/apps/:app_id/versions",
        summary: "Usage of one app by app version: active installations, sessions, events and share",
        description: "`configured: false` (and no versions) when product analytics is not set up for the app.",
        input: %{type: "object", properties: %{app_id: app_id(), range: range}, required: ["app_id"]},
        run: &__MODULE__.app_versions/2
      ),
      read.(
        name: "usage_app_errors_list",
        path: "/v1/usage/apps/:app_id/errors",
        summary: "Most frequent errors of one app (grouped), with count, affected sessions and users, versions",
        description:
          "Error groups of the period, most frequent first (`size`, default 20). `configured: false` (and no " <>
            "errors) when product analytics is not set up for the app.",
        input: %{
          type: "object",
          properties: %{
            app_id: app_id(),
            range: range,
            size: %{type: "integer", minimum: 1, maximum: 100, description: "Number of error groups (default 20)"}
          },
          required: ["app_id"]
        },
        run: &__MODULE__.app_errors/2
      )
    ]
  end

  defp keys do
    key_attrs = %{
      app_id: app_id(),
      platform: %{type: "string", enum: AppKey.platforms()},
      label: %{type: "string", maxLength: 80},
      telemetry_integration_id: %{
        type: "string",
        description: "Generic telemetry integration of the same app that receives error reports"
      }
    }

    [
      op(
        name: "usage_keys_list",
        method: :get,
        path: "/v1/usage/keys",
        read_only?: true,
        summary: "List the analytics app keys (without the key itself), newest first, revoked keys last",
        paginated?: true,
        input: %{type: "object", properties: %{app_id: app_id()}},
        run: &__MODULE__.list_keys/2
      ),
      op(
        name: "usage_key_create",
        method: :post,
        path: "/v1/usage/keys",
        summary: "Create an analytics app key for an app; the key is returned only in this answer",
        input: %{type: "object", properties: key_attrs, required: ["app_id", "platform"]},
        run: &__MODULE__.create_key/2
      ),
      op(
        name: "usage_key_update",
        method: :patch,
        path: "/v1/usage/keys/:id",
        idempotent?: true,
        summary: "Change label, platform, app or error-report integration of a key",
        input: %{type: "object", properties: Map.put(key_attrs, :id, id()), required: ["id"]},
        run: &__MODULE__.update_key/2
      ),
      op(
        name: "usage_key_disable",
        method: :post,
        path: "/v1/usage/keys/:id/disable",
        idempotent?: true,
        summary: "Pause a key: events sent with it are rejected until it is enabled again",
        input: %{type: "object", properties: %{id: id()}, required: ["id"]},
        run: &__MODULE__.disable_key/2
      ),
      op(
        name: "usage_key_enable",
        method: :post,
        path: "/v1/usage/keys/:id/enable",
        idempotent?: true,
        summary: "Enable a paused key again",
        input: %{type: "object", properties: %{id: id()}, required: ["id"]},
        run: &__MODULE__.enable_key/2
      ),
      op(
        name: "usage_key_revoke",
        method: :post,
        path: "/v1/usage/keys/:id/revoke",
        destructive?: true,
        summary: "Revoke a key for good: every further request with it is rejected",
        input: %{type: "object", properties: %{id: id()}, required: ["id"]},
        run: &__MODULE__.revoke_key/2
      ),
      op(
        name: "usage_key_rotate",
        method: :post,
        path: "/v1/usage/keys/:id/rotate",
        destructive?: true,
        summary:
          "Replace a key: a new key (returned only in this answer) for the same app and platform; the old one " <>
            "keeps working for the grace period (0 = revoked at once)",
        input: %{
          type: "object",
          properties: %{id: id(), grace_days: %{type: "integer", minimum: 0, maximum: 365}},
          required: ["id"]
        },
        run: &__MODULE__.rotate_key/2
      )
    ]
  end

  defp features do
    attrs = %{
      app_id: %{type: ["string", "null"], description: "App id; empty for all apps"},
      feature_key: %{type: "string", maxLength: 50, description: "Key as in the feature_state event"},
      label: %{type: "string", maxLength: 80},
      description: %{type: ["string", "null"], maxLength: 500},
      usage_events: %{type: "array", items: %{type: "string", maxLength: 60}, maxItems: 20},
      feature_request_id: %{type: ["string", "null"]},
      position: %{type: "integer"}
    }

    [
      op(
        name: "usage_feature_definitions_list",
        method: :get,
        path: "/v1/usage/feature-definitions",
        read_only?: true,
        summary: "List the feature definitions (feature_state keys and usage events) of the workspace",
        paginated?: true,
        run: &__MODULE__.list_features/2
      ),
      op(
        name: "usage_feature_definition_create",
        method: :post,
        path: "/v1/usage/feature-definitions",
        summary: "Define a feature (key, label, usage events) for one app or all apps",
        input: %{type: "object", properties: attrs, required: ["feature_key", "label"]},
        run: &__MODULE__.create_feature/2
      ),
      op(
        name: "usage_feature_definition_update",
        method: :patch,
        path: "/v1/usage/feature-definitions/:id",
        idempotent?: true,
        summary: "Change a feature definition",
        input: %{type: "object", properties: Map.put(attrs, :id, id()), required: ["id"]},
        run: &__MODULE__.update_feature/2
      ),
      op(
        name: "usage_feature_definition_delete",
        method: :delete,
        path: "/v1/usage/feature-definitions/:id",
        destructive?: true,
        summary: "Delete a feature definition (reported states are kept)",
        input: %{type: "object", properties: %{id: id()}, required: ["id"]},
        run: &__MODULE__.delete_feature/2
      )
    ]
  end

  defp flags do
    attrs = %{
      app_id: app_id(),
      flag_key: %{type: "string", maxLength: 50},
      value: %{type: "string", maxLength: 1000},
      environment: %{type: "string", enum: ["", "debug", "release"], description: "Empty for all builds"},
      description: %{type: ["string", "null"], maxLength: 300},
      enabled: %{type: "boolean"}
    }

    [
      op(
        name: "usage_flags_list",
        method: :get,
        path: "/v1/usage/flags",
        read_only?: true,
        summary: "List the feature flags (optionally of one app)",
        paginated?: true,
        input: %{type: "object", properties: %{app_id: app_id()}},
        run: &__MODULE__.list_flags/2
      ),
      op(
        name: "usage_flag_create",
        method: :post,
        path: "/v1/usage/flags",
        summary: "Create a feature flag (values are visible to anyone with the public app key: no secrets)",
        input: %{type: "object", properties: attrs, required: ["app_id", "flag_key"]},
        run: &__MODULE__.create_flag/2
      ),
      op(
        name: "usage_flag_update",
        method: :patch,
        path: "/v1/usage/flags/:id",
        idempotent?: true,
        summary: "Change a feature flag",
        input: %{type: "object", properties: Map.put(attrs, :id, id()), required: ["id"]},
        run: &__MODULE__.update_flag/2
      ),
      op(
        name: "usage_flag_delete",
        method: :delete,
        path: "/v1/usage/flags/:id",
        destructive?: true,
        summary: "Delete a feature flag",
        input: %{type: "object", properties: %{id: id()}, required: ["id"]},
        run: &__MODULE__.delete_flag/2
      )
    ]
  end

  defp settings do
    props = %{
      raw_retention_days: %{type: "integer", minimum: 60, maximum: 730},
      aggregate_retention_days: %{type: "integer", minimum: 0, maximum: 3650, description: "0 or 365–3650"},
      store_debug_events: %{type: "boolean"},
      daily_event_limit: %{type: "integer", minimum: 1000, maximum: 50_000_000},
      max_events_per_session: %{type: "integer", minimum: 100, maximum: 100_000},
      feature_state_max_age_days: %{type: "integer", minimum: 1, maximum: 365},
      geo_enabled: %{type: "boolean"},
      user_hash_enabled: %{type: "boolean"},
      debug_raw_retention_days: %{type: "integer", minimum: 0, maximum: 730, description: "0 or 7–730"},
      max_errors_per_day: %{type: "integer", minimum: 100, maximum: 1_000_000}
    }

    [
      op(
        name: "usage_settings_get",
        method: :get,
        path: "/v1/usage/settings",
        read_only?: true,
        summary: "Read the product analytics settings (retention, limits, debug builds, geo, daily user hash)",
        run: &__MODULE__.get_settings/2
      ),
      op(
        name: "usage_settings_update",
        method: :patch,
        path: "/v1/usage/settings",
        idempotent?: true,
        summary: "Change product analytics settings (fields left out keep their value)",
        input: %{type: "object", properties: props},
        run: &__MODULE__.update_settings/2
      )
    ]
  end

  defp erase do
    [
      op(
        name: "usage_installation_erase",
        method: :post,
        path: "/v1/usage/apps/:app_id/installations/:installation_id/erase",
        destructive?: true,
        summary:
          "Delete every event, session and error report of one installation id of an app (data subject request); " <>
            "needs confirm with the app id",
        input: %{
          type: "object",
          properties: %{
            app_id: app_id(),
            installation_id: %{type: "string", minLength: 8, maxLength: 64},
            confirm: %{type: "string", description: "The app id again, to confirm the deletion"}
          },
          required: ["app_id", "installation_id"]
        },
        run: &__MODULE__.erase_installation/2
      ),
      op(
        name: "usage_app_data_erase",
        method: :post,
        path: "/v1/usage/apps/:app_id/erase",
        destructive?: true,
        summary: "Delete all analytics data (raw and aggregated) of an app; keys stay. Needs confirm with the app id",
        input: %{
          type: "object",
          properties: %{
            app_id: app_id(),
            confirm: %{type: "string", description: "The app id again, to confirm the deletion"}
          },
          required: ["app_id"]
        },
        run: &__MODULE__.erase_app/2
      )
    ]
  end

  # ------------------------------------------------------------------------------------------------ reads

  @doc false
  def app_overview(actor, input) do
    with_app(actor, input, fn app, filters ->
      case Metrics.overview(actor, filters) do
        nil ->
          {:error, :not_found}

        overview ->
          %{
            app_name: app.name,
            active_installations: overview.windows,
            current: overview.current,
            previous: overview.previous,
            change: overview.change,
            partial: overview.partial,
            has_installations: overview.has_installations
          }
      end
    end)
  end

  @doc false
  def app_versions(actor, input) do
    with_app(actor, input, fn _app, filters ->
      versions =
        actor
        |> Metrics.breakdown(filters, :app_version)
        |> List.wrap()
        |> Enum.map(&(&1 |> Map.delete(:value) |> Map.put(:version, &1.value)))

      %{versions: versions}
    end)
  end

  @doc false
  def app_errors(actor, input) do
    with_app(actor, input, fn _app, filters ->
      case Errors.groups(actor, filters, limit: input["size"] || 20, offset: 0) do
        nil -> {:error, :not_found}
        %{groups: groups, total: total} -> %{total: total, errors: groups}
      end
    end)
  end

  # An accessible app (else 404); without product analytics only `configured: false`.
  defp with_app(actor, %{"app_id" => app_id} = input, fun) do
    case Query.accessible_app(actor, app_id) do
      nil ->
        {:error, :not_found}

      app ->
        range = input["range"] || "30d"
        filters = range_filters(actor, app.id, range)
        base = %{app_id: app.id, configured: configured?(actor, app.id), range: range}
        base = Map.merge(base, %{from: filters.from, to: filters.to})

        if base.configured do
          case fun.(app, filters) do
            {:error, _} = error -> error
            data -> {:ok, Map.merge(base, data)}
          end
        else
          {:ok, base}
        end
    end
  end

  # The same day as in the sales figures (`MetriOwl.Sales.Home.last_day/2`), here as a UTC day.
  defp range_filters(actor, app_id, "last_day") do
    day = actor |> MetriOwl.Sales.Home.last_day() |> Date.to_iso8601()
    Filters.parse(%{"app" => app_id, "range" => "custom", "from" => day, "to" => day})
  end

  defp range_filters(_actor, app_id, range), do: Filters.parse(%{"app" => app_id, "range" => range})

  # Set up: the app has an app key that is not revoked, or analytics data arrived for it.
  defp configured?(actor, app_id) do
    AppKey
    |> Ash.Query.filter(app_id == ^app_id and status != "revoked")
    |> Ash.exists?(Tenancy.system_opts(actor.tenant_id)) or
      Enum.any?(Metrics.apps(actor), &(&1.app.id == app_id and &1.has_data))
  end

  # ------------------------------------------------------------------------------------------------ keys

  @doc false
  def list_keys(actor, input) do
    rejections = rejections(actor)

    {:ok,
     actor
     |> Keys.list(input["app_id"])
     |> Enum.map(&(&1 |> key_map() |> Map.put(:rejections_7d, Map.get(rejections, &1.id, []))))}
  end

  @doc false
  def create_key(actor, input) do
    attrs = Map.take(input, ~w(app_id platform label telemetry_integration_id))

    case Keys.create(actor, attrs) do
      {:ok, key} -> {:created, with_secret(key)}
      error -> error
    end
  end

  @doc false
  def update_key(actor, %{"id" => id} = input) do
    attrs = Map.take(input, ~w(app_id platform label telemetry_integration_id))
    actor |> Keys.update(id, attrs) |> key_result()
  end

  @doc false
  def disable_key(actor, %{"id" => id}), do: actor |> Keys.disable(id) |> key_result()

  @doc false
  def enable_key(actor, %{"id" => id}), do: actor |> Keys.enable(id) |> key_result()

  @doc false
  def revoke_key(actor, %{"id" => id}), do: actor |> Keys.revoke(id) |> key_result()

  @doc false
  def rotate_key(actor, %{"id" => id} = input) do
    case Keys.rotate(actor, id, Map.get(input, "grace_days", 30)) do
      {:ok, key} -> {:created, Map.put(with_secret(key), :replaces_id, id)}
      error -> key_result(error)
    end
  end

  defp key_result({:ok, %AppKey{} = key}), do: {:ok, key_map(key)}
  defp key_result({:error, %UserError{en: "Key not found."}}), do: {:error, :not_found}
  defp key_result(other), do: other

  defp key_map(%AppKey{} = key) do
    %{
      id: key.id,
      app_id: key.app_id,
      platform: key.platform,
      label: key.label,
      status: key.status,
      key_prefix: String.slice(key.key || "", 0, 9),
      telemetry_integration_id: key.telemetry_integration_id,
      replaced_by_id: key.replaced_by_id,
      created_by: key.created_by,
      expires_at: key.expires_at,
      disabled_at: key.disabled_at,
      revoked_at: key.revoked_at,
      last_used_at: key.last_used_at,
      created_at: key.created_at
    }
  end

  # The full key goes out once, right after it was created (`appKey`, a name the answer clean-up keeps).
  defp with_secret(%AppKey{} = key), do: key |> key_map() |> Map.put(:app_key, key.key)

  defp rejections(actor) do
    actor.tenant_id
    |> Rejections.summary()
    |> Enum.group_by(& &1.key_id, &Map.take(&1, [:reason, :count]))
  rescue
    _ -> %{}
  end

  # ------------------------------------------------------------------------------------------------ features

  @doc false
  def list_features(actor, _input), do: {:ok, Enum.map(Features.list_all(actor), &feature_map/1)}

  @doc false
  def create_feature(actor, input), do: save_feature(actor, Map.delete(input, "id"))

  @doc false
  def update_feature(actor, %{"id" => _} = input) do
    save_feature(actor, input)
  end

  defp save_feature(actor, input) do
    attrs =
      input
      |> rename("feature_key", "key")
      |> Map.take(~w(id app_id key label description usage_events feature_request_id position))

    case Features.save(actor, attrs) do
      {:ok, feature} -> if attrs["id"], do: {:ok, feature_map(feature)}, else: {:created, feature_map(feature)}
      error -> not_found(error)
    end
  end

  @doc false
  def delete_feature(actor, %{"id" => id}), do: actor |> Features.delete(id) |> not_found()

  defp feature_map(%Feature{} = f) do
    %{
      id: f.id,
      app_id: f.app_id,
      feature_key: f.key,
      label: f.label,
      description: f.description,
      usage_events: f.usage_events,
      feature_request_id: f.feature_request_id,
      position: f.position,
      created_at: f.created_at,
      updated_at: f.updated_at
    }
  end

  # ------------------------------------------------------------------------------------------------ flags

  @doc false
  def list_flags(actor, input), do: {:ok, Enum.map(Flags.list(actor, input["app_id"]), &flag_map/1)}

  @doc false
  def create_flag(actor, input), do: save_flag(actor, Map.delete(input, "id"))

  @doc false
  def update_flag(actor, %{"id" => _} = input), do: save_flag(actor, input)

  defp save_flag(actor, input) do
    attrs = input |> rename("flag_key", "key") |> Map.take(~w(id app_id key value environment description enabled))

    case Flags.save(actor, attrs) do
      {:ok, flag} -> if attrs["id"], do: {:ok, flag_map(flag)}, else: {:created, flag_map(flag)}
      error -> not_found(error)
    end
  end

  @doc false
  def delete_flag(actor, %{"id" => id}), do: actor |> Flags.delete(id) |> not_found()

  defp flag_map(%FeatureFlag{} = f) do
    %{
      id: f.id,
      app_id: f.app_id,
      flag_key: f.key,
      value: f.value,
      environment: f.environment,
      description: f.description,
      enabled: f.enabled,
      created_at: f.created_at,
      updated_at: f.updated_at
    }
  end

  # ------------------------------------------------------------------------------------------------ settings

  @doc false
  def get_settings(actor, _input) do
    with :ok <- Config.require_admin(actor) do
      {:ok, settings_map(Config.for_actor(actor))}
    end
  end

  @doc false
  def update_settings(actor, input) do
    case Config.update(actor, input) do
      {:ok, settings} -> {:ok, settings_map(settings)}
      error -> error
    end
  end

  defp settings_map(settings), do: Map.put(settings, :geo_mode, Geo.mode())

  # ------------------------------------------------------------------------------------------------ erase

  @doc false
  def erase_installation(actor, %{"app_id" => app_id, "installation_id" => installation_id} = input) do
    with :ok <- confirmed(input, app_id),
         {:ok, counts} <- Privacy.erase_installation(actor, app_id, installation_id) do
      {:ok, Map.put(counts, :app_id, app_id)}
    end
  end

  @doc false
  def erase_app(actor, %{"app_id" => app_id} = input) do
    with :ok <- confirmed(input, app_id),
         {:ok, rows} <- Privacy.erase_app(actor, app_id) do
      {:ok, %{app_id: app_id, rows: rows}}
    end
  end

  defp confirmed(%{"confirm" => confirm}, app_id) when is_binary(confirm) and confirm == app_id, do: :ok

  defp confirmed(_input, _app_id),
    do:
      {:error,
       UserError.new(
         "Zur Bestätigung bitte die App-ID in „confirm“ angeben. Es wurde nichts gelöscht.",
         "To confirm, send the app id in “confirm”. Nothing was deleted."
       )}

  # ------------------------------------------------------------------------------------------------ helpers

  defp rename(map, from, to) do
    case Map.fetch(map, from) do
      {:ok, value} -> map |> Map.delete(from) |> Map.put(to, value)
      :error -> map
    end
  end

  defp not_found({:error, %UserError{en: en}}) when en in ["Feature not found.", "Flag not found."],
    do: {:error, :not_found}

  defp not_found(other), do: other
end
