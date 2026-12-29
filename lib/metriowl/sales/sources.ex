defmodule MetriOwl.Sales.Sources do
  @moduledoc """
  Management of sales data sources (`SalesSource`, one per store account: an Apple vendor number or a Google Play
  Cloud Storage bucket). **Owner: Apple agent (2).
  Consumer: UI agent (`/settings/sales`), `Sales.Metrics` (availability), notifications.**

  ## Rules

  * Every function takes the actor. All of it is **tenant-admin only** (sources, imports and capabilities are admin
    data); non-admins get `{:error, UserError}` (mutations) or `[]` / "not found" (reads). The sync itself runs as the
    system actor (`Sales.Sync`). API credentials of an admin need the effective permission `sales:manage`;
    `disconnect/2` and `purge/2` additionally need a credential confirmed by step-up (`MetriOwl.Auth.StepUp.verify/3`),
    like the step-up the web asks for.
  * Plain maps are returned (`t:source/0`), never Ash structs, **never** secrets (no key, no token, no connection
    credentials). `last_error` is sanitised text `"<code>: <english text>"`; `last_error_code` is the stable code, use
    `error_message/2` for the localised text.
  * Audit events (`MetriOwl.Audit.log/3`, no secrets in `detail`): `sales.source_connected`,
    `sales.source_updated`, `sales.source_disconnected`, `sales.source_purged`, `sales.access_checked`,
    `sales.resync_requested`, `sales.sync_requested` ("sync now"), `sales.analytics_requested`.
  * Demo mode: sources have `demo: true`; nothing is ever sent to Apple (`connect/2` is refused, `check_access/2`
    answers `"ok"` without a request).

  ## Google Play sources

  `connect(actor, %{store: "google_play", google_play_connection_id:, gcs_bucket:})` links an existing, enabled Google
  Play connection (the service account of the review sync) with the bucket id from the Play Console (*Download
  reports*, `pubsite_prod_rev_…`; a pasted `gs://bucket/…` is normalised). One source per bucket; `history_from`
  defaults to the first day of the month 24 months ago (UTC). `vendor_number` does not exist for Google sources. The
  capabilities (`check_access/2`) are per report type under the keys `"sales"` (`sales/`), `"finance"` (`earnings/`) and
  `"analytics"` (`stats/installs/`), each `"ok" | "forbidden" | "empty" | "unknown"`;
  `Sales.Google.Errors.capability_hint/3` says which Play Console permission is missing. Deleting the Google connection
  nilifies `google_play_connection_id` (the source becomes `disconnected` at the next pass, data kept). `status/1` adds
  `google: %{months:, missing_months:}` instead of daily gaps. `request_analytics/2` does not apply to Google
  (`{:error, UserError}`), `request_resync/4` re-imports the months of the range.

  ## Source lifecycle

  `status` is `"new"` (just connected, nothing imported), `"backfilling"` (initial history import running),
  `"ok"`, `"attention"` (401/403, lost permission or unexpected report format: user action needed), `"error"`
  (transient), `"paused"` (disabled, or its connection is disabled; data kept), `"disconnected"` (connection removed or
  `disconnect/2`; data kept, read-only). `purge/2` deletes the source and all of its data (cascade) – the UI asks for
  step-up authentication first.

  ## Capabilities (`capabilities`)

  Result of the permission probe (`check_access/2`), stored in `capabilities_json`:
  `%{"sales" => "ok", "subscriptions" => "ok", "finance" => "forbidden", "analytics" => "unknown",
  "checked_at" => "2026-11-04T09:00:00Z"}`; each report type is `"ok" | "forbidden" | "unknown"`. The UI explains which
  App Store Connect role is missing (Sales/Finance/Admin/Account Holder; creating analytics requests needs Admin).
  """

  require Ash.Query

  alias MetriOwl.{Actor, Audit, DemoMode, Repo, Tenancy, UserError}
  alias MetriOwl.Reviews.{AppStoreConnection, GooglePlayConnection}
  alias MetriOwl.Sales.Apple.{AnalyticsReports, Client, Errors}
  alias MetriOwl.Sales.{Filters, Google, Importer, Insights, SalesImport, SalesSource}
  alias MetriOwl.Workers.SalesSync

  @type capability :: String.t()
  @type capabilities :: %{String.t() => capability() | String.t()}

  @type source :: %{
          id: String.t(),
          store: String.t(),
          name: String.t(),
          connection_id: String.t() | nil,
          vendor_number: String.t() | nil,
          google_play_connection_id: String.t() | nil,
          gcs_bucket: String.t() | nil,
          enabled: boolean(),
          sales_enabled: boolean(),
          subscriptions_enabled: boolean(),
          finance_enabled: boolean(),
          analytics_enabled: boolean(),
          demo: boolean(),
          status: String.t(),
          capabilities: capabilities(),
          sales_synced_through: Date.t() | nil,
          history_from: Date.t() | nil,
          finance_synced_through: String.t() | nil,
          last_sync_started_at: DateTime.t() | nil,
          last_success_at: DateTime.t() | nil,
          last_error: String.t() | nil,
          last_error_code: atom() | nil,
          last_error_at: DateTime.t() | nil,
          rate_limited_until: DateTime.t() | nil,
          analytics: %{String.t() => map()},
          resync_requested_at: DateTime.t() | nil,
          created_at: DateTime.t() | nil
        }

  @typedoc "Attributes of `connect/2` and `update/3` (atom keys; unknown keys are ignored)."
  @type attrs :: %{
          optional(:store) => String.t(),
          optional(:google_play_connection_id) => String.t(),
          optional(:gcs_bucket) => String.t(),
          optional(:connection_id) => String.t(),
          optional(:name) => String.t(),
          optional(:vendor_number) => String.t(),
          optional(:enabled) => boolean(),
          optional(:sales_enabled) => boolean(),
          optional(:subscriptions_enabled) => boolean(),
          optional(:finance_enabled) => boolean(),
          optional(:analytics_enabled) => boolean(),
          optional(:history_from) => Date.t()
        }

  @type freshness :: %{
          state: :fresh | :stale | :never | :paused | :disconnected,
          data_through: Date.t() | nil,
          days_behind: non_neg_integer() | nil,
          last_success_at: DateTime.t() | nil
        }

  @typedoc """
  `gaps` – report days inside the history window that are neither imported nor known to be empty. Extra keys:
  `rate_limit` (`%{limited?: boolean, until: DateTime | nil}`), `import_counts` (imports per status), `analytics` and
  `analytics_apps` (apps of the connection with the state of their analytics request, empty while analytics is off).
  """
  @type status_entry :: %{
          source: source(),
          freshness: freshness(),
          gaps: [Date.t()],
          pending_imports: non_neg_integer(),
          last_error: String.t() | nil
        }

  @flags ~w(enabled sales_enabled subscriptions_enabled finance_enabled analytics_enabled)a
  @updatable ~w(name history_from connection_id google_play_connection_id gcs_bucket)a ++ @flags
  @google_kinds ["google_sales", "google_earnings", "google_installs"]
  @daily_kinds ["sales", "subscription_event", "subscription_state"]

  # ------------------------------------------------------------------------------------------------ reads

  @doc "All sources of the workspace, newest first. Admin only; `[]` otherwise."
  @spec list(Actor.t()) :: [source()]
  def list(actor) do
    case require_admin(actor) do
      :ok ->
        SalesSource
        |> Ash.Query.sort(created_at: :desc)
        |> Ash.read!(Tenancy.opts(actor))
        |> Enum.map(&to_map/1)

      _ ->
        []
    end
  end

  @doc "One source. `{:error, UserError}` when unknown or not accessible."
  @spec get(Actor.t(), String.t()) :: {:ok, source()} | {:error, UserError.t()}
  def get(actor, id) do
    with :ok <- require_admin(actor),
         {:ok, source} <- fetch(actor, id) do
      {:ok, to_map(source)}
    else
      _ -> not_found()
    end
  end

  @doc "Freshness, gaps, pending imports and last error per source (for the settings page)."
  @spec status(Actor.t()) :: [status_entry()]
  def status(actor) do
    case require_admin(actor) do
      :ok ->
        today = Filters.pacific_today()

        SalesSource
        |> Ash.Query.sort(created_at: :desc)
        |> Ash.read!(Tenancy.opts(actor))
        |> Enum.map(
          &status_entry(actor.tenant_id, &1, if(&1.store == "google_play", do: Date.utc_today(), else: today))
        )

      _ ->
        []
    end
  end

  # Google Play: monthly files, no daily gaps. `google.months` = months with a complete import per report type,
  # `google.missing_months` = months without a complete sales import between the first imported month and now.
  defp status_entry(tenant_id, %{store: "google_play"} = source, today) do
    window = Date.beginning_of_month(source.history_from || Date.shift(today, month: -24))
    imports = Importer.list_imports(tenant_id, source.id, @google_kinds, window)
    map = to_map(source)

    complete = fn kind ->
      imports
      |> Enum.filter(&(&1.kind == kind and &1.status == "complete"))
      |> Enum.map(& &1.period_start)
      |> Enum.uniq()
      |> Enum.sort(Date)
    end

    sales_months = complete.("google_sales")

    missing =
      case sales_months do
        [first | _] when source.sales_enabled ->
          first |> months_until(Date.beginning_of_month(today)) |> Enum.reject(&(&1 in sales_months))

        _ ->
          []
      end

    through = source.sales_synced_through

    %{
      source: map,
      freshness: freshness(source, through, today),
      gaps: [],
      pending_imports: Enum.count(imports, &(&1.status in ["pending", "error", "partial"])),
      last_error: source.last_error,
      rate_limit: rate_limit(source),
      import_counts: Enum.frequencies_by(imports, & &1.status),
      analytics: %{},
      analytics_apps: [],
      google: %{
        months: %{sales: sales_months, earnings: complete.("google_earnings"), installs: complete.("google_installs")},
        missing_months: missing
      }
    }
  end

  defp status_entry(tenant_id, source, today) do
    window = window_from(source, today)
    latest = Date.add(today, -1)
    imports = overlapping_imports(tenant_id, source.id, window)
    # an import covers every day of its period (daily reports: one day; e.g. the sample data: the whole year)
    sales =
      for %{kind: "sales"} = import <- imports, day <- covered_days(import, window, latest), reduce: %{} do
        acc ->
          Map.update(acc, day, import.status, &if(&1 in ["complete", "not_available"], do: &1, else: import.status))
      end

    map = to_map(source)

    gaps =
      if Date.compare(window, latest) == :gt,
        do: [],
        else: window |> Date.range(latest) |> Enum.reject(&(Map.get(sales, &1) in ["complete", "not_available"]))

    data_through =
      imports
      |> Enum.filter(&(&1.kind == "sales" and &1.status == "complete"))
      |> Enum.map(&(&1.period_end || &1.period_start))
      |> Enum.max(Date, fn -> nil end)

    %{
      source: map,
      freshness: freshness(source, data_through, today),
      gaps: gaps,
      pending_imports: Enum.count(imports, &(&1.status in ["pending", "error", "partial"])),
      last_error: source.last_error,
      rate_limit: rate_limit(source),
      import_counts: Enum.frequencies_by(imports, & &1.status),
      analytics: map.analytics,
      analytics_apps: analytics_app_states(tenant_id, source, map.analytics)
    }
  end

  # Apps of the connection and where their analytics request stands: "pending" (the next import takes the app on),
  # "needs_admin" (the stored key may not create the request), "waiting", "active", "stopped" or "missing".
  defp analytics_app_states(_tenant_id, %{analytics_enabled: false}, _analytics), do: []
  defp analytics_app_states(_tenant_id, %{connection_id: nil}, _analytics), do: []

  defp analytics_app_states(tenant_id, source, analytics) do
    connection_id = source.connection_id

    MetriOwl.Reviews.App
    |> Ash.Query.filter(connection_id == ^connection_id and not is_nil(apple_id) and apple_id != "")
    |> Ash.Query.sort(name: :asc)
    |> Ash.read!(Tenancy.system_opts(tenant_id))
    |> Enum.map(fn app ->
      entry = Map.get(analytics, app.apple_id, %{})
      state = if is_binary(entry["request_id"]) or entry["state"] == "needs_admin", do: entry["state"], else: "pending"
      %{id: app.id, name: app.name, apple_id: app.apple_id, state: state || "waiting"}
    end)
  end

  defp freshness(%{status: "paused"} = source, through, today), do: freshness_map(:paused, source, through, today)

  defp freshness(%{status: "disconnected"} = source, through, today),
    do: freshness_map(:disconnected, source, through, today)

  defp freshness(source, nil, today), do: freshness_map(:never, source, nil, today)

  defp freshness(source, through, today) do
    behind = Date.diff(Date.add(today, -1), through)
    fresh = if source.store == "google_play", do: 3, else: 2
    freshness_map(if(behind <= fresh, do: :fresh, else: :stale), source, through, today)
  end

  defp months_until(first, last) do
    first |> Stream.iterate(&Date.shift(&1, month: 1)) |> Enum.take_while(&(Date.compare(&1, last) != :gt))
  end

  defp freshness_map(state, source, through, today) do
    %{
      state: state,
      data_through: through,
      days_behind: through && max(Date.diff(Date.add(today, -1), through), 0),
      last_success_at: source.last_success_at
    }
  end

  defp rate_limit(%{rate_limited_until: %DateTime{} = until}) do
    %{limited?: DateTime.compare(until, DateTime.utc_now()) == :gt, until: until}
  end

  defp rate_limit(_), do: %{limited?: false, until: nil}

  # ------------------------------------------------------------------------------------------------ connect

  @doc """
  Connects a store account: `attrs.connection_id` must reference an existing, enabled App Store Connect connection;
  `vendor_number` = digits only; one source per vendor number; `history_from` defaults to 364 Pacific days back (Apple
  keeps daily reports for a year; earlier values are clamped, future ones refused). Creates the source with
  `status: "new"`, audits `sales.source_connected` and queues a first sync. It does **not** probe the permissions:
  the UI calls `check_access/2` explicitly.
  """
  @spec connect(Actor.t(), attrs()) :: {:ok, source()} | {:error, UserError.t()}
  def connect(actor, attrs) do
    attrs = normalize(attrs)
    if attrs[:store] == "google_play", do: connect_google(actor, attrs), else: connect_apple(actor, attrs)
  end

  defp connect_apple(actor, attrs) do
    with :ok <- require_admin(actor),
         :ok <- not_in_demo(),
         {:ok, connection} <- fetch_connection(actor, attrs[:connection_id]),
         {:ok, vendor} <- vendor_number(attrs[:vendor_number]),
         :ok <- vendor_free(actor, vendor),
         {:ok, history_from} <- history_from(attrs[:history_from]),
         {:ok, source} <- create(actor, connection, vendor, history_from, attrs) do
      audit(actor, "sales.source_connected", source, %{
        store: "apple",
        vendor_number: vendor,
        connection_id: connection.id,
        history_from: Date.to_iso8601(history_from)
      })

      enqueue(actor.tenant_id)
      {:ok, to_map(source)}
    end
  end

  defp create(actor, connection, vendor, history_from, attrs) do
    opts = Tenancy.opts(actor)

    params = %{
      store: "apple",
      name: name(attrs[:name], connection, vendor),
      connection_id: connection.id,
      vendor_number: vendor,
      enabled: bool(attrs[:enabled], true),
      sales_enabled: bool(attrs[:sales_enabled], true),
      subscriptions_enabled: bool(attrs[:subscriptions_enabled], true),
      finance_enabled: bool(attrs[:finance_enabled], false),
      analytics_enabled: bool(attrs[:analytics_enabled], false),
      history_from: history_from,
      status: "new"
    }

    case SalesSource |> Ash.Changeset.for_create(:create, params, opts) |> Ash.create(opts) do
      {:ok, source} ->
        {:ok, source}

      {:error, _} ->
        {:error, generic("Die Datenquelle konnte nicht angelegt werden.", "The data source could not be created.")}
    end
  end

  defp name(nil, connection, vendor), do: "#{connection.name} (#{vendor})"

  defp name(value, connection, vendor) do
    case value |> to_string() |> String.trim() do
      "" -> name(nil, connection, vendor)
      text -> String.slice(text, 0, 120)
    end
  end

  defp vendor_number(value) do
    vendor = value |> to_string() |> String.trim()

    if Regex.match?(~r/\A\d{1,20}\z/, vendor),
      do: {:ok, vendor},
      else:
        {:error,
         generic("Die Vendor-Nummer darf nur aus Ziffern bestehen.", "The vendor number must contain digits only.")}
  end

  defp vendor_free(actor, vendor) do
    exists? =
      SalesSource
      |> Ash.Query.filter(store == "apple" and vendor_number == ^vendor)
      |> Ash.exists?(Tenancy.opts(actor))

    if exists?,
      do: {:error, generic("Diese Vendor-Nummer ist bereits verbunden.", "This vendor number is already connected.")},
      else: :ok
  end

  defp history_from(nil), do: history_from(Date.add(Filters.pacific_today(), -364))
  defp history_from(%Date{} = date), do: clamp_history(date)

  defp history_from(text) when is_binary(text) do
    case Date.from_iso8601(String.trim(text)) do
      {:ok, date} -> clamp_history(date)
      _ -> {:error, generic("Ungültiges Startdatum.", "Invalid start date.")}
    end
  end

  defp history_from(_), do: {:error, generic("Ungültiges Startdatum.", "Invalid start date.")}

  defp clamp_history(date) do
    today = Filters.pacific_today()
    oldest = Date.add(today, -364)

    cond do
      Date.compare(date, today) == :gt ->
        {:error,
         generic("Das Startdatum darf nicht in der Zukunft liegen.", "The start date must not be in the future.")}

      Date.compare(date, oldest) == :lt ->
        {:ok, oldest}

      true ->
        {:ok, date}
    end
  end

  defp fetch_connection(actor, id) when is_binary(id) and id != "" do
    case Ash.get(AppStoreConnection, id, Keyword.put(Tenancy.opts(actor), :not_found_error?, false)) do
      {:ok, %AppStoreConnection{enabled: true} = connection} ->
        {:ok, connection}

      {:ok, %AppStoreConnection{}} ->
        {:error, Errors.user_error(:connection_disabled)}

      _ ->
        {:error,
         generic(
           "Die App-Store-Connect-Verbindung wurde nicht gefunden.",
           "The App Store Connect connection was not found."
         )}
    end
  end

  defp fetch_connection(_actor, _id),
    do:
      {:error,
       generic("Bitte eine App-Store-Connect-Verbindung wählen.", "Please choose an App Store Connect connection.")}

  # ------------------------------------------------------------------------------------------------ connect (Google Play)

  defp connect_google(actor, attrs) do
    with :ok <- require_admin(actor),
         :ok <- google_not_in_demo(),
         {:ok, connection} <- fetch_google_connection(actor, attrs[:google_play_connection_id] || attrs[:connection_id]),
         {:ok, bucket} <- bucket(attrs[:gcs_bucket]),
         :ok <- bucket_free(actor, bucket),
         {:ok, history_from} <- google_history_from(attrs[:history_from]),
         {:ok, source} <- create_google(actor, connection, bucket, history_from, attrs) do
      audit(actor, "sales.source_connected", source, %{
        store: "google_play",
        gcs_bucket: bucket,
        google_play_connection_id: connection.id,
        history_from: Date.to_iso8601(history_from)
      })

      enqueue(actor.tenant_id)
      {:ok, to_map(source)}
    end
  end

  defp create_google(actor, connection, bucket, history_from, attrs) do
    opts = Tenancy.opts(actor)

    params = %{
      store: "google_play",
      name: name(attrs[:name], connection, bucket),
      google_play_connection_id: connection.id,
      gcs_bucket: bucket,
      enabled: bool(attrs[:enabled], true),
      sales_enabled: bool(attrs[:sales_enabled], true),
      subscriptions_enabled: false,
      finance_enabled: bool(attrs[:finance_enabled], true),
      analytics_enabled: bool(attrs[:analytics_enabled], true),
      history_from: history_from,
      status: "new"
    }

    case SalesSource |> Ash.Changeset.for_create(:create, params, opts) |> Ash.create(opts) do
      {:ok, source} ->
        {:ok, source}

      {:error, _} ->
        {:error, generic("Die Datenquelle konnte nicht angelegt werden.", "The data source could not be created.")}
    end
  end

  defp google_not_in_demo do
    if DemoMode.enabled?(), do: {:error, Google.Errors.user_error(:outbound_disabled)}, else: :ok
  end

  defp bucket(value) do
    case Google.Client.normalize_bucket(value) do
      nil ->
        {:error,
         generic(
           "Ungültige Bucket-ID. Sie steht in der Play Console unter „Berichte herunterladen“ (z. B. pubsite_prod_rev_01234567890987654321).",
           "Invalid bucket ID. You find it in the Play Console under “Download reports” (for example pubsite_prod_rev_01234567890987654321)."
         )}

      bucket ->
        {:ok, bucket}
    end
  end

  defp bucket_free(actor, bucket, except_id \\ nil) do
    exists? =
      SalesSource
      |> Ash.Query.filter(store == "google_play" and gcs_bucket == ^bucket and id != ^(except_id || ""))
      |> Ash.exists?(Tenancy.opts(actor))

    if exists?,
      do: {:error, generic("Dieser Bucket ist bereits verbunden.", "This bucket is already connected.")},
      else: :ok
  end

  defp google_history_from(nil), do: {:ok, Date.utc_today() |> Date.shift(month: -24) |> Date.beginning_of_month()}

  defp google_history_from(%Date{} = date) do
    if Date.compare(date, Date.utc_today()) == :gt,
      do:
        {:error,
         generic("Das Startdatum darf nicht in der Zukunft liegen.", "The start date must not be in the future.")},
      else: {:ok, date}
  end

  defp google_history_from(text) when is_binary(text) do
    case Date.from_iso8601(String.trim(text)) do
      {:ok, date} -> google_history_from(date)
      _ -> {:error, generic("Ungültiges Startdatum.", "Invalid start date.")}
    end
  end

  defp google_history_from(_), do: {:error, generic("Ungültiges Startdatum.", "Invalid start date.")}

  defp fetch_google_connection(actor, id) when is_binary(id) and id != "" do
    case Ash.get(GooglePlayConnection, id, Keyword.put(Tenancy.opts(actor), :not_found_error?, false)) do
      {:ok, %GooglePlayConnection{enabled: true} = connection} ->
        {:ok, connection}

      {:ok, %GooglePlayConnection{}} ->
        {:error, Google.Errors.user_error(:connection_disabled)}

      _ ->
        {:error,
         generic("Die Google-Play-Verbindung wurde nicht gefunden.", "The Google Play connection was not found.")}
    end
  end

  defp fetch_google_connection(_actor, _id),
    do: {:error, generic("Bitte eine Google-Play-Verbindung wählen.", "Please choose a Google Play connection.")}

  defp google_connection_of(actor, source) do
    case source.google_play_connection_id &&
           Ash.get(
             GooglePlayConnection,
             source.google_play_connection_id,
             Keyword.put(Tenancy.opts(actor), :not_found_error?, false)
           ) do
      {:ok, %GooglePlayConnection{} = connection} -> {:ok, connection}
      _ -> {:error, Google.Errors.user_error(:no_connection)}
    end
  end

  # ------------------------------------------------------------------------------------------------ update

  @doc "Changes toggles/name/`history_from`/connection; audits `sales.source_updated`."
  @spec update(Actor.t(), String.t(), attrs()) :: {:ok, source()} | {:error, UserError.t()}
  def update(actor, id, attrs) do
    attrs = attrs |> normalize() |> Map.take(@updatable)

    with :ok <- require_admin(actor),
         {:ok, source} <- fetch(actor, id),
         {:ok, changes} <- validate_changes(actor, source, attrs),
         changes = lifecycle(source, changes),
         {:ok, updated} <- save(actor, source, changes) do
      if changes != %{}, do: audit(actor, "sales.source_updated", updated, audit_changes(changes))
      {:ok, to_map(updated)}
    end
  end

  defp validate_changes(actor, source, attrs) do
    Enum.reduce_while(attrs, {:ok, %{}}, fn {key, value}, {:ok, acc} ->
      case change(actor, source, key, value) do
        :unchanged -> {:cont, {:ok, acc}}
        {:ok, new} -> {:cont, {:ok, Map.put(acc, key, new)}}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  defp change(_actor, %{store: "google_play"}, key, _value) when key in [:connection_id], do: :unchanged

  defp change(_actor, %{store: "apple"}, key, _value) when key in [:google_play_connection_id, :gcs_bucket],
    do: :unchanged

  defp change(actor, source, :google_play_connection_id, value) do
    if value == source.google_play_connection_id do
      :unchanged
    else
      with {:ok, connection} <- fetch_google_connection(actor, value), do: {:ok, connection.id}
    end
  end

  defp change(actor, source, :gcs_bucket, value) do
    with {:ok, bucket} <- bucket(value),
         :ok <- bucket_free(actor, bucket, source.id) do
      if bucket == source.gcs_bucket, do: :unchanged, else: {:ok, bucket}
    end
  end

  defp change(_actor, source, :history_from, value) when source.store == "google_play" do
    with {:ok, date} <- google_history_from(value) do
      if date == source.history_from, do: :unchanged, else: {:ok, date}
    end
  end

  defp change(_actor, source, key, value) when key in @flags do
    new = bool(value, Map.fetch!(source, key))
    if new == Map.fetch!(source, key), do: :unchanged, else: {:ok, new}
  end

  defp change(_actor, source, :name, value) do
    case value |> to_string() |> String.trim() do
      "" -> {:error, generic("Der Name darf nicht leer sein.", "The name must not be empty.")}
      text -> if text == source.name, do: :unchanged, else: {:ok, String.slice(text, 0, 120)}
    end
  end

  defp change(_actor, source, :history_from, value) do
    with {:ok, date} <- history_from(value) do
      if date == source.history_from, do: :unchanged, else: {:ok, date}
    end
  end

  defp change(actor, source, :connection_id, value) do
    if value == source.connection_id do
      :unchanged
    else
      with {:ok, connection} <- fetch_connection(actor, value), do: {:ok, connection.id}
    end
  end

  # Status follows the switches: disabled sources are paused, a re-attached connection starts over.
  defp lifecycle(source, changes) do
    cond do
      changes[:enabled] == false ->
        Map.put(changes, :status, "paused")

      changes[:enabled] == true and source.status == "paused" ->
        Map.put(changes, :status, resumed_status(source))

      (Map.has_key?(changes, :connection_id) or Map.has_key?(changes, :google_play_connection_id)) and
          source.status == "disconnected" ->
        Map.put(changes, :status, resumed_status(source))

      true ->
        changes
    end
  end

  defp resumed_status(source), do: if(source.last_success_at, do: "ok", else: "new")

  defp save(_actor, source, changes) when changes == %{}, do: {:ok, source}

  defp save(actor, source, changes) do
    opts = Tenancy.opts(actor)

    case source |> Ash.Changeset.for_update(:update, changes, opts) |> Ash.update(opts) do
      {:ok, updated} ->
        {:ok, updated}

      {:error, _} ->
        {:error, generic("Die Änderung konnte nicht gespeichert werden.", "The change could not be saved.")}
    end
  end

  defp audit_changes(changes) do
    Map.new(changes, fn
      {key, %Date{} = date} -> {key, Date.to_iso8601(date)}
      {key, value} -> {key, value}
    end)
  end

  # ------------------------------------------------------------------------------------------------ disconnect / purge

  @doc "Detaches the source from its connection and marks it `disconnected`; **data is kept**. Audits `sales.source_disconnected`."
  @spec disconnect(Actor.t(), String.t()) :: :ok | {:error, UserError.t()}
  def disconnect(actor, id) do
    with :ok <- require_admin(actor),
         :ok <- credential_step_up(actor),
         {:ok, source} <- fetch(actor, id),
         {:ok, updated} <-
           save(actor, source, %{
             connection_id: nil,
             google_play_connection_id: nil,
             status: "disconnected",
             rate_limited_until: nil
           }) do
      audit(actor, "sales.source_disconnected", updated, %{
        connection_id: source.connection_id || source.google_play_connection_id
      })

      :ok
    end
  end

  @doc """
  Deletes the source **and all imported data** (cascade). Audits `sales.source_purged`. The UI requires step-up first.
  When no source is left afterwards, the derived insights and reports are removed as well (they have no basis any more).
  """
  @spec purge(Actor.t(), String.t()) :: :ok | {:error, UserError.t()}
  def purge(actor, id) do
    with :ok <- require_admin(actor),
         :ok <- credential_step_up(actor),
         {:ok, source} <- fetch(actor, id),
         :ok <- destroy(actor, source) do
      audit(actor, "sales.source_purged", source, %{
        store: source.store,
        vendor_number: source.vendor_number,
        gcs_bucket: source.gcs_bucket,
        name: source.name
      })

      Insights.clear_sync_failure(actor.tenant_id, source.id)
      drop_derived_when_empty(actor)
      :ok
    end
  end

  defp destroy(actor, source) do
    case Ash.destroy(source, Tenancy.opts(actor)) do
      :ok ->
        :ok

      {:error, _} ->
        {:error, generic("Die Datenquelle konnte nicht gelöscht werden.", "The data source could not be deleted.")}
    end
  end

  defp drop_derived_when_empty(actor) do
    if Ash.count!(SalesSource, Tenancy.opts(actor)) == 0 do
      prefix = Tenancy.prefix(actor.tenant_id)
      Repo.delete_all("sales_insights", prefix: prefix)
      Repo.delete_all("sales_reports", prefix: prefix)
    end

    :ok
  end

  # ------------------------------------------------------------------------------------------------ access check

  @doc """
  Probes which report types the key may read (one cheap request per type), stores `capabilities_json` and returns the
  map. Never writes anything at Apple. Probes: a Sales report of a recent day (a `404` counts as "permission ok"; the
  subscription reports need the same role), a Finance report of the last month only when `finance_enabled`, the
  analytics request list of the connection's first app. Demo sources answer `"ok"` without a request.
  """
  @spec check_access(Actor.t(), String.t()) :: {:ok, capabilities()} | {:error, UserError.t()}
  def check_access(actor, id) do
    with :ok <- require_admin(actor),
         {:ok, source} <- fetch(actor, id) do
      cond do
        source.demo -> demo_access(actor, source)
        source.store == "google_play" -> probe_google(actor, source)
        true -> probe_access(actor, source)
      end
    end
  end

  defp demo_access(actor, source) do
    caps = stamp(%{"sales" => "ok", "subscriptions" => "ok", "finance" => "ok", "analytics" => "ok"})
    {:ok, _} = save(actor, source, %{capabilities_json: Jason.encode!(caps)})
    audit(actor, "sales.access_checked", source, %{capabilities: caps})
    {:ok, caps}
  end

  defp probe_access(actor, source) do
    with {:ok, connection} <- connection_of(actor, source) do
      ctx = Client.ctx(actor.tenant_id, connection)
      today = Filters.pacific_today()

      case probe_sales(ctx, source, Date.add(today, -3)) do
        {:ok, sales} ->
          caps = existing_caps(source) |> Map.merge(%{"sales" => sales, "subscriptions" => sales})

          caps =
            caps
            |> Map.put("finance", probe_finance(ctx, source, today, caps))
            |> Map.put("analytics", probe_analytics(ctx, actor, source))

          finish_probe(actor, source, stamp(caps))

        {:error, reason} ->
          failed_probe(actor, source, reason)
      end
    end
  end

  defp connection_of(actor, source) do
    case source.connection_id &&
           Ash.get(AppStoreConnection, source.connection_id, Keyword.put(Tenancy.opts(actor), :not_found_error?, false)) do
      {:ok, %AppStoreConnection{} = connection} -> {:ok, connection}
      _ -> {:error, Errors.user_error(:no_connection)}
    end
  end

  defp probe_sales(ctx, source, date) do
    params = [vendor_number: source.vendor_number, report_type: "SALES", report_date: date]

    case Client.sales_report(ctx, params) do
      {:ok, _} -> {:ok, "ok"}
      {:error, :not_found} -> {:ok, "ok"}
      {:error, :forbidden} -> {:ok, "forbidden"}
      {:error, {:bad_request, detail}} -> retry_probe(ctx, params, detail)
      {:error, {:upstream, _}} -> {:ok, "unknown"}
      {:error, reason} -> {:error, reason}
    end
  end

  defp retry_probe(ctx, params, detail) do
    version = Client.default_version("SALES")

    candidate =
      ~r/\b\d+_\d+\b/
      |> Regex.scan(detail)
      |> List.flatten()
      |> Enum.reject(&(&1 == version))
      |> List.last()

    with new when is_binary(new) <- candidate,
         result when result in [{:ok, "ok"}, {:ok, "forbidden"}] <- probe_version(ctx, params, new) do
      result
    else
      _ -> {:error, {:bad_request, detail}}
    end
  end

  defp probe_version(ctx, params, version) do
    case Client.sales_report(ctx, Keyword.put(params, :version, version)) do
      {:ok, _} -> {:ok, "ok"}
      {:error, :not_found} -> {:ok, "ok"}
      {:error, :forbidden} -> {:ok, "forbidden"}
      {:error, _} -> :error
    end
  end

  defp probe_finance(_ctx, %{finance_enabled: false}, _today, caps), do: Map.get(caps, "finance", "unknown")

  defp probe_finance(ctx, source, today, _caps) do
    month = today |> Date.beginning_of_month() |> Date.add(-1) |> Calendar.strftime("%Y-%m")

    case Client.finance_report(ctx, source.vendor_number, "ZZ", month) do
      {:ok, _} -> "ok"
      {:error, :not_found} -> "ok"
      {:error, :forbidden} -> "forbidden"
      {:error, _} -> "unknown"
    end
  end

  defp probe_analytics(ctx, actor, source) do
    case analytics_apps(actor, source) do
      [] ->
        "unknown"

      [app | _] ->
        case AnalyticsReports.list_requests(ctx, app.apple_id) do
          {:ok, _} -> "ok"
          {:error, :forbidden} -> "forbidden"
          {:error, _} -> "unknown"
        end
    end
  end

  defp finish_probe(actor, source, caps) do
    changes = %{capabilities_json: Jason.encode!(caps)}

    changes =
      cond do
        caps["sales"] == "forbidden" ->
          Map.merge(changes, %{
            status: "attention",
            last_error: Errors.store_text(:forbidden),
            last_error_at: DateTime.utc_now()
          })

        source.status == "attention" and permission_error?(source) ->
          Map.merge(changes, %{status: resumed_status(source), last_error: nil})

        true ->
          changes
      end

    {:ok, _} = save(actor, source, changes)
    audit(actor, "sales.access_checked", source, %{capabilities: caps})
    {:ok, caps}
  end

  defp permission_error?(source) do
    match?({code, _} when code in [:forbidden, :unauthorized, :bad_credentials], Errors.parse_stored(source.last_error))
  end

  defp failed_probe(actor, source, reason) do
    changes =
      case reason do
        {:rate_limited, until} ->
          %{rate_limited_until: until}

        reason when reason in [:unauthorized, :bad_credentials] ->
          %{status: "attention", last_error: Errors.store_text(reason), last_error_at: DateTime.utc_now()}

        _ ->
          %{}
      end

    save(actor, source, changes)
    audit(actor, "sales.access_checked", source, %{error: Errors.classify(reason)})
    {:error, Errors.user_error(reason)}
  end

  # ------------------------------------------------------------------------------------------------ access check (Google Play)

  @google_probes [{"sales", "sales/"}, {"finance", "earnings/"}, {"analytics", "stats/installs/"}]

  # One listing request of a single object per report type; read only. `"empty"`: permitted but no file yet.
  defp probe_google(actor, source) do
    with {:ok, connection} <- google_connection_of(actor, source),
         true <- Google.Client.valid_bucket?(source.gcs_bucket) || {:error, :bucket_missing} do
      ctx = Google.Client.ctx(actor.tenant_id, connection, source.gcs_bucket)

      @google_probes
      |> Enum.reduce_while({:ok, existing_caps(source)}, fn {cap, prefix}, {:ok, caps} ->
        case Google.Client.list_objects(ctx, prefix, single_page: true, max_results: 1) do
          {:ok, []} ->
            {:cont, {:ok, Map.put(caps, cap, "empty")}}

          {:ok, _} ->
            {:cont, {:ok, Map.put(caps, cap, "ok")}}

          {:error, :forbidden} ->
            {:cont, {:ok, Map.put(caps, cap, "forbidden")}}

          {:error, reason} when reason in [:unauthorized, :bad_credentials, :bucket_missing] ->
            {:halt, {:error, reason}}

          {:error, {:rate_limited, _} = reason} ->
            {:halt, {:error, reason}}

          {:error, {:upstream, _} = reason} ->
            {:halt, {:error, reason}}

          {:error, _} ->
            {:cont, {:ok, Map.put(caps, cap, "unknown")}}
        end
      end)
      |> case do
        {:ok, caps} -> finish_google_probe(actor, source, stamp(caps))
        {:error, reason} -> failed_google_probe(actor, source, reason)
      end
    else
      {:error, reason} -> failed_google_probe(actor, source, reason)
    end
  end

  defp finish_google_probe(actor, source, caps) do
    enabled = [
      {"sales", source.sales_enabled},
      {"finance", source.finance_enabled},
      {"analytics", source.analytics_enabled}
    ]

    forbidden? = Enum.any?(enabled, fn {cap, on?} -> on? and caps[cap] == "forbidden" end)
    changes = %{capabilities_json: Jason.encode!(caps)}

    changes =
      cond do
        forbidden? ->
          Map.merge(changes, %{
            status: "attention",
            last_error: Google.Errors.store_text(:forbidden),
            last_error_at: DateTime.utc_now()
          })

        source.status == "attention" and google_permission_error?(source) ->
          Map.merge(changes, %{status: resumed_status(source), last_error: nil})

        true ->
          changes
      end

    {:ok, _} = save(actor, source, changes)
    audit(actor, "sales.access_checked", source, %{store: "google_play", capabilities: caps})
    {:ok, caps}
  end

  defp google_permission_error?(source) do
    match?(
      {code, _} when code in [:gp_forbidden, :gp_unauthorized, :gp_bad_credentials, :gp_bucket_missing],
      Google.Errors.parse_stored(source.last_error)
    )
  end

  defp failed_google_probe(actor, source, reason) do
    changes =
      case reason do
        {:rate_limited, until} ->
          %{rate_limited_until: until}

        reason when reason in [:unauthorized, :bad_credentials, :bucket_missing] ->
          %{status: "attention", last_error: Google.Errors.store_text(reason), last_error_at: DateTime.utc_now()}

        _ ->
          %{}
      end

    save(actor, source, changes)
    audit(actor, "sales.access_checked", source, %{store: "google_play", error: Google.Errors.classify(reason)})
    {:error, Google.Errors.user_error(reason)}
  end

  defp existing_caps(source), do: source.capabilities_json |> decode_map() |> Map.delete("checked_at")

  defp stamp(caps),
    do: Map.put(caps, "checked_at", DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601())

  # ------------------------------------------------------------------------------------------------ resync / sync now

  @doc """
  Requests a re-import of `from_date..to_date` (Pacific report days; at most 365 days back, up to yesterday) at the
  next sync pass and enqueues the worker with `force`. Existing imports of those days (sales and subscription reports)
  are marked `pending`; unchanged data is recognised by its checksum and not rewritten, changed data replaces the day.
  Audits `sales.resync_requested`.
  """
  @spec request_resync(Actor.t(), String.t(), Date.t(), Date.t()) :: :ok | {:error, UserError.t()}
  def request_resync(actor, id, from_date, to_date) do
    with :ok <- require_admin(actor),
         {:ok, source} <- fetch(actor, id),
         :ok <- syncable(source),
         {:ok, from, to} <- resync_range(source, from_date, to_date) do
      mark_pending(actor.tenant_id, source, from, to)
      {:ok, _} = save(actor, source, %{resync_requested_at: DateTime.utc_now(), rate_limited_until: nil})

      audit(actor, "sales.resync_requested", source, %{from: Date.to_iso8601(from), to: Date.to_iso8601(to)})
      enqueue(actor.tenant_id)
      :ok
    end
  end

  # Google Play: monthly files, so any date up to today (UTC) is allowed; the months of the range are re-imported.
  defp resync_range(%{store: "google_play"}, %Date{} = from, %Date{} = to) do
    today = Date.utc_today()
    {from, to} = if Date.compare(from, to) == :gt, do: {to, from}, else: {from, to}
    to = if Date.compare(to, today) == :gt, do: today, else: to

    if Date.compare(from, to) == :gt,
      do: {:error, generic("Der Zeitraum liegt in der Zukunft.", "The range is in the future.")},
      else: {:ok, from, to}
  end

  defp resync_range(_source, %Date{} = from, %Date{} = to) do
    today = Filters.pacific_today()
    oldest = Date.add(today, -364)
    latest = Date.add(today, -1)
    {from, to} = if Date.compare(from, to) == :gt, do: {to, from}, else: {from, to}
    from = if Date.compare(from, oldest) == :lt, do: oldest, else: from
    to = if Date.compare(to, latest) == :gt, do: latest, else: to

    if Date.compare(from, to) == :gt,
      do:
        {:error,
         generic(
           "Der Zeitraum liegt außerhalb der verfügbaren Berichte (365 Tage).",
           "The range is outside the available reports (365 days)."
         )},
      else: {:ok, from, to}
  end

  defp resync_range(_source, _, _), do: {:error, generic("Ungültiger Zeitraum.", "Invalid date range.")}

  # Google Play: the months of the range lose their change token, so the next pass really re-imports the files.
  defp mark_pending(tenant_id, %{store: "google_play", id: source_id}, from, to) do
    MetriOwl.Insights.SQL.run(tenant_id, fn ->
      Repo.query!(
        """
        UPDATE sales_imports
        SET status = 'pending', checksum = NULL, next_attempt_at = NULL, updated_at = (now() AT TIME ZONE 'utc')
        WHERE source_id = $1 AND kind = ANY($2) AND period_start BETWEEN $3 AND $4
        """,
        [source_id, @google_kinds, Date.beginning_of_month(from), Date.beginning_of_month(to)]
      )
    end)
  end

  defp mark_pending(tenant_id, %{id: source_id}, from, to) do
    MetriOwl.Insights.SQL.run(tenant_id, fn ->
      Repo.query!(
        """
        UPDATE sales_imports
        SET status = 'pending', next_attempt_at = NULL, updated_at = (now() AT TIME ZONE 'utc')
        WHERE source_id = $1 AND frequency = 'DAILY' AND kind = ANY($2) AND period_start BETWEEN $3 AND $4
        """,
        [source_id, @daily_kinds, from, to]
      )
    end)
  end

  @doc """
  Queues a forced sync pass right now ("sync now"); audits `sales.sync_requested`. The request is stored with the
  source, so it is served even if a pass of the tenant is already waiting or running (`Sales.SyncRequest`).
  """
  @spec sync_now(Actor.t(), String.t()) :: :ok | {:error, UserError.t()}
  def sync_now(actor, id) do
    with :ok <- require_admin(actor),
         {:ok, source} <- fetch(actor, id),
         :ok <- syncable(source) do
      {:ok, _} = save(actor, source, %{resync_requested_at: DateTime.utc_now()})
      audit(actor, "sales.sync_requested", source, %{})
      enqueue(actor.tenant_id)
      :ok
    end
  end

  defp syncable(%{demo: true}), do: {:error, Errors.user_error(:outbound_disabled)}

  defp syncable(%{store: "google_play", google_play_connection_id: nil}),
    do: {:error, Google.Errors.user_error(:no_connection)}

  defp syncable(%{store: "google_play"}),
    do: if(DemoMode.enabled?(), do: {:error, Google.Errors.user_error(:outbound_disabled)}, else: :ok)

  defp syncable(%{connection_id: nil}), do: {:error, Errors.user_error(:no_connection)}
  defp syncable(_), do: if(DemoMode.enabled?(), do: {:error, Errors.user_error(:outbound_disabled)}, else: :ok)

  defp enqueue(tenant_id) do
    SalesSync.enqueue_now(tenant_id, true)
    :ok
  rescue
    _ -> :ok
  end

  # ------------------------------------------------------------------------------------------------ analytics

  @doc """
  Admin action "Analytics-Berichte anfordern": takes the live `ONGOING` analytics report request of every app of the
  source's connection that has an Apple ID or creates one (a request that Apple stopped for inactivity is created
  anew), switches `analytics_enabled` on and audits `sales.analytics_requested`. The sync then takes on apps added
  later by itself (`Sales.Sync`), this action is for the first setup and for apps whose request the stored key may
  not create.

  Creating a request needs the **Admin** role in App Store Connect, downloading only Sales or Finance. An app whose
  request the key may not create is stored as `needs_admin`; when no app could be set up at all the result is an
  `analytics_forbidden` `UserError`. `409` (exists / wrong state) is treated as "already requested". First data
  arrives 24 to 48 hours later.

  ## Options

  * `admin_key: %{"issuer_id" => _, "key_id" => _, "private_key" => pem}` – a one-off **team** API key with the Admin
    role, used for this call only: it is validated, kept encrypted in memory, never stored, logged or audited (the
    audit detail only says `one_off_key: true`), and its cached token is dropped afterwards. The source's capabilities
    and rate limit, which describe the stored key, are left alone.

  Returns `{:ok, %{apps: n, created: n, existing: n, needs_admin: n, failed: n}}`.
  """
  @spec request_analytics(Actor.t(), String.t(), keyword()) :: {:ok, map()} | {:error, UserError.t()}
  def request_analytics(actor, id, opts \\ []) do
    with :ok <- require_admin(actor),
         {:ok, source} <- fetch(actor, id),
         :ok <- apple_only(source),
         :ok <- syncable(source),
         {:ok, connection} <- connection_of(actor, source),
         {:ok, connection, one_off?} <- request_connection(actor, connection, opts[:admin_key]),
         [_ | _] = apps <- analytics_apps(actor, source) do
      ctx = Client.ctx(actor.tenant_id, connection)

      try do
        run_analytics_requests(actor, source, ctx, apps, one_off?)
      after
        if one_off?, do: Client.invalidate_token(ctx)
      end
    else
      [] ->
        {:error,
         generic(
           "Keine App der Verbindung hat eine Apple-ID. Bitte zuerst die Apps synchronisieren.",
           "No app of the connection has an Apple ID. Sync the apps first."
         )}

      {:error, _} = error ->
        error
    end
  end

  # Google Play install statistics are bulk files, there is nothing to request.
  defp apple_only(%{store: "google_play"}),
    do:
      {:error,
       generic(
         "Für Google Play müssen keine Analytics-Berichte angefordert werden; die Installationsstatistiken liegen im Bucket.",
         "Google Play needs no analytics request; the install statistics are files in the bucket."
       )}

  defp apple_only(_source), do: :ok

  @max_private_key_bytes 4096

  defp request_connection(_actor, connection, nil), do: {:ok, connection, false}

  # The one-off key replaces the key material of an in-memory copy; its own id keeps the token cache of the stored key.
  defp request_connection(actor, connection, %{} = key) do
    issuer_id = key |> Map.get("issuer_id", "") |> to_string() |> String.trim()
    key_id = key |> Map.get("key_id", "") |> to_string() |> String.trim()
    pem = key |> Map.get("private_key", "") |> to_string() |> String.trim()

    cond do
      not Regex.match?(~r/\A[0-9a-fA-F-]{36}\z/, issuer_id) ->
        {:error,
         generic(
           "Bitte die Issuer-ID des Admin-Schlüssels angeben (aus App Store Connect → Benutzer und Zugriff → Integrationen).",
           "Enter the issuer ID of the admin key (App Store Connect → Users and Access → Integrations)."
         )}

      not Regex.match?(~r/\A[A-Z0-9]{10}\z/, key_id) ->
        {:error,
         generic(
           "Die Schlüssel-ID besteht aus 10 Großbuchstaben und Ziffern.",
           "The key ID consists of 10 capital letters and digits."
         )}

      byte_size(pem) > @max_private_key_bytes or not valid_private_key?(pem) ->
        {:error,
         generic(
           "Der private Schlüssel ist ungültig. Bitte den vollständigen Inhalt der .p8-Datei einfügen.",
           "The private key is invalid. Paste the complete content of the .p8 file."
         )}

      true ->
        {:ok,
         %{
           connection
           | id: "one-off-" <> Base.url_encode64(:crypto.strong_rand_bytes(12), padding: false),
             key_type: "team",
             issuer_id: issuer_id,
             key_id: key_id,
             private_key_encrypted: MetriOwl.Crypto.encrypt_secret(actor.tenant_id, pem)
         }, true}
    end
  end

  defp request_connection(_actor, _connection, _key),
    do: {:error, generic("Der Admin-Schlüssel ist unvollständig.", "The admin key is incomplete.")}

  defp valid_private_key?(pem) do
    String.contains?(pem, "-----BEGIN PRIVATE KEY-----") and match?(%JOSE.JWK{}, JOSE.JWK.from_pem(pem))
  rescue
    _ -> false
  end

  defp run_analytics_requests(actor, source, ctx, apps, one_off?) do
    state = decode_map(source.analytics_json)
    tally = %{created: 0, existing: 0, needs_admin: 0, failed: 0}

    {state, tally, halt} =
      Enum.reduce_while(apps, {state, tally, nil}, fn app, {state, tally, _} ->
        case AnalyticsReports.ensure_request(ctx, app.apple_id) do
          {:ok, kind, request_id} ->
            entry =
              Map.merge(Map.get(state, app.apple_id, %{}), %{
                "request_id" => request_id,
                "app_id" => app.id,
                "state" => "waiting"
              })

            entry =
              if kind == :created,
                do: Map.put(entry, "requested_at", DateTime.to_iso8601(DateTime.utc_now())),
                else: entry

            {:cont,
             {Map.put(state, app.apple_id, reset_reports(entry, state, app)), Map.update!(tally, kind, &(&1 + 1)), nil}}

          {:error, :admin_required} ->
            {:cont, {mark_needs_admin(state, app), Map.update!(tally, :needs_admin, &(&1 + 1)), nil}}

          {:error, reason} when reason in [:forbidden, :unauthorized, :bad_credentials] ->
            {:halt, {state, tally, reason}}

          {:error, {:rate_limited, _} = reason} ->
            {:halt, {state, tally, reason}}

          {:error, _} ->
            {:cont, {state, Map.update!(tally, :failed, &(&1 + 1)), nil}}
        end
      end)

    finish_analytics(actor, source, state, tally, halt, length(apps), one_off?)
  end

  # Without a request of its own an app keeps no state but the marker; an app that has a request keeps it untouched.
  defp mark_needs_admin(state, app) do
    entry = Map.get(state, app.apple_id, %{})

    if is_binary(entry["request_id"]) and entry["state"] not in ["stopped", "missing"] do
      state
    else
      Map.put(
        state,
        app.apple_id,
        Map.merge(entry, %{
          "app_id" => app.id,
          "state" => "needs_admin",
          "checked_at" => DateTime.to_iso8601(DateTime.utc_now())
        })
      )
    end
  end

  # A new request id starts without cached report ids.
  defp reset_reports(entry, state, app) do
    previous = get_in(state, [app.apple_id, "request_id"])
    if previous == entry["request_id"], do: entry, else: Map.delete(entry, "reports")
  end

  defp finish_analytics(actor, source, state, tally, halt, app_count, one_off?) do
    ok? = tally.created + tally.existing > 0
    readable? = ok? or tally.needs_admin > 0

    changes =
      %{analytics_json: Jason.encode!(state)}
      |> Map.merge(if readable?, do: %{analytics_enabled: true}, else: %{})
      |> Map.merge(key_changes(source, readable?, halt, one_off?))

    {:ok, _} = save(actor, source, changes)

    audit(
      actor,
      "sales.analytics_requested",
      source,
      tally
      |> Map.merge(%{apps: app_count, error: halt && Errors.classify(analytics_halt(halt))})
      |> Map.merge(if one_off?, do: %{one_off_key: true}, else: %{})
    )

    cond do
      ok? ->
        enqueue(actor.tenant_id)
        {:ok, Map.put(tally, :apps, app_count)}

      one_off? and halt in [:unauthorized, :bad_credentials] ->
        {:error,
         generic(
           "Apple hat den eingegebenen Admin-Schlüssel abgelehnt. Issuer-ID, Schlüssel-ID und privaten Schlüssel prüfen.",
           "Apple rejected the admin key you entered. Check the issuer ID, key ID and private key."
         )}

      halt == :forbidden or (halt == nil and tally.needs_admin > 0) ->
        {:error, Errors.user_error(:analytics_forbidden)}

      halt != nil ->
        {:error, Errors.user_error(halt)}

      true ->
        {:error, Errors.user_error(:upstream)}
    end
  end

  # Capabilities and the rate limit describe the stored key; a one-off key changes neither.
  defp key_changes(_source, _readable?, _halt, true), do: %{}

  defp key_changes(source, readable?, halt, false) do
    caps = source |> existing_caps() |> Map.put("analytics", analytics_capability(readable?, halt)) |> stamp()
    Map.merge(%{capabilities_json: Jason.encode!(caps)}, rate_limit_change(halt))
  end

  defp rate_limit_change({:rate_limited, until}), do: %{rate_limited_until: until}
  defp rate_limit_change(_), do: %{}

  defp analytics_halt(:forbidden), do: :analytics_forbidden
  defp analytics_halt(reason), do: reason

  defp analytics_capability(true, _), do: "ok"
  defp analytics_capability(false, :forbidden), do: "forbidden"
  defp analytics_capability(false, _), do: "unknown"

  defp analytics_apps(actor, source) do
    if is_nil(source.connection_id) do
      []
    else
      connection_id = source.connection_id

      MetriOwl.Reviews.App
      |> Ash.Query.filter(connection_id == ^connection_id and not is_nil(apple_id) and apple_id != "")
      |> Ash.Query.sort(name: :asc)
      |> Ash.read!(Tenancy.opts(actor))
      |> Enum.map(&%{id: &1.id, apple_id: &1.apple_id, name: &1.name})
    end
  end

  # ------------------------------------------------------------------------------------------------ messages

  @doc """
  Localised text of a stable error code (`last_error_code`, `Errors.codes/0`), `locale` is `"de"` or `"en"`.
  Also accepts the stored `last_error` string (`"forbidden: ..."`): the code part is used.
  """
  @spec error_message(atom() | String.t() | nil, String.t()) :: String.t()
  def error_message(nil, locale), do: Errors.message(:unknown, locale)

  def error_message(code, locale) when is_binary(code) do
    if Google.Errors.stored?(code),
      do: Google.Errors.message(code |> Google.Errors.parse_stored() |> elem(0), locale),
      else: apple_stored_message(code, locale)
  end

  def error_message(code, locale) when is_atom(code) do
    if Google.Errors.code?(code), do: Google.Errors.message(code, locale), else: Errors.message(code, locale)
  end

  defp apple_stored_message(code, locale) do
    case Errors.parse_stored(code) do
      {parsed, _text} -> Errors.message(parsed, locale)
      nil -> Errors.message(:unknown, locale)
    end
  end

  # ------------------------------------------------------------------------------------------------ helpers

  defp fetch(actor, id) do
    case is_binary(id) && Ash.get(SalesSource, id, Keyword.put(Tenancy.opts(actor), :not_found_error?, false)) do
      {:ok, %SalesSource{} = source} -> {:ok, source}
      _ -> not_found()
    end
  end

  defp not_found, do: {:error, UserError.new("Datenquelle nicht gefunden", "Data source not found")}

  defp require_admin(%Actor{kind: :user, tenant_id: tenant_id} = actor) when is_binary(tenant_id) do
    if Actor.admin?(actor), do: :ok, else: {:error, forbidden()}
  end

  # An admin's API credential with the effective permission `sales:manage` (REST/MCP, `Sales.APIOperations`).
  defp require_admin(%Actor{kind: :api_token, tenant_id: tenant_id} = actor) when is_binary(tenant_id) do
    if Actor.admin?(actor) and Actor.permitted?(actor, "sales:manage"), do: :ok, else: {:error, forbidden()}
  end

  defp require_admin(_), do: {:error, forbidden()}

  # The web asks for step-up before disconnect and purge (`MetriOwlWeb.StepUpGuard` in the LiveView); an API
  # credential stands in for it only when it was confirmed by step-up (`StepUp.verify/3`, audited).
  defp credential_step_up(%Actor{kind: :api_token} = actor), do: MetriOwl.Auth.StepUp.verify(actor, %{})
  defp credential_step_up(_actor), do: :ok

  defp forbidden do
    UserError.new(
      "Nur Administratoren dürfen Verkaufsdatenquellen verwalten.",
      "Only administrators can manage sales data sources."
    )
  end

  defp not_in_demo do
    if DemoMode.enabled?(), do: {:error, Errors.user_error(:outbound_disabled)}, else: :ok
  end

  defp generic(de, en), do: UserError.new(de, en)

  defp normalize(attrs) when is_map(attrs) or is_list(attrs) do
    Map.new(attrs, fn
      {key, value} when is_binary(key) -> {existing_atom(key), value}
      pair -> pair
    end)
  end

  defp existing_atom(key) do
    String.to_existing_atom(key)
  rescue
    ArgumentError -> key
  end

  defp bool(nil, default), do: default
  defp bool(value, _default) when value in [true, "true", "on", "1", 1], do: true
  defp bool(value, _default) when value in [false, "false", "off", "0", 0], do: false
  defp bool(_, default), do: default

  # Daily-kind imports whose period reaches into the window (an import may span several days).
  defp overlapping_imports(tenant_id, source_id, window) do
    SalesImport
    |> Ash.Query.filter(
      source_id == ^source_id and kind in ^@daily_kinds and
        (period_start >= ^window or (not is_nil(period_end) and period_end >= ^window))
    )
    |> Ash.read!(Tenancy.system_opts(tenant_id))
  end

  defp covered_days(import, window, latest) do
    from = Enum.max([import.period_start, window], Date)
    to = Enum.min([import.period_end || import.period_start, latest], Date)
    if Date.compare(from, to) == :gt, do: [], else: Date.range(from, to)
  end

  defp window_from(source, today) do
    oldest = Date.add(today, -364)
    from = source.history_from || oldest
    if Date.compare(from, oldest) == :lt, do: oldest, else: from
  end

  defp audit(actor, event, source, detail) do
    Audit.log(actor.tenant_id, event, entity_type: "sales_source", entity_id: source.id, detail: detail, actor: actor)
  end

  defp decode_map(json) when is_binary(json) do
    case Jason.decode(json) do
      {:ok, %{} = map} -> map
      _ -> %{}
    end
  end

  defp decode_map(_), do: %{}

  defp to_map(source) do
    parsed =
      if Google.Errors.stored?(source.last_error),
        do: Google.Errors.parse_stored(source.last_error),
        else: Errors.parse_stored(source.last_error)

    code =
      case parsed do
        {code, _} -> code
        nil -> nil
      end

    %{
      id: source.id,
      store: source.store,
      name: source.name,
      connection_id: source.connection_id,
      vendor_number: source.vendor_number,
      google_play_connection_id: source.google_play_connection_id,
      gcs_bucket: source.gcs_bucket,
      enabled: source.enabled,
      sales_enabled: source.sales_enabled,
      subscriptions_enabled: source.subscriptions_enabled,
      finance_enabled: source.finance_enabled,
      analytics_enabled: source.analytics_enabled,
      demo: source.demo,
      status: source.status,
      capabilities: decode_map(source.capabilities_json),
      sales_synced_through: source.sales_synced_through,
      history_from: source.history_from,
      finance_synced_through: source.finance_synced_through,
      last_sync_started_at: source.last_sync_started_at,
      last_success_at: source.last_success_at,
      last_error: source.last_error,
      last_error_code: code,
      last_error_at: source.last_error_at,
      rate_limited_until: source.rate_limited_until,
      analytics: decode_map(source.analytics_json),
      resync_requested_at: source.resync_requested_at,
      created_at: source.created_at
    }
  end
end
