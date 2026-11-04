defmodule ReviewRelay.ASO.MetadataSync do
  @moduledoc """
  Reads the current store listings into `AsoListing` (and appends `AsoListingSnapshot` rows when the content hash
  changed). **Owner: ASO agent (4). Consumers: UI agent ("Synchronisieren"), the background worker pass.**
  Stub: syncs nothing.

  ## Contract for the implementation

  * **Read only. The production store listing is never changed.** Apple: `appInfos` + `appInfoLocalizations`
    (name, subtitle) and `appStoreVersions` + `appStoreVersionLocalizations` (description, keywords, promotional text,
    what's new), via `ReviewRelay.ExternalHTTP.vendor_request/3`; prefer the live version, else the editable one, and
    record version/state in `version_label`. Google Play: `edits.insert` then `edits.listings.list` then `edits.delete`
    – the edit is **never committed**, and deleted even on errors.
  * Roles/permissions that are missing (HTTP 403) are not a crash: the app is reported under `skipped` with a
    user-readable reason (what role is missing) and the UI offers manual entry (`ASO.Listings.save_manual/5`).
  * A listing is saved with `source: "api"`; manual listings (`source: "manual"`) are never overwritten by the sync
    unless the user asks for it. A snapshot is appended only when `content_hash` differs from the latest snapshot.
    We know *when we saw* a change, never when it was published.
  * Demo mode: no request; returns the empty summary.
  * `sync_tenant/1` (system actor, all enabled apps) never raises and returns `{:ok, summary}`; errors per app are
    listed in `errors` with sanitised text (`ExternalHTTP.upstream_error_detail/1`).
  * `sync_app/2` checks app access and is rate-limited per app (at most once per few minutes).
  """

  alias ReviewRelay.Actor
  alias ReviewRelay.Sales.Stub
  alias ReviewRelay.UserError

  @type reason :: %{de: String.t(), en: String.t()}

  @typedoc "`skipped`/`errors` entries: `%{app_id:, store:, reason:}`."
  @type summary :: %{
          apps: non_neg_integer(),
          listings_updated: non_neg_integer(),
          listings_unchanged: non_neg_integer(),
          snapshots_added: non_neg_integer(),
          skipped: [%{app_id: String.t(), store: String.t(), reason: reason()}],
          errors: [%{app_id: String.t(), store: String.t(), reason: reason()}]
        }

  @doc "The empty summary (nothing synced)."
  @spec empty_summary() :: summary()
  def empty_summary,
    do: %{apps: 0, listings_updated: 0, listings_unchanged: 0, snapshots_added: 0, skipped: [], errors: []}

  @doc "Syncs all enabled apps of a tenant (background). Stub: `{:ok, empty_summary()}`."
  @spec sync_tenant(String.t()) :: {:ok, summary()} | {:error, UserError.t()}
  def sync_tenant(_tenant_id), do: {:ok, empty_summary()}

  @doc "Syncs one app on request of a user."
  @spec sync_app(Actor.t(), String.t()) :: {:ok, summary()} | {:error, UserError.t()}
  def sync_app(_actor, _app_id), do: Stub.not_available()
end
