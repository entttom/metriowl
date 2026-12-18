defmodule MetriOwl.Reviews.AppMerge do
  @moduledoc """
  Merges an Android-only app (no App Store connection, no Apple id, a Google Play package name) into another app of
  the tenant, typically the iOS app with the same name: afterwards one app carries both stores.

  `merge/3` runs in one transaction under the `android-app:<tenant>` lock (the same as `AndroidApps.create/2`,
  `AndroidApps.import_discovered/3` and the Google Play mapping in `AppSettings`) and with both `apps` rows locked
  `FOR UPDATE`, so no poller can add rows for the source app meanwhile:

    1. Every table with a foreign key to `apps` (read from the catalog by the SQL function `mo_merge_app_rows`, so
       new tables of any area are included) gets `app_id` of the source rewritten to the target. A source row that
       would collide with a target row under a unique index that contains `app_id` (e.g. one health score per app,
       one executive brief per app and day) is dropped first: the target's row wins.
    2. `user_app_access` is not moved: the access list of the target stays as it is, so nobody gains access to the
       target's data through the merge. The source's rows go with the source app.
    3. `cross_app_signals.app_ids_json` (no foreign key) gets the source id replaced.
    4. The source app is deleted; then the target takes over its Google Play mapping (connection, package name,
       polling state) and fills its own empty per-app settings from the source.

  `merge_duplicates/2` uses the same steps for copies of one App Store app (same Apple id) that two keys of one Apple
  team imported separately; there the access lists are joined, since both copies are the same app.
  """

  require Ash.Query
  require Logger

  alias MetriOwl.Actor
  alias MetriOwl.Insights.CrossAppSignal
  alias MetriOwl.Repo
  alias MetriOwl.Reviews.{App, Records}
  alias MetriOwl.Tenancy

  # Not moved: the target's access list decides who sees the merged app.
  @not_moved ["user_app_access"]

  @google_fields [
    :google_play_connection_id,
    :google_package_name,
    :google_play_enabled,
    :google_last_polled_at,
    :google_last_error
  ]

  # Per-app settings the target takes from the source when it has none of its own.
  @fill_blank [
    :primary_locale,
    :telegram_target_id,
    :ai_prompt,
    :model_override,
    :support_email,
    :support_url,
    :tone,
    :addressing,
    :known_issues,
    :allowed_claims,
    :forbidden_claims,
    :response_max_chars
  ]

  @doc "True for an app that exists only on Google Play (no App Store connection, no Apple id, a package name)."
  def android_only?(%App{} = app),
    do: blank?(app.connection_id) and blank?(app.apple_id) and not blank?(app.google_package_name)

  @doc "Apps (from `apps`) that `source` can be merged into: every other app without a Google Play package name."
  def candidates(apps, %App{} = source) do
    if android_only?(source),
      do: Enum.filter(apps, &(&1.id != source.id and blank?(&1.google_package_name))),
      else: []
  end

  @doc """
  The candidate that most likely is the same product as `source`: same name (ignoring case, punctuation and words such
  as "Android" or "iOS"), or the same last segment of bundle id and package name. nil when none or several match.
  """
  def suggested_target(apps, %App{} = source) do
    case Enum.filter(candidates(apps, source), &same_product?(source, &1)) do
      [target] -> target
      _ -> nil
    end
  end

  @doc "`[{source, target}]` for every Android-only app among `apps` with a `suggested_target/2`; each target once."
  def suggestions(apps) do
    apps
    |> Enum.filter(&android_only?/1)
    |> Enum.map(&{&1, suggested_target(apps, &1)})
    |> Enum.reject(fn {_source, target} -> is_nil(target) end)
    |> Enum.group_by(fn {_source, target} -> target.id end)
    |> Enum.flat_map(fn
      {_target_id, [pair]} -> [pair]
      {_target_id, _several} -> []
    end)
    |> Enum.sort_by(fn {source, _target} -> String.downcase(source.name) end)
  end

  defp same_product?(source, target) do
    key = name_key(source.name)
    segment = last_segment(source.google_package_name)

    (key != "" and key == name_key(target.name)) or (segment != nil and segment == last_segment(target.bundle_id))
  end

  @platform_words ~w(android ios iphone ipad google play app)

  defp name_key(name) do
    name
    |> to_string()
    |> String.downcase()
    |> String.split(~r/[^\p{L}\p{N}]+/u, trim: true)
    |> Enum.reject(&(&1 in @platform_words))
    |> Enum.join()
  end

  defp last_segment(nil), do: nil
  defp last_segment(""), do: nil
  defp last_segment(id), do: id |> String.downcase() |> String.split(".") |> List.last()

  @doc """
  Merges the Android-only app `source_id` into `target_id` (tenant admin). Returns `{:ok, {de, en}}` or
  `{:error, {de, en}, detail}`.
  """
  def merge(%Actor{} = actor, source_id, target_id) do
    tenant_id = actor.tenant_id

    cond do
      not Actor.admin?(actor) ->
        error("Nur Admins dürfen Apps zusammenführen.", "Only admins may merge apps.")

      source_id in [nil, ""] or target_id in [nil, ""] ->
        error("Bitte die App auswählen, mit der zusammengeführt wird.", "Please select the app to merge with.")

      source_id == target_id ->
        error("Eine App kann nicht mit sich selbst zusammengeführt werden.", "An app cannot be merged with itself.")

      true ->
        tenant_id
        |> locked_run(actor, source_id, target_id)
        |> case do
          {:ok, {source, target, moved}} ->
            audit(actor, source, target, moved)

            {:ok,
             {"„#{source.name}“ wurde mit „#{target.name}“ zusammengeführt. Die App hat jetzt Reviews und Daten aus beiden Stores.",
              "“#{source.name}” was merged into “#{target.name}”. The app now has reviews and data from both stores."}}

          {:error, {:error, _text, _detail} = error} ->
            error

          {:error, _other} ->
            error(
              "Die Apps konnten nicht zusammengeführt werden. Es wurde nichts geändert.",
              "The apps could not be merged. Nothing was changed."
            )
        end
    end
  end

  # ------------------------------------------------------------------------------------------- same Apple id

  @doc """
  Groups of App Store apps among `apps` that share an Apple id: the same Apple app imported once per key of one
  Apple team (before `AppStore.sync_apps/3` looked across connections). Each group is a list of at least two apps.
  """
  def duplicate_groups(apps) do
    apps
    |> Enum.reject(&blank?(&1.apple_id))
    |> Enum.group_by(& &1.apple_id)
    |> Map.values()
    |> Enum.filter(&match?([_, _ | _], &1))
    |> Enum.sort_by(fn [app | _] -> String.downcase(app.name || "") end)
  end

  @doc """
  Merges every group of `duplicate_groups/1` into one app (tenant admin). The app that stays is the one under a
  connection in `preferred_connection_ids` (the accounts with sales data, so sales and statistics keep working),
  else the one fetched most recently. Rows of every area move like in `merge/3`; access lists are joined (both
  copies are the same app); the kept app takes over a Google Play mapping and fills its empty settings. A group in
  which two copies carry different Google Play packages is left alone.

  Returns `{:ok, {de, en}}` or `{:error, {de, en}, detail}`.
  """
  def merge_duplicates(%Actor{} = actor, preferred_connection_ids \\ []) do
    if Actor.admin?(actor) do
      groups = App |> Ash.read!(Tenancy.opts(actor)) |> duplicate_groups()

      results =
        Enum.map(groups, fn group ->
          [target | sources] = Enum.sort_by(group, &target_rank(&1, preferred_connection_ids))
          merge_group(actor, target, sources)
        end)

      merged = Enum.count(results, &(&1 == :ok))
      skipped = length(results) - merged
      duplicates_result(merged, skipped)
    else
      error("Nur Admins dürfen Apps zusammenführen.", "Only admins may merge apps.")
    end
  end

  defp target_rank(app, preferred),
    do: {app.connection_id not in preferred, is_nil(app.last_polled_at), app.id}

  defp duplicates_result(0, 0),
    do: {:ok, {"Es gibt keine doppelten Apps.", "There are no duplicate apps."}}

  defp duplicates_result(0, _skipped),
    do:
      error(
        "Die doppelten Apps konnten nicht zusammengeführt werden. Es wurde nichts geändert.",
        "The duplicate apps could not be merged. Nothing was changed."
      )

  defp duplicates_result(merged, 0),
    do:
      {:ok,
       {"#{merged} doppelte App(s) wurden zusammengeführt. Reviews und Einstellungen liegen jetzt bei je einer App.",
        "#{merged} duplicate app(s) were merged. Reviews and settings now belong to one app each."}}

  defp duplicates_result(merged, skipped),
    do:
      {:ok,
       {"#{merged} doppelte App(s) wurden zusammengeführt, #{skipped} nicht (verschiedene Google-Play-Packages oder ein Fehler).",
        "#{merged} duplicate app(s) were merged, #{skipped} were not (different Google Play packages or an error)."}}

  defp merge_group(actor, target, sources) do
    packages =
      [target | sources]
      |> Enum.map(& &1.google_package_name)
      |> Enum.reject(&blank?/1)
      |> Enum.uniq_by(&String.downcase/1)

    if length(packages) > 1 do
      :skipped
    else
      case locked_duplicates_run(actor, target.id, Enum.map(sources, & &1.id)) do
        {:ok, {target, sources, moved}} ->
          Enum.each(sources, &audit_duplicate(actor, &1, target, moved))
          :ok

        _ ->
          :failed
      end
    end
  end

  defp locked_duplicates_run(actor, target_id, source_ids) do
    MetriOwl.KeyLock.with_lock("android-app:#{actor.tenant_id}", fn ->
      case run_duplicates(actor, target_id, source_ids) do
        {:ok, _} = ok -> ok
        {:error, _text, _detail} = error -> Repo.rollback(error)
      end
    end)
  rescue
    exception ->
      Logger.error("duplicate app merge failed: #{inspect(exception.__struct__)}")
      {:error, :exception}
  end

  defp run_duplicates(actor, target_id, source_ids) do
    schema = Tenancy.prefix(actor.tenant_id)

    locked =
      App
      |> Ash.Query.filter(id in ^[target_id | source_ids])
      |> Ash.Query.sort(id: :asc)
      |> Ash.Query.lock(:for_update)
      |> Ash.read!(Tenancy.opts(actor))

    target = Enum.find(locked, &(&1.id == target_id))
    sources = Enum.filter(locked, &(&1.id in source_ids))

    if is_nil(target) or length(sources) != length(source_ids) or
         Enum.any?(sources, &(&1.apple_id != target.apple_id)) do
      error("Die App wurde nicht gefunden.", "The app was not found.")
    else
      opts = Tenancy.opts(actor, return_notifications?: true)

      {target, moved} =
        Enum.reduce(sources, {target, %{}}, fn source, {target, moved} ->
          # Both copies are the same app, so whoever saw one copy keeps seeing it: access rows move too.
          MetriOwl.Reviews.Repositories.prepare_merge(actor.tenant_id, source.id, target.id)
          rows = move_rows(schema, source.id, target.id, [])
          replace_in_signals(actor.tenant_id, source.id, target.id)
          _notifications = source |> Ash.Changeset.for_destroy(:destroy) |> Ash.destroy!(opts)

          {target, _notifications} =
            target |> Ash.Changeset.for_update(:update, duplicate_takeover(source, target)) |> Ash.update!(opts)

          {target, Map.merge(moved, rows, fn _table, a, b -> a + b end)}
        end)

      {:ok, {target, sources, moved}}
    end
  end

  # Settings the kept copy lacks, plus the Google Play mapping when only the other copy has one.
  defp duplicate_takeover(source, target) do
    google =
      if blank?(target.google_package_name) and not blank?(source.google_package_name),
        do: Map.take(takeover(source, target), @google_fields),
        else: %{}

    source |> takeover(target) |> Map.drop(@google_fields) |> Map.merge(google)
  end

  defp audit_duplicate(actor, source, target, moved) do
    MetriOwl.Audit.log(actor.tenant_id, "app.merged",
      entity_type: "app",
      entity_id: target.id,
      user_id: actor.user_id,
      actor: Records.actor_label(actor),
      detail: %{
        reason: "same_apple_id",
        sourceAppId: source.id,
        sourceName: source.name,
        sourceConnectionId: source.connection_id,
        targetName: target.name,
        appleId: target.apple_id,
        moved: moved
      }
    )
  end

  # A raise inside (a constraint, an unexpected index) rolls the whole transaction back; it is logged without data
  # and reported as "nothing was changed".
  defp locked_run(tenant_id, actor, source_id, target_id) do
    MetriOwl.KeyLock.with_lock("android-app:#{tenant_id}", fn ->
      case run(actor, source_id, target_id) do
        {:ok, _} = ok -> ok
        {:error, _text, _detail} = error -> Repo.rollback(error)
      end
    end)
  rescue
    exception ->
      Logger.error("app merge failed: #{inspect(exception.__struct__)}")
      {:error, :exception}
  end

  defp run(actor, source_id, target_id) do
    schema = Tenancy.prefix(actor.tenant_id)

    # Both rows locked (in id order): a poller cannot insert rows for the source app until the merge is done.
    locked =
      App
      |> Ash.Query.filter(id in ^[source_id, target_id])
      |> Ash.Query.sort(id: :asc)
      |> Ash.Query.lock(:for_update)
      |> Ash.read!(Tenancy.opts(actor))

    source = Enum.find(locked, &(&1.id == source_id))
    target = Enum.find(locked, &(&1.id == target_id))

    cond do
      is_nil(source) or is_nil(target) ->
        error("Die App wurde nicht gefunden.", "The app was not found.")

      not android_only?(source) ->
        error(
          "Nur eine reine Android-App kann in eine andere App überführt werden.",
          "Only an Android-only app can be merged into another app."
        )

      not blank?(target.google_package_name) ->
        error(
          "„#{target.name}“ hat schon einen Google-Play-Package-Namen.",
          "“#{target.name}” already has a Google Play package name."
        )

      true ->
        MetriOwl.Reviews.Repositories.prepare_merge(actor.tenant_id, source.id, target.id)
        moved = move_rows(schema, source.id, target.id)
        replace_in_signals(actor.tenant_id, source.id, target.id)

        # Inside the transaction: notifications are returned (and dropped) instead of being sent half-way.
        opts = Tenancy.opts(actor, return_notifications?: true)
        _notifications = source |> Ash.Changeset.for_destroy(:destroy) |> Ash.destroy!(opts)

        {target, _notifications} =
          target |> Ash.Changeset.for_update(:update, takeover(source, target)) |> Ash.update!(opts)

        {:ok, {source, target, moved}}
    end
  end

  defp takeover(source, target) do
    filled =
      for field <- @fill_blank,
          blank?(Map.get(target, field)),
          not blank?(Map.get(source, field)),
          into: %{},
          do: {field, Map.get(source, field)}

    # GitHub repositories move with the other app rows (`app_repositories`, see `Repositories.prepare_merge/3`).
    filled
    |> Map.merge(%{
      google_play_connection_id: source.google_play_connection_id,
      google_package_name: source.google_package_name,
      google_play_enabled: source.google_play_enabled,
      google_last_polled_at: source.google_last_polled_at,
      google_last_error: source.google_last_error
    })
  end

  # `mo_merge_app_rows` (migration `AppMergeFunction`) builds the per-table statements in SQL from the catalog, so
  # tables of every area are included and no identifier is spliced in Elixir. Returns `%{"table" => moved_rows}`.
  defp move_rows(schema, source_id, target_id, not_moved \\ @not_moved) do
    %{rows: [[moved]]} =
      Repo.query!("SELECT public.mo_merge_app_rows($1, $2, $3, $4)", [schema, source_id, target_id, not_moved])

    moved
  end

  # `cross_app_signals.app_ids_json` lists app ids without a foreign key.
  defp replace_in_signals(tenant_id, source_id, target_id) do
    opts = Tenancy.system_opts(tenant_id)

    CrossAppSignal
    |> Ash.Query.filter(contains(app_ids_json, ^source_id))
    |> Ash.read!(opts)
    |> Enum.each(fn signal ->
      with {:ok, ids} when is_list(ids) <- Jason.decode(signal.app_ids_json || "[]"), true <- source_id in ids do
        ids = ids |> Enum.map(&if(&1 == source_id, do: target_id, else: &1)) |> Enum.uniq()

        signal
        |> Ash.Changeset.for_update(:update, %{app_ids_json: Jason.encode!(ids)})
        |> Ash.update!(Keyword.put(opts, :return_notifications?, true))
      end
    end)
  end

  defp audit(actor, source, target, moved) do
    MetriOwl.Audit.log(actor.tenant_id, "app.merged",
      entity_type: "app",
      entity_id: target.id,
      user_id: actor.user_id,
      actor: Records.actor_label(actor),
      detail: %{
        sourceAppId: source.id,
        sourceName: source.name,
        targetName: target.name,
        packageName: source.google_package_name,
        moved: moved
      }
    )
  end

  defp error(de, en), do: {:error, {de, en}, nil}

  defp blank?(nil), do: true
  defp blank?(value) when is_binary(value), do: String.trim(value) == ""
  defp blank?(_), do: false
end
