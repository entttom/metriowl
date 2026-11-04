defmodule ReviewRelay.ASO.Listings do
  @moduledoc """
  Current store listings per app/store/locale and their change history. **Owner: ASO agent (4). Consumers: UI agent
  (tab "Listing"), `ASO.Analyses`, `ASO.Localization`, `ASO.Conversion`.**

  Every function checks app access (`Actor.can_access_app?/2` through the Ash policies); inaccessible apps behave like
  apps without data. Plain maps are returned.

  * `list/2` – all current listings of the app (every store and locale), sorted by store, then locale.
  * `get/4` – one listing or `nil`.
  * `save_manual/5` – the user pastes the listing texts (needed when the API role is missing). Needs editor rights.
    `store` is `"apple"` or `"google_play"`, `locale` a BCP-47 tag such as `"de-DE"`; `attrs` has any of the fields of
    `ASO.Rules.fields/1` (plus `marketing_url` / `support_url` for Apple); texts are trimmed, control characters
    removed, each field limited to a sane hard cap (twice the store limit) so pasted junk cannot blow up storage –
    exceeding the *store* limit is allowed and reported by the analysis, not rejected. Saves with `source: "manual"`,
    appends a snapshot when the hash changed, audits `aso.listing_saved` (field names only, never the texts). The
    attrs describe the **whole** listing: fields that are missing become empty.
  * `history/4` – snapshots (newest first, at most 100). We only know *when we saw* a change, never when it was
    published; the UI says so.
  * `diff/2`, `changed_fields/2` – compare two field maps (snapshots or listings).

  ## Content hash

  `content_hash/1` is the SHA-256 (hex) over the normalised fields (`name`, `subtitle`, `description`, `keywords`,
  `promotional_text`, `whats_new`, `short_description`, `marketing_url`, `support_url`; trimmed, line endings `\\n`,
  missing = empty). `version_label`, the source and the fetch time are not part of it, so only a change of the
  *texts* creates a snapshot.
  """

  require Ash.Query
  require Logger

  alias ReviewRelay.{Actor, Tenancy, UserError}
  alias ReviewRelay.ASO.{Access, AsoListing, AsoListingSnapshot, Diff, Rules}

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

  @typedoc "`fields` – the listing texts at the time (same keys as `t:listing/0` texts); `baseline?` marks the first observation."
  @type snapshot :: %{
          id: String.t(),
          app_id: String.t(),
          store: store(),
          locale: String.t(),
          content_hash: String.t(),
          fields: %{String.t() => String.t() | nil},
          observed_at: DateTime.t(),
          changed_fields: [String.t()],
          baseline?: boolean()
        }

  @type manual_attrs :: %{optional(atom() | String.t()) => String.t() | nil}

  @url_fields ~w(marketing_url support_url)
  @history_limit 100
  @url_cap 2048
  @locale_pattern ~r/\A[A-Za-z]{2,3}(?:-[A-Za-z0-9]{2,8}){0,3}\z/

  # ------------------------------------------------------------------------------------------------ hashing

  @doc "The fields that make up a listing's content (and its hash), in hash order."
  @spec content_fields() :: [String.t()]
  def content_fields, do: Rules.all_fields()

  @doc """
  Normalised field map (string keys, all content fields): trimmed, `\\r\\n` as `\\n`, blank as `nil`. Accepts atom and
  string keys.
  """
  @spec normalize_fields(map()) :: %{String.t() => String.t() | nil}
  def normalize_fields(attrs) do
    Map.new(content_fields(), fn field ->
      value = Map.get(attrs, field, Map.get(attrs, String.to_existing_atom(field)))
      {field, normalize_text(value)}
    end)
  end

  defp normalize_text(value) when is_binary(value) do
    case value
         |> String.replace(~r/\r\n?/, "\n")
         |> String.replace(~r/[\x{0000}-\x{0008}\x{000B}\x{000C}\x{000E}-\x{001F}\x{007F}]/u, "")
         |> String.trim() do
      "" -> nil
      text -> text
    end
  end

  defp normalize_text(_), do: nil

  @doc "SHA-256 (hex) over the normalised fields; see the moduledoc."
  @spec content_hash(map()) :: String.t()
  def content_hash(attrs) do
    fields = normalize_fields(attrs)

    payload = Enum.map_join(content_fields(), "\n", fn field -> "#{field}=#{fields[field] || ""}" end)
    :sha256 |> :crypto.hash(payload) |> Base.encode16(case: :lower)
  end

  @doc "Fields whose normalised text differs between two field maps (in `content_fields/0` order)."
  @spec changed_fields(map() | nil, map() | nil) :: [String.t()]
  def changed_fields(old, new) do
    old = normalize_fields(old || %{})
    new = normalize_fields(new || %{})
    Enum.filter(content_fields(), &(old[&1] != new[&1]))
  end

  @doc """
  Per changed field `%{field, old, new, diff}` where `diff` is the word diff (`ASO.Diff.words/2`).

      iex> ReviewRelay.ASO.Listings.diff(%{"name" => "Foo"}, %{"name" => "Foo Pro", "subtitle" => "Neu"})
      [%{field: "name", old: "Foo", new: "Foo Pro", diff: [eq: "Foo", ins: " Pro"]}, %{field: "subtitle", old: nil, new: "Neu", diff: [ins: "Neu"]}]
  """
  @spec diff(map() | nil, map() | nil) :: [map()]
  def diff(old, new) do
    old_fields = normalize_fields(old || %{})
    new_fields = normalize_fields(new || %{})

    for field <- changed_fields(old_fields, new_fields) do
      %{
        field: field,
        old: old_fields[field],
        new: new_fields[field],
        diff: Diff.words(old_fields[field], new_fields[field])
      }
    end
  end

  # ------------------------------------------------------------------------------------------------ reads

  @doc "Current listings of an app (empty for inaccessible apps)."
  @spec list(Actor.t(), String.t()) :: [listing()]
  def list(actor, app_id) do
    case Access.read_opts(actor) do
      nil ->
        []

      opts ->
        AsoListing
        |> Ash.Query.filter(app_id == ^app_id)
        |> Ash.read!(opts)
        |> Enum.sort_by(&{&1.store, &1.locale})
        |> Enum.map(&to_map/1)
    end
  rescue
    Ash.Error.Forbidden -> []
  end

  @doc "One listing or `nil`."
  @spec get(Actor.t(), String.t(), store(), String.t()) :: listing() | nil
  def get(actor, app_id, store, locale) do
    Enum.find(list(actor, app_id), &(&1.store == store and &1.locale == locale))
  end

  @doc "Snapshots of a listing, newest first (at most 100)."
  @spec history(Actor.t(), String.t(), store(), String.t()) :: [snapshot()]
  def history(actor, app_id, store, locale) do
    case Access.read_opts(actor) do
      nil ->
        []

      opts ->
        AsoListingSnapshot
        |> Ash.Query.filter(app_id == ^app_id and store == ^store and locale == ^locale)
        |> Ash.Query.sort(observed_at: :desc, created_at: :desc)
        |> Ash.Query.limit(@history_limit)
        |> Ash.read!(opts)
        |> to_snapshots()
    end
  rescue
    Ash.Error.Forbidden -> []
  end

  @doc """
  All snapshots of an app (every store and locale), newest first; `changed_fields` is relative to the previous
  snapshot of the same listing. Used by `ASO.Conversion`.
  """
  @spec app_history(Actor.t(), String.t(), keyword()) :: [snapshot()]
  def app_history(actor, app_id, opts \\ []) do
    case Access.read_opts(actor) do
      nil ->
        []

      ash_opts ->
        AsoListingSnapshot
        |> Ash.Query.filter(app_id == ^app_id)
        |> Ash.Query.sort(observed_at: :desc, created_at: :desc)
        |> Ash.Query.limit(Keyword.get(opts, :limit, 500))
        |> Ash.read!(ash_opts)
        |> Enum.group_by(&{&1.store, &1.locale})
        |> Enum.flat_map(fn {_key, snapshots} -> to_snapshots(snapshots) end)
        |> Enum.sort_by(& &1.observed_at, {:desc, DateTime})
    end
  rescue
    Ash.Error.Forbidden -> []
  end

  # `rows` newest first; changed fields are computed against the next (older) row.
  defp to_snapshots(rows) do
    rows
    |> Enum.with_index()
    |> Enum.map(fn {row, index} ->
      fields = decode_fields(row.fields_json)
      previous = rows |> Enum.at(index + 1)

      %{
        id: row.id,
        app_id: row.app_id,
        store: row.store,
        locale: row.locale,
        content_hash: row.content_hash,
        fields: fields,
        observed_at: row.observed_at,
        changed_fields: if(previous, do: changed_fields(decode_fields(previous.fields_json), fields), else: []),
        baseline?: is_nil(previous)
      }
    end)
  end

  defp decode_fields(json) do
    case Jason.decode(json || "{}") do
      {:ok, %{} = fields} -> fields
      _ -> %{}
    end
  end

  @doc false
  def to_map(%AsoListing{} = row) do
    row
    |> Map.take([:id, :app_id, :store, :locale, :version_label, :source, :content_hash, :fetched_at])
    |> Map.merge(
      Map.new(content_fields(), fn field ->
        {String.to_existing_atom(field), Map.get(row, String.to_existing_atom(field))}
      end)
    )
  end

  @doc "A stored listing reduced to the keys `ASO.Rules.analyze/2` reads."
  @spec rules_map(listing()) :: map()
  def rules_map(listing),
    do: Map.take(listing, [:store, :locale | Enum.map(content_fields(), &String.to_existing_atom/1)])

  # ------------------------------------------------------------------------------------------------ manual entry

  @doc "Saves a manually entered listing (see the moduledoc)."
  @spec save_manual(Actor.t(), String.t(), store(), String.t(), manual_attrs()) ::
          {:ok, listing()} | {:error, UserError.t()}
  def save_manual(actor, app_id, store, locale, attrs) do
    with {:ok, app} <- Access.fetch_app_for_edit(actor, app_id),
         {:ok, tenant_id} <- tenant(actor),
         :ok <- validate_store(store),
         {:ok, locale} <- validate_locale(locale),
         {:ok, fields} <- validate_fields(store, attrs || %{}) do
      result = put(tenant_id, app.id, store, locale, fields, source: "manual", version_label: version_label(attrs))

      with {:ok, %{listing: listing} = outcome} <- result do
        Access.audit(tenant_id, "aso.listing_saved",
          entity_type: "aso_listing",
          entity_id: listing.id,
          detail: %{store: store, locale: locale, status: outcome.status, changed_fields: outcome.changed_fields},
          actor: actor
        )

        {:ok, listing}
      end
    end
  end

  defp tenant(actor) do
    case Access.tenant_id(actor) do
      {:ok, tenant_id} -> {:ok, tenant_id}
      :error -> Access.forbidden()
    end
  end

  defp version_label(attrs) do
    case Map.get(attrs, :version_label, Map.get(attrs, "version_label")) do
      label when is_binary(label) ->
        label |> String.trim() |> String.slice(0, 80) |> then(&if(&1 == "", do: nil, else: &1))

      _ ->
        nil
    end
  end

  defp validate_store(store) do
    if store in Rules.stores(),
      do: :ok,
      else: {:error, UserError.new("Unbekannter Store.", "Unknown store.")}
  end

  defp validate_locale(locale) when is_binary(locale) do
    normalized = locale |> String.trim() |> String.replace("_", "-")

    if Regex.match?(@locale_pattern, normalized),
      do: {:ok, normalized},
      else:
        {:error,
         UserError.new(
           "Ungültige Sprache. Erwartet wird ein Tag wie „de-DE“ oder „en-US“.",
           "Invalid locale. Expected a tag such as “de-DE” or “en-US”."
         )}
  end

  defp validate_locale(_), do: validate_locale("")

  defp validate_fields(store, attrs) do
    supported = Rules.fields(store) ++ if(store == "apple", do: @url_fields, else: [])
    fields = attrs |> normalize_fields() |> Map.new(fn {field, value} -> {field, if(field in supported, do: value)} end)

    cond do
      Enum.all?(fields, fn {_field, value} -> is_nil(value) end) ->
        {:error,
         UserError.new(
           "Bitte mindestens ein Feld ausfüllen.",
           "Please fill in at least one field."
         )}

      too_long = Enum.find(fields, fn {field, value} -> value && String.length(value) > hard_cap(store, field) end) ->
        {field, _} = too_long
        {de, en} = Rules.field_name(field)

        {:error,
         UserError.new(
           "Das Feld „#{de}“ ist unrealistisch lang (mehr als #{hard_cap(store, field)} Zeichen). Bitte prüfen, ob der richtige Text eingefügt wurde.",
           "The field “#{en}” is unrealistically long (more than #{hard_cap(store, field)} characters). Please check that you pasted the right text."
         )}

      bad_url = Enum.find(@url_fields, &(fields[&1] && not valid_url?(fields[&1]))) ->
        {:error,
         UserError.new(
           "„#{bad_url}“ muss eine http(s)-Adresse sein.",
           "“#{bad_url}” must be an http(s) address."
         )}

      true ->
        {:ok, fields}
    end
  end

  defp hard_cap(_store, field) when field in @url_fields, do: @url_cap

  defp hard_cap(store, field) do
    case store |> Rules.limits() |> Map.get(field) do
      %{max: max, unit: :bytes} -> max * 2
      %{max: max} -> max * 2
      nil -> 8000
    end
  end

  defp valid_url?(url) do
    case URI.parse(url) do
      %URI{scheme: scheme, host: host} when scheme in ["http", "https"] and is_binary(host) and host != "" -> true
      _ -> false
    end
  end

  # ------------------------------------------------------------------------------------------------ core write

  @typedoc "Outcome of `put/6`: `status` is `:created`, `:updated` or `:unchanged`; `snapshot` is the appended snapshot or `nil`."
  @type put_result :: %{
          listing: listing(),
          status: :created | :updated | :unchanged | :manual_kept,
          snapshot: map() | nil,
          changed_fields: [String.t()]
        }

  @doc """
  Writes a listing as the system actor of the tenant (the callers gate access): inserts or updates the row, and appends
  a snapshot when the content hash differs from the newest snapshot (or none exists yet). Options: `source`
  (`"api"` default, `"manual"`), `version_label`, `observed_at` (default now), `fetched_at` (default now for `"api"`).

  This function does not check roles; use `save_manual/5` or `ASO.MetadataSync` from outside the area.
  """
  @spec put(String.t(), String.t(), store(), String.t(), map(), keyword()) ::
          {:ok, put_result()} | {:error, UserError.t()}
  def put(tenant_id, app_id, store, locale, fields, opts \\ []) do
    ash = Tenancy.system_opts(tenant_id)
    source = Keyword.get(opts, :source, "api")
    now = DateTime.utc_now()
    fields = normalize_fields(fields)
    hash = content_hash(fields)
    existing = existing_listing(app_id, store, locale, ash)

    if existing && existing.source == "manual" && source == "api" && Keyword.get(opts, :keep_manual, false) do
      {:ok, %{listing: to_map(existing), status: :manual_kept, snapshot: nil, changed_fields: []}}
    else
      write(existing, ash, {app_id, store, locale}, fields, hash, source, now, opts)
    end
  end

  defp write(existing, ash, {app_id, store, locale}, fields, hash, source, now, opts) do
    attrs =
      Map.merge(atomize(fields), %{
        app_id: app_id,
        store: store,
        locale: locale,
        source: source,
        content_hash: hash,
        version_label: Keyword.get(opts, :version_label),
        fetched_at: Keyword.get(opts, :fetched_at, if(source == "api", do: now))
      })

    with {:ok, row} <- upsert(existing, attrs, hash, ash),
         {:ok, snapshot, changed} <- snapshot(row, fields, hash, Keyword.get(opts, :observed_at, now), ash) do
      status =
        if(is_nil(existing), do: :created, else: if(existing.content_hash == hash, do: :unchanged, else: :updated))

      {:ok, %{listing: to_map(row), status: status, snapshot: snapshot, changed_fields: changed}}
    else
      {:error, error} ->
        Logger.warning("[aso] listing write failed: #{error.__struct__}")
        {:error, UserError.new("Das Listing konnte nicht gespeichert werden.", "The listing could not be saved.")}
    end
  rescue
    error in [Ash.Error.Invalid, Ash.Error.Unknown, Ash.Error.Forbidden] ->
      Logger.warning("[aso] listing write failed: #{Exception.message(error) |> String.slice(0, 200)}")
      {:error, UserError.new("Das Listing konnte nicht gespeichert werden.", "The listing could not be saved.")}
  end

  defp atomize(fields), do: Map.new(fields, fn {key, value} -> {String.to_existing_atom(key), value} end)

  defp existing_listing(app_id, store, locale, ash) do
    AsoListing
    |> Ash.Query.filter(app_id == ^app_id and store == ^store and locale == ^locale)
    |> Ash.read_one!(ash)
  end

  defp upsert(nil, attrs, _hash, ash) do
    AsoListing |> Ash.Changeset.for_create(:upsert, attrs) |> Ash.create(ash)
  end

  defp upsert(%AsoListing{} = existing, attrs, hash, ash) do
    if existing.content_hash == hash and existing.source == attrs.source and
         existing.version_label == attrs.version_label do
      # nothing changed: only the fetch time moves (manual saves without change write nothing)
      if attrs.fetched_at,
        do: existing |> Ash.Changeset.for_update(:update, %{fetched_at: attrs.fetched_at}) |> Ash.update(ash),
        else: {:ok, existing}
    else
      existing |> Ash.Changeset.for_update(:update, Map.drop(attrs, [:app_id, :store, :locale])) |> Ash.update(ash)
    end
  end

  defp snapshot(row, fields, hash, observed_at, ash) do
    latest =
      AsoListingSnapshot
      |> Ash.Query.filter(app_id == ^row.app_id and store == ^row.store and locale == ^row.locale)
      |> Ash.Query.sort(observed_at: :desc, created_at: :desc)
      |> Ash.Query.limit(1)
      |> Ash.read_one!(ash)

    if latest && latest.content_hash == hash do
      {:ok, nil, []}
    else
      changed = if latest, do: changed_fields(decode_fields(latest.fields_json), fields), else: []

      with {:ok, snapshot} <-
             AsoListingSnapshot
             |> Ash.Changeset.for_create(:create, %{
               app_id: row.app_id,
               store: row.store,
               locale: row.locale,
               content_hash: hash,
               fields_json: Jason.encode!(fields),
               observed_at: observed_at
             })
             |> Ash.create(ash) do
        {:ok, %{id: snapshot.id, observed_at: snapshot.observed_at, baseline?: is_nil(latest)}, changed}
      end
    end
  end
end
