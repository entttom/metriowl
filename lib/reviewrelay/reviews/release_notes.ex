defmodule ReviewRelay.Reviews.ReleaseNotes do
  @moduledoc """
  Release notes (`src/lib/release-notes.ts`): App Store whatsNew per locale and Google Play production track notes,
  upserted on (app, source, version, locale); context text for AI prompts and the quality gate.
  """

  require Ash.Query
  require Logger

  alias ReviewRelay.Reviews.{App, AppStore, GooglePlay, ReleaseNote}
  alias ReviewRelay.Tenancy

  @doc "Insert or update one release note row."
  def upsert(tenant_id, attrs) do
    sys = Tenancy.system_opts(tenant_id)
    app_id = attrs.app_id
    source = attrs.source
    version = attrs.version
    locale = attrs.locale

    existing =
      ReleaseNote
      |> Ash.Query.filter(app_id == ^app_id and source == ^source and version == ^version and locale == ^locale)
      |> Ash.read_one!(sys)

    if existing do
      changes =
        if source == "google_play",
          do: Map.take(attrs, [:notes, :version_code, :synced_at]),
          else: Map.take(attrs, [:notes, :platform, :released_at, :synced_at])

      existing |> Ash.Changeset.for_update(:update, changes) |> Ash.update!(sys)
    else
      ReleaseNote |> Ash.Changeset.for_create(:create, attrs) |> Ash.create!(sys)
    end

    :ok
  end

  @doc "Syncs release notes of all enabled apps. Returns `{:ok, %{app_store, google_play, failed}}`."
  def sync_all(tenant_id) do
    apps = App |> Ash.Query.filter(enabled == true) |> Ash.read!(Tenancy.system_opts(tenant_id))

    result =
      Enum.reduce(apps, %{app_store: 0, google_play: 0, failed: 0}, fn app, acc ->
        acc =
          case AppStore.sync_release_notes(tenant_id, app) do
            {:ok, count} ->
              Map.update!(acc, :app_store, &(&1 + count))

            {:error, reason} ->
              Logger.warning(
                "[worker] App Store release-note sync failed for #{app.name}: #{AppStore.error_text(reason)}"
              )

              Map.update!(acc, :failed, &(&1 + 1))
          end

        Map.update!(acc, :google_play, &(&1 + GooglePlay.sync_release_notes(tenant_id, app)))
      end)

    {:ok, result}
  end

  @doc "Release notes of an app (one version, or the latest 30)."
  def for_app(tenant_id, app_id, version \\ nil) do
    ReleaseNote
    |> Ash.Query.filter(app_id == ^app_id)
    |> then(fn q ->
      if version in [nil, ""],
        do: q |> Ash.Query.sort(released_at: :desc_nils_last, synced_at: :desc, locale: :asc) |> Ash.Query.limit(30),
        else: q |> Ash.Query.filter(version == ^version) |> Ash.Query.sort(locale: :asc)
    end)
    |> Ash.read!(Tenancy.system_opts(tenant_id))
  end

  @doc "Prompt context (at most 8 notes) or \"\"."
  def context(tenant_id, app_id, version \\ nil) do
    case tenant_id |> for_app(app_id, version) |> Enum.take(8) do
      [] ->
        ""

      rows ->
        "Official release notes (authoritative only for what they explicitly state):\n" <>
          Enum.map_join(rows, "\n", &"- #{&1.source} #{&1.version} #{&1.locale}: #{&1.notes}")
    end
  end
end
