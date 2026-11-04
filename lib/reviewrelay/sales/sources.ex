defmodule ReviewRelay.Sales.Sources do
  @moduledoc """
  Management of sales data sources (`SalesSource`, one per store account / vendor number). **Owner: Apple agent (2).
  Consumer: UI agent (`/settings/sales`), `Sales.Metrics` (availability), notifications.** Stub: reads are empty,
  mutations return `{:error, %UserError{}}` until implemented. Owners keep the signatures.

  ## Rules

  * Every function takes the actor. All of it is **tenant-admin only** (sources, imports and capabilities are admin
    data); `Sales.Access` decides. Non-admins get `{:error, UserError}` (mutations) or `[]` (reads).
  * Plain maps are returned (`t:source/0`), never Ash structs, **never** secrets (no key, no token, no connection
    credentials). `last_error` is sanitised text (`ExternalHTTP.sanitize_upstream_text/2`).
  * Audit events (`ReviewRelay.Audit.log/3`): `sales.source_connected`, `sales.source_updated`,
    `sales.source_disconnected`, `sales.source_purged`, `sales.sync_requested`.
  * Demo mode: sources have `demo: true`; nothing is sent to Apple.

  ## Source lifecycle

  `status` is `"new"` (just connected, nothing imported), `"backfilling"` (initial history import running),
  `"ok"`, `"attention"` (401/403 or lost permission: user action needed), `"error"` (transient), `"paused"`
  (connection disabled, data kept), `"disconnected"` (connection deleted, data kept, read-only). `disconnect/2` keeps all
  data; `purge/2` deletes the source and all of its data (cascade) – the UI asks for step-up authentication first.

  ## Capabilities (`capabilities`)

  Result of the permission probe (`check_access/2`), stored in `capabilities_json`:
  `%{"sales" => "ok", "subscriptions" => "ok", "finance" => "forbidden", "analytics" => "unknown",
  "checked_at" => "2026-11-04T09:00:00Z"}`; each report type is `"ok" | "forbidden" | "unknown"`. The UI explains which
  App Store Connect role is missing (Sales/Finance/Admin/Account Holder; creating analytics requests needs Admin).
  """

  alias ReviewRelay.Actor
  alias ReviewRelay.Sales.Stub
  alias ReviewRelay.UserError

  @type capability :: String.t()
  @type capabilities :: %{String.t() => capability() | String.t()}

  @type source :: %{
          id: String.t(),
          store: String.t(),
          name: String.t(),
          connection_id: String.t() | nil,
          vendor_number: String.t() | nil,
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
          last_error_at: DateTime.t() | nil,
          rate_limited_until: DateTime.t() | nil,
          analytics: %{String.t() => map()},
          resync_requested_at: DateTime.t() | nil,
          created_at: DateTime.t() | nil
        }

  @typedoc "Attributes of `connect/2` and `update/3` (atom keys; unknown keys are ignored)."
  @type attrs :: %{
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

  @typedoc "`gaps` – report days inside the history window that are neither imported nor known to be empty."
  @type status_entry :: %{
          source: source(),
          freshness: freshness(),
          gaps: [Date.t()],
          pending_imports: non_neg_integer(),
          last_error: String.t() | nil
        }

  @doc "All sources of the workspace, newest first. Admin only; `[]` otherwise. Stub: `[]`."
  @spec list(Actor.t()) :: [source()]
  def list(_actor), do: []

  @doc "One source. `{:error, UserError}` when unknown or not accessible."
  @spec get(Actor.t(), String.t()) :: {:ok, source()} | {:error, UserError.t()}
  def get(_actor, _id), do: Stub.not_found()

  @doc """
  Connects a store account (`attrs.connection_id` references an existing App Store Connect connection;
  `vendor_number` = digits only, validated; `history_from` default: 365 days back). Creates the source with
  `status: "new"`, probes the permissions, audits `sales.source_connected`.
  """
  @spec connect(Actor.t(), attrs()) :: {:ok, source()} | {:error, UserError.t()}
  def connect(_actor, _attrs), do: Stub.not_available()

  @doc "Changes toggles/name/`history_from`; audits `sales.source_updated`."
  @spec update(Actor.t(), String.t(), attrs()) :: {:ok, source()} | {:error, UserError.t()}
  def update(_actor, _id, _attrs), do: Stub.not_available()

  @doc "Detaches the source from its connection and pauses it; **data is kept**. Audits `sales.source_disconnected`."
  @spec disconnect(Actor.t(), String.t()) :: :ok | {:error, UserError.t()}
  def disconnect(_actor, _id), do: Stub.not_available()

  @doc "Deletes the source **and all imported data** (cascade). Audits `sales.source_purged`. The UI requires step-up first."
  @spec purge(Actor.t(), String.t()) :: :ok | {:error, UserError.t()}
  def purge(_actor, _id), do: Stub.not_available()

  @doc """
  Probes which report types the key may read (one cheap request per type), stores `capabilities_json` and returns the
  map. Never writes anything at Apple. Demo sources answer `"ok"` without a request.
  """
  @spec check_access(Actor.t(), String.t()) :: {:ok, capabilities()} | {:error, UserError.t()}
  def check_access(_actor, _id), do: Stub.not_available()

  @doc """
  Requests a re-import of `from_date..to_date` (Pacific report days; at most 365 days back) at the next sync pass and
  enqueues the worker. Audits `sales.sync_requested`.
  """
  @spec request_resync(Actor.t(), String.t(), Date.t(), Date.t()) :: :ok | {:error, UserError.t()}
  def request_resync(_actor, _id, _from_date, _to_date), do: Stub.not_available()

  @doc "Freshness, gaps, pending imports and last error per source (for the settings page). Stub: `[]`."
  @spec status(Actor.t()) :: [status_entry()]
  def status(_actor), do: []
end
