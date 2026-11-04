defmodule ReviewRelay.ASO.Listings do
  @moduledoc """
  Current store listings per app/store/locale and their change history. **Owner: ASO agent (4). Consumers: UI agent
  (tab "Listing"), `ASO.Analyses`, `ASO.Localization`, `ASO.Conversion`.** Stub: no listings.

  Every function checks app access (`Actor.can_access_app?/2` through the Ash policies); inaccessible apps behave like
  apps without data. Plain maps are returned.

  * `list/2` – all current listings of the app (every store and locale), sorted by store, then locale.
  * `save_manual/5` – the user pastes the listing texts (needed when the API role is missing). Needs editor rights.
    `store` is `"apple"` or `"google_play"`, `locale` a BCP-47 tag such as `"de-DE"`; `attrs` has any of the fields of
    `ASO.Rules.fields/1`; texts are trimmed, control characters removed, each field limited to a sane hard cap (twice the
    store limit) so pasted junk cannot blow up storage – exceeding the *store* limit is allowed and reported by the
    analysis, not rejected. Saves with `source: "manual"`, appends a snapshot when the hash changed, audits
    `aso.listing_saved`.
  * `history/4` – snapshots (newest first). We only know *when we saw* a change, never when it was published; the UI
    says so.
  """

  alias ReviewRelay.Actor
  alias ReviewRelay.Sales.Stub
  alias ReviewRelay.UserError

  @type store :: String.t()

  @type listing :: %{
          id: String.t(),
          app_id: String.t(),
          store: store(),
          locale: String.t(),
          name: String.t() | nil,
          subtitle: String.t() | nil,
          description: String.t() | nil,
          keywords: String.t() | nil,
          promotional_text: String.t() | nil,
          whats_new: String.t() | nil,
          short_description: String.t() | nil,
          marketing_url: String.t() | nil,
          support_url: String.t() | nil,
          version_label: String.t() | nil,
          source: String.t(),
          content_hash: String.t(),
          fetched_at: DateTime.t() | nil
        }

  @typedoc "`fields` – the listing texts at the time (same keys as `t:listing/0` texts)."
  @type snapshot :: %{
          id: String.t(),
          app_id: String.t(),
          store: store(),
          locale: String.t(),
          content_hash: String.t(),
          fields: %{String.t() => String.t() | nil},
          observed_at: DateTime.t(),
          changed_fields: [String.t()]
        }

  @type manual_attrs :: %{optional(atom() | String.t()) => String.t() | nil}

  @doc "Current listings of an app. Stub: `[]`."
  @spec list(Actor.t(), String.t()) :: [listing()]
  def list(_actor, _app_id), do: []

  @doc "Saves a manually entered listing (see the moduledoc)."
  @spec save_manual(Actor.t(), String.t(), store(), String.t(), manual_attrs()) ::
          {:ok, listing()} | {:error, UserError.t()}
  def save_manual(_actor, _app_id, _store, _locale, _attrs), do: Stub.not_available()

  @doc "Snapshots of a listing, newest first (at most 100). Stub: `[]`."
  @spec history(Actor.t(), String.t(), store(), String.t()) :: [snapshot()]
  def history(_actor, _app_id, _store, _locale), do: []
end
