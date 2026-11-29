defmodule MetriOwl.ProductAnalytics.Config do
  @moduledoc """
  Analytics settings of a tenant (`pa_settings`, one row `id = "default"`; a missing row means the defaults).

  | Setting | Default | Range | Meaning |
  |---|---|---|---|
  | `raw_retention_days` | 180 | 60–730 | raw events, sessions and inactive installations are deleted after this many days |
  | `aggregate_retention_days` | 0 | 0 or 365–3650 | daily aggregates (no installation ids); 0 = keep |
  | `store_debug_events` | true | – | `false` = events with `isDebug: true` are accepted but not stored |
  | `daily_event_limit` | 1 000 000 | 1 000–50 000 000 | events per tenant and UTC day (per node), then 429 |
  | `max_events_per_session` | 5 000 | 100–100 000 | further events of a session are dropped (abuse protection) |
  | `feature_state_max_age_days` | 30 | 1–365 | an installation's feature state older than this is *stale* |
  | `geo_enabled` | false | – | country/region of events from a GeoIP lookup of the sender's IP (not stored) |
  | `user_hash_enabled` | true | – | daily user hash from IP and User-Agent (Aptabase "daily users"); off deletes the salts |
  | `debug_raw_retention_days` | 0 | 0 or 7–730 | raw events of debug builds are deleted earlier; 0 = like release builds |
  | `max_errors_per_day` | 10 000 | 100–1 000 000 | error reports per tenant and UTC day (per node), then 403 |

  `update/2` is admin-only (`require_admin/1`) and audited as `product_analytics.settings_updated`.
  """

  alias MetriOwl.{Actor, Audit, Tenancy, UserError}
  alias MetriOwl.ProductAnalytics.Setting

  @defaults %{
    raw_retention_days: 180,
    aggregate_retention_days: 0,
    store_debug_events: true,
    daily_event_limit: 1_000_000,
    max_events_per_session: 5000,
    feature_state_max_age_days: 30,
    geo_enabled: false,
    user_hash_enabled: true,
    debug_raw_retention_days: 0,
    max_errors_per_day: 10_000
  }

  @ranges %{
    raw_retention_days: 60..730,
    daily_event_limit: 1000..50_000_000,
    max_events_per_session: 100..100_000,
    feature_state_max_age_days: 1..365,
    max_errors_per_day: 100..1_000_000
  }

  @type t :: %{
          raw_retention_days: pos_integer(),
          aggregate_retention_days: non_neg_integer(),
          store_debug_events: boolean(),
          daily_event_limit: pos_integer(),
          max_events_per_session: pos_integer(),
          feature_state_max_age_days: pos_integer(),
          geo_enabled: boolean(),
          user_hash_enabled: boolean(),
          debug_raw_retention_days: non_neg_integer(),
          max_errors_per_day: pos_integer()
        }

  @doc "Default settings."
  @spec defaults() :: t()
  def defaults, do: @defaults

  @doc "Settings of a tenant (system read; used by ingestion and maintenance)."
  @spec get(String.t()) :: t()
  def get(tenant_id) when is_binary(tenant_id) do
    case Ash.get(Setting, "default", Tenancy.system_opts(tenant_id, not_found_error?: false)) do
      {:ok, %Setting{} = row} -> from_row(row)
      _ -> @defaults
    end
  end

  @doc "Settings as seen by a tenant member."
  @spec for_actor(Actor.t()) :: t()
  def for_actor(%Actor{} = actor) do
    case Ash.get(Setting, "default", Tenancy.opts(actor, not_found_error?: false)) do
      {:ok, %Setting{} = row} -> from_row(row)
      _ -> @defaults
    end
  rescue
    _ -> @defaults
  end

  @doc false
  def from_row(row), do: Map.new(Map.keys(@defaults), &{&1, Map.get(row, &1)})

  @doc """
  Updates the settings (admins). `params` has string or atom keys; unknown keys are ignored, missing keys keep their
  value. Returns `{:ok, settings}` or `{:error, %UserError{}}`.
  """
  @spec update(Actor.t(), map()) :: {:ok, t()} | {:error, UserError.t()}
  def update(%Actor{} = actor, params) when is_map(params) do
    with :ok <- require_admin(actor),
         current = for_actor(actor),
         {:ok, values} <- parse(params, current) do
      opts = Tenancy.opts(actor)

      result =
        case Ash.get(Setting, "default", Keyword.put(opts, :not_found_error?, false)) do
          {:ok, %Setting{} = row} ->
            row |> Ash.Changeset.for_update(:update, values) |> Ash.update(opts)

          _ ->
            Setting |> Ash.Changeset.for_create(:create, Map.put(values, :id, "default")) |> Ash.create(opts)
        end

      case result do
        {:ok, row} ->
          changed = for {key, value} <- values, Map.get(current, key) != value, into: %{}, do: {key, value}

          # Without the hash the salts must not outlive the decision (hashes become unlinkable at once).
          if changed[:user_hash_enabled] == false,
            do: MetriOwl.Insights.SQL.run(actor.tenant_id, fn -> MetriOwl.ProductAnalytics.UserHash.purge_all() end)

          Audit.log(actor.tenant_id, "product_analytics.settings_updated",
            entity_type: "product_analytics_settings",
            entity_id: "default",
            detail: changed,
            actor: actor
          )

          {:ok, from_row(row)}

        {:error, _} ->
          {:error, UserError.new("Einstellungen konnten nicht gespeichert werden.", "Settings could not be saved.")}
      end
    end
  end

  defp parse(params, current) do
    Enum.reduce_while(@defaults, {:ok, %{}}, fn {key, _default}, {:ok, acc} ->
      raw = Map.get(params, key, Map.get(params, Atom.to_string(key), :missing))

      case value(key, raw, Map.fetch!(current, key)) do
        {:ok, value} -> {:cont, {:ok, Map.put(acc, key, value)}}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  defp value(_key, :missing, current), do: {:ok, current}

  defp value(key, raw, _current) when key in [:store_debug_events, :geo_enabled, :user_hash_enabled],
    do: {:ok, raw in [true, "true", "1", "on"]}

  defp value(:debug_raw_retention_days, raw, _current) do
    case integer(raw) do
      0 -> {:ok, 0}
      n when is_integer(n) and n in 7..730 -> {:ok, n}
      _ -> range_error(:debug_raw_retention_days)
    end
  end

  defp value(:aggregate_retention_days, raw, _current) do
    case integer(raw) do
      0 -> {:ok, 0}
      n when is_integer(n) and n in 365..3650 -> {:ok, n}
      _ -> range_error(:aggregate_retention_days)
    end
  end

  defp value(key, raw, _current) do
    n = integer(raw)
    if is_integer(n) and n in Map.fetch!(@ranges, key), do: {:ok, n}, else: range_error(key)
  end

  defp integer(n) when is_integer(n), do: n

  defp integer(raw) when is_binary(raw) do
    case Integer.parse(String.trim(raw)) do
      {n, ""} -> n
      _ -> nil
    end
  end

  defp integer(_), do: nil

  defp range_error(:raw_retention_days),
    do: {:error, UserError.new("Rohdaten: 60 bis 730 Tage.", "Raw data: 60 to 730 days.")}

  defp range_error(:aggregate_retention_days),
    do:
      {:error,
       UserError.new(
         "Tagesaggregate: 0 (unbegrenzt) oder 365 bis 3650 Tage.",
         "Daily aggregates: 0 (unlimited) or 365 to 3650 days."
       )}

  defp range_error(:daily_event_limit),
    do:
      {:error,
       UserError.new("Tageslimit: 1 000 bis 50 000 000 Ereignisse.", "Daily limit: 1,000 to 50,000,000 events.")}

  defp range_error(:max_events_per_session),
    do: {:error, UserError.new("Ereignisse pro Sitzung: 100 bis 100 000.", "Events per session: 100 to 100,000.")}

  defp range_error(:debug_raw_retention_days),
    do:
      {:error,
       UserError.new(
         "Rohdaten von Debug-Builds: 0 (wie Release) oder 7 bis 730 Tage.",
         "Raw data of debug builds: 0 (as release builds) or 7 to 730 days."
       )}

  defp range_error(:max_errors_per_day),
    do:
      {:error, UserError.new("Fehlerberichte pro Tag: 100 bis 1 000 000.", "Error reports per day: 100 to 1,000,000.")}

  defp range_error(:feature_state_max_age_days),
    do:
      {:error,
       UserError.new("Gültigkeit des Funktionsstatus: 1 bis 365 Tage.", "Feature state validity: 1 to 365 days.")}

  @doc """
  `:ok` for admins: a signed-in admin, or an API token of an admin with the effective permission `usage:manage`
  (REST/MCP, `MetriOwl.ProductAnalytics.APIOperations`); everyone else gets the user error.
  """
  def require_admin(%Actor{kind: :user} = actor) do
    if Actor.admin?(actor), do: :ok, else: {:error, forbidden()}
  end

  def require_admin(%Actor{kind: :api_token} = actor) do
    if Actor.admin?(actor) and Actor.permitted?(actor, "usage:manage"), do: :ok, else: {:error, forbidden()}
  end

  def require_admin(_actor), do: {:error, forbidden()}

  @doc false
  def forbidden,
    do:
      UserError.new(
        "Nur Administratoren dürfen Product Analytics verwalten.",
        "Only administrators can manage product analytics."
      )
end
