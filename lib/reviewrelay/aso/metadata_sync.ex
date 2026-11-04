defmodule ReviewRelay.ASO.MetadataSync do
  @moduledoc """
  Reads the current store listings into `AsoListing` (and appends `AsoListingSnapshot` rows when the content hash
  changed). **Owner: ASO agent (4). Consumers: UI agent ("Synchronisieren"), the background worker pass.**

  ## What is read

  * **Apple** (`ASO.AppleListings`): `appInfos` + `appInfoLocalizations` (name, subtitle), `appStoreVersions` +
    `appStoreVersionLocalizations` (description, keywords, promotional text, what's new, URLs). The live version is
    preferred, else the editable one; version and state are recorded in `version_label`.
  * **Google Play** (`ASO.GooglePlayListings`): `edits.insert`, `edits.listings.list`, `edits.delete` – the edit is
    never committed and deleted even on errors.

  ## Guarantees

  * **Read only.** The production store listing is never changed: only `GET` requests (Apple) and the three edit calls
    above (Google Play). Tests assert the request list.
  * Missing roles (HTTP 403) are not a crash: the store is reported under `skipped` with a user-readable reason that
    names what is missing; existing (manual) listings are untouched and the UI offers manual entry
    (`ASO.Listings.save_manual/5`).
  * Listings are saved with `source: "api"`. Listings with `source: "manual"` are **kept** (counted in
    `manual_kept`) unless the sync is called with `overwrite_manual: true`. A snapshot is appended only when the
    content hash differs from the newest snapshot (or none exists yet). We know *when we saw* a change, never when it
    was published.
  * Demo mode: no request at all.
  * `sync_tenant/1` (background; all enabled apps) never raises and returns `{:ok, summary}`; failures per app and
    store are listed in `errors` / `skipped` with sanitised text. **Wiring (main agent):** call it from a periodic
    pass, e.g. once a day per tenant from `Workers.SalesSync` or the scheduler; listing texts change rarely.
  * `sync_app/3` needs editor rights and app access, is rate-limited per app (once per 2 minutes unless
    `rate_limit: false`) and audited (`aso.listings_synced`, counts only).
  """

  require Ash.Query
  require Logger

  alias ReviewRelay.{Actor, DemoMode, ExternalHTTP, Tenancy, UserError}
  alias ReviewRelay.ASO.{Access, AppleListings, GooglePlayListings, Listings}
  alias ReviewRelay.Reviews.{App, AppStore, FriendlyError, GooglePlay}

  @rate_window_ms 120_000

  @type reason :: %{de: String.t(), en: String.t()}

  @typedoc "`skipped`/`errors` entries: `%{app_id:, store:, reason:}`; `manual_kept` counts manual listings left alone."
  @type summary :: %{
          apps: non_neg_integer(),
          listings_updated: non_neg_integer(),
          listings_unchanged: non_neg_integer(),
          snapshots_added: non_neg_integer(),
          manual_kept: non_neg_integer(),
          skipped: [%{app_id: String.t(), store: String.t(), reason: reason()}],
          errors: [%{app_id: String.t(), store: String.t(), reason: reason()}]
        }

  @doc "The empty summary (nothing synced)."
  @spec empty_summary() :: summary()
  def empty_summary,
    do: %{
      apps: 0,
      listings_updated: 0,
      listings_unchanged: 0,
      snapshots_added: 0,
      manual_kept: 0,
      skipped: [],
      errors: []
    }

  @doc "Adds two summaries."
  @spec merge(summary(), summary()) :: summary()
  def merge(a, b) do
    %{
      apps: a.apps + b.apps,
      listings_updated: a.listings_updated + b.listings_updated,
      listings_unchanged: a.listings_unchanged + b.listings_unchanged,
      snapshots_added: a.snapshots_added + b.snapshots_added,
      manual_kept: a.manual_kept + b.manual_kept,
      skipped: a.skipped ++ b.skipped,
      errors: a.errors ++ b.errors
    }
  end

  # ------------------------------------------------------------------------------------------------ background

  @doc "Syncs all enabled apps of a tenant (background). Never raises."
  @spec sync_tenant(String.t(), keyword()) :: {:ok, summary()} | {:error, UserError.t()}
  def sync_tenant(tenant_id, opts \\ []) do
    if DemoMode.enabled?() do
      {:ok, empty_summary()}
    else
      apps =
        App
        |> Ash.Query.filter(enabled == true)
        |> Ash.read!(Tenancy.system_opts(tenant_id))

      {:ok, Enum.reduce(apps, empty_summary(), &merge(&2, sync_one(tenant_id, &1, opts)))}
    end
  rescue
    error ->
      Logger.warning("[aso] tenant sync failed: #{error.__struct__}")
      {:ok, empty_summary()}
  end

  # ------------------------------------------------------------------------------------------------ on request

  @doc """
  Syncs one app on request of a user. Options: `overwrite_manual` (default `false`), `rate_limit` (default `true`).
  `{:error, user_error}` when nothing could be read (no store connection, missing role, ...).
  """
  @spec sync_app(Actor.t(), String.t(), keyword()) :: {:ok, summary()} | {:error, UserError.t()}
  def sync_app(actor, app_id, opts \\ []) do
    with {:ok, app} <- Access.fetch_app_for_edit(actor, app_id),
         {:ok, tenant_id} <- tenant(actor),
         :ok <- ensure_not_demo(),
         :ok <- ensure_configured(app),
         :ok <- rate_limit(tenant_id, app, opts) do
      summary = sync_one(tenant_id, app, opts)

      Access.audit(tenant_id, "aso.listings_synced",
        entity_type: "app",
        entity_id: app.id,
        detail: Map.take(summary, [:listings_updated, :listings_unchanged, :snapshots_added, :manual_kept]),
        actor: actor
      )

      result(summary)
    end
  end

  defp tenant(actor) do
    case Access.tenant_id(actor) do
      {:ok, id} -> {:ok, id}
      :error -> Access.forbidden()
    end
  end

  defp ensure_not_demo do
    if DemoMode.enabled?(),
      do:
        {:error,
         UserError.new(
           "Im Demo-Modus werden keine Store-Daten abgerufen. Die Beispieldaten sind fest hinterlegt.",
           "Store data is not fetched in demo mode. The sample data is fixed."
         )},
      else: :ok
  end

  defp ensure_configured(app) do
    if apple_configured?(app) or google_configured?(app) do
      :ok
    else
      {:error,
       UserError.new(
         "Für diese App ist keine Store-Verbindung eingerichtet. Du kannst die Store-Texte manuell eintragen.",
         "No store connection is set up for this app. You can enter the store texts manually."
       )}
    end
  end

  defp rate_limit(tenant_id, app, opts) do
    if Keyword.get(opts, :rate_limit, true) do
      case ReviewRelay.MachineRateLimit.hit("aso-sync:#{tenant_id}:#{app.id}", @rate_window_ms, 1) do
        {:allow, _} ->
          :ok

        {:deny, _} ->
          {:error,
           UserError.new(
             "Die Store-Texte wurden gerade erst abgerufen. Bitte in ein paar Minuten erneut versuchen.",
             "The store texts were just fetched. Please try again in a few minutes."
           )}
      end
    else
      :ok
    end
  end

  # all attempted stores failed -> error for the user; otherwise the summary
  defp result(%{apps: 0, skipped: [first | _]}), do: {:error, user_error(first.reason)}
  defp result(%{apps: 0, errors: [first | _]}), do: {:error, user_error(first.reason)}
  defp result(summary), do: {:ok, summary}

  defp user_error(%{de: de, en: en}), do: UserError.new(de, en)

  # ------------------------------------------------------------------------------------------------ one app

  defp sync_one(tenant_id, app, opts) do
    case :global.trans(
           {{:aso_sync, tenant_id, app.id}, self()},
           fn -> do_sync_one(tenant_id, app, opts) end,
           [node()],
           0
         ) do
      :aborted ->
        entry = %{
          app_id: app.id,
          store: "all",
          reason: %{de: "Der Abruf läuft bereits.", en: "A sync is already running."}
        }

        %{empty_summary() | skipped: [entry]}

      summary ->
        summary
    end
  rescue
    error ->
      Logger.warning("[aso] listing sync failed for app #{app.id}: #{error.__struct__}")

      entry = %{
        app_id: app.id,
        store: "all",
        reason: %{de: "Der Abruf ist unerwartet fehlgeschlagen.", en: "The sync failed unexpectedly."}
      }

      %{empty_summary() | errors: [entry]}
  end

  defp do_sync_one(tenant_id, app, opts) do
    [{"apple", apple_configured?(app)}, {"google_play", google_configured?(app)}]
    |> Enum.filter(&elem(&1, 1))
    |> Enum.reduce(empty_summary(), fn {store, _}, acc ->
      merge(acc, sync_store(tenant_id, app, store, opts))
    end)
  end

  defp apple_configured?(app), do: AppStore.app_store_app?(app)

  defp google_configured?(app),
    do:
      app.google_play_enabled == true and app.google_play_connection_id not in [nil, ""] and
        app.google_package_name not in [nil, ""]

  defp sync_store(tenant_id, app, store, opts) do
    case fetch(tenant_id, app, store) do
      {:ok, listings} ->
        persist(tenant_id, app, store, listings, opts)

      {:error, kind, text} ->
        entry = %{app_id: app.id, store: store, reason: reason(kind, store, text)}

        if kind in [:forbidden, :unauthorized, :not_found],
          do: %{empty_summary() | skipped: [entry]},
          else: %{empty_summary() | errors: [entry]}

      {:skip, reason} ->
        %{empty_summary() | skipped: [%{app_id: app.id, store: store, reason: reason}]}
    end
  end

  defp fetch(tenant_id, app, "apple") do
    case AppStore.connection_for(tenant_id, app) do
      {:ok, connection} ->
        AppleListings.fetch(tenant_id, connection, app)

      {:error, _} ->
        {:skip,
         %{
           de: "Die App-Store-Connect-Verbindung ist nicht verfügbar oder deaktiviert.",
           en: "The App Store Connect connection is unavailable or disabled."
         }}
    end
  end

  defp fetch(tenant_id, app, "google_play") do
    case GooglePlay.get_connection(tenant_id, app.google_play_connection_id) do
      %{enabled: true} ->
        GooglePlayListings.fetch(tenant_id, app)

      _ ->
        {:skip,
         %{
           de: "Die Google-Play-Verbindung ist nicht verfügbar oder deaktiviert.",
           en: "The Google Play connection is unavailable or disabled."
         }}
    end
  end

  defp persist(tenant_id, app, store, listings, opts) do
    base = %{empty_summary() | apps: 1}

    Enum.reduce(listings, base, fn listing, acc ->
      put_opts = [
        source: "api",
        version_label: listing.version_label,
        keep_manual: not Keyword.get(opts, :overwrite_manual, false)
      ]

      case Listings.put(tenant_id, app.id, store, listing.locale, listing.fields, put_opts) do
        {:ok, %{status: :manual_kept}} ->
          %{acc | manual_kept: acc.manual_kept + 1}

        {:ok, %{status: :unchanged}} ->
          %{acc | listings_unchanged: acc.listings_unchanged + 1}

        {:ok, outcome} ->
          %{
            acc
            | listings_updated: acc.listings_updated + 1,
              snapshots_added: acc.snapshots_added + if(outcome.snapshot, do: 1, else: 0)
          }

        {:error, error} ->
          entry = %{app_id: app.id, store: store, reason: %{de: error.de, en: error.en}}
          %{acc | errors: acc.errors ++ [entry]}
      end
    end)
  end

  # ------------------------------------------------------------------------------------------------ reasons

  defp reason(:forbidden, "apple", _text) do
    %{
      de:
        "Der App-Store-Connect-Key darf die Store-Texte nicht lesen. Dafür ist mindestens die Rolle App Manager, Admin oder Developer nötig. Bis dahin kannst du die Texte manuell eintragen.",
      en:
        "The App Store Connect key may not read the store texts. At least the App Manager, Admin or Developer role is required. Until then you can enter the texts manually."
    }
  end

  defp reason(:forbidden, "google_play", _text) do
    %{
      de:
        "Der Google-Service-Account darf die Store-Einträge nicht lesen. In der Play Console braucht er Zugriff auf die App (z. B. Berechtigung für die Store-Präsenz). Bis dahin kannst du die Texte manuell eintragen.",
      en:
        "The Google service account may not read the store listings. In the Play Console it needs access to the app (for example the store presence permission). Until then you can enter the texts manually."
    }
  end

  defp reason(:not_found, store, _text) do
    %{
      de: "Die App wurde bei #{store_name(store)} unter der gespeicherten Kennung nicht gefunden.",
      en: "The app was not found at #{store_name(store)} under the stored identifier."
    }
  end

  defp reason(:unauthorized, "apple", text), do: friendly(text)

  defp reason(:unauthorized, "google_play", _text) do
    %{
      de: "Google hat die Anmeldung des Service-Accounts abgelehnt. Bitte die Verbindung prüfen.",
      en: "Google rejected the service account's credentials. Please check the connection."
    }
  end

  defp reason(:rate_limited, store, _text) do
    %{
      de: "#{store_name(store)} begrenzt derzeit die Anzahl der Anfragen. Bitte später erneut versuchen.",
      en: "#{store_name(store)} is currently rate-limiting requests. Please try again later."
    }
  end

  defp reason(:other, store, text) do
    detail = ExternalHTTP.sanitize_upstream_text(text, 160)

    %{
      de: "Die Store-Texte konnten bei #{store_name(store)} nicht gelesen werden (#{detail}).",
      en: "The store texts could not be read from #{store_name(store)} (#{detail})."
    }
  end

  defp friendly(text) do
    {{de, en}, _detail} = FriendlyError.explain(text, :appstore)
    %{de: de, en: en}
  end

  defp store_name("apple"), do: "App Store Connect"
  defp store_name("google_play"), do: "Google Play"
  defp store_name(other), do: other
end
