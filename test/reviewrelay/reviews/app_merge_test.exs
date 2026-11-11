defmodule ReviewRelay.Reviews.AppMergeTest do
  @moduledoc """
  `AppMerge.merge/3`: an Android-only app (e.g. imported from Google Play) is merged into the iOS app of the same
  product. Its rows of every area move to the target, colliding rows keep the target's version, access lists are not
  widened, and the target takes over the Google Play mapping.
  """
  use ReviewRelay.DataCase, async: false

  import ReviewRelay.ReviewsFixtures

  alias ReviewRelay.{Repo, Tenancy}
  alias ReviewRelay.Reviews.{App, AppMerge, Review}

  setup do
    tenant = TestTenants.a()
    gp = google_connection_fixture(tenant)

    ios = apple_app_fixture(tenant, %{name: "Hitze-V", bundle_id: "at.example.hitzev", support_email: nil})

    android =
      app_fixture(tenant, %{
        name: "Hitze-V (Android)",
        bundle_id: nil,
        google_play_connection_id: gp.id,
        google_package_name: "at.example.hitzev",
        google_play_enabled: true,
        support_email: "android@example.test"
      })

    {:ok,
     tenant: tenant,
     admin: actor(tenant, TestTenants.admin(tenant)),
     schema: Tenancy.prefix(tenant.id),
     gp: gp,
     ios: ios,
     android: android}
  end

  defp sql!(query, params), do: Repo.query!(query, params)

  describe "merge/3" do
    test "moves reviews, keeps the target's colliding rows and takes over the Google Play mapping", ctx do
      %{tenant: tenant, admin: admin, schema: s, ios: ios, android: android, gp: gp} = ctx

      ios_review = review_fixture(tenant, ios)
      play_review = review_fixture(tenant, android, %{source: "google_play", apple_review_id: "gp:merge-1"})

      # One health score per app (primary key app_id): the target's survives.
      sql!(~s|INSERT INTO "#{s}".app_health_scores (app_id, score) VALUES ($1, 10), ($2, 90)|, [android.id, ios.id])

      # Partial unique index (one active outage per app): the source's active one collides, its ended one moves.
      now = NaiveDateTime.utc_now()

      sql!(
        ~s|INSERT INTO "#{s}".outage_modes (app_id, title, status, started_at) VALUES
           ($1, 'android active', 'active', $3), ($1, 'android old', 'ended', $3), ($2, 'ios active', 'active', $3)|,
        [android.id, ios.id, now]
      )

      sql!(
        ~s|INSERT INTO "#{s}".cross_app_signals (signal_key, title, app_ids_json) VALUES ('k', 'Signal', $1)|,
        [Jason.encode!([android.id, ios.id, "other"])]
      )

      assert {:ok, {de, en}} = AppMerge.merge(admin, android.id, ios.id)
      assert de =~ "„Hitze-V (Android)“ wurde mit „Hitze-V“ zusammengeführt"
      assert en =~ "merged into “Hitze-V”"

      assert {:ok, nil} = Ash.get(App, android.id, sys(tenant) ++ [error?: false])

      merged = reload(tenant, ios)
      assert merged.google_package_name == "at.example.hitzev"
      assert merged.google_play_connection_id == gp.id
      assert merged.google_play_enabled
      assert merged.apple_id == ios.apple_id
      assert merged.support_email == "android@example.test"

      assert reload(tenant, play_review).app_id == ios.id
      assert reload(tenant, ios_review).app_id == ios.id
      assert tenant |> all(Review) |> Enum.map(& &1.app_id) |> Enum.uniq() == [ios.id]

      assert %{rows: [[90]]} = sql!(~s(SELECT score FROM "#{s}".app_health_scores WHERE app_id = $1), [ios.id])

      assert %{rows: outages} =
               sql!(~s(SELECT title FROM "#{s}".outage_modes WHERE app_id = $1 ORDER BY title), [ios.id])

      assert outages == [["android old"], ["ios active"]]

      assert %{rows: [[json]]} = sql!(~s(SELECT app_ids_json FROM "#{s}".cross_app_signals), [])
      assert Jason.decode!(json) == [ios.id, "other"]

      assert audit_exists?(tenant, "app.merged", ios.id)
    end

    test "does not widen access: the target's access list stays, the source's goes", ctx do
      %{tenant: tenant, admin: admin, schema: s, ios: ios, android: android} = ctx

      android_only_user = user_fixture(tenant, %{access_all_apps: false})
      both_user = user_fixture(tenant, %{access_all_apps: false})
      grant_app(tenant, android_only_user, android)
      grant_app(tenant, both_user, android)
      grant_app(tenant, both_user, ios)

      assert {:ok, _} = AppMerge.merge(admin, android.id, ios.id)

      assert %{rows: rows} = sql!(~s(SELECT user_id FROM "#{s}".user_app_access WHERE app_id = $1), [ios.id])
      assert rows == [[both_user.id]]
    end

    test "rejects non-admins, an app that is not Android-only and a target with a package name", ctx do
      %{tenant: tenant, admin: admin, ios: ios, android: android, gp: gp} = ctx

      editor = actor(tenant, user_fixture(tenant, %{role: "editor"}))
      assert {:error, {"Nur Admins dürfen Apps zusammenführen.", _}, nil} = AppMerge.merge(editor, android.id, ios.id)

      assert {:error, {"Nur eine reine Android-App kann in eine andere App überführt werden.", _}, nil} =
               AppMerge.merge(admin, ios.id, android.id)

      other = app_fixture(tenant, %{google_play_connection_id: gp.id, google_package_name: "com.example.other"})

      assert {:error, {de, _en}, nil} = AppMerge.merge(admin, android.id, other.id)
      assert de =~ "hat schon einen Google-Play-Package-Namen"

      assert {:error, _, nil} = AppMerge.merge(admin, android.id, android.id)

      # Nothing was changed.
      assert reload(tenant, android).google_package_name == "at.example.hitzev"
      assert is_nil(reload(tenant, ios).google_package_name)
    end

    test "an app of another tenant is not found and nothing moves", ctx do
      %{tenant: tenant, admin: admin, android: android} = ctx

      b = TestTenants.b()
      foreign = app_fixture(b, %{name: "Hitze-V"})

      assert {:error, {"Die App wurde nicht gefunden.", _}, nil} = AppMerge.merge(admin, android.id, foreign.id)
      assert reload(tenant, android).google_package_name == "at.example.hitzev"
      assert is_nil(reload(b, foreign).google_package_name)
    end
  end

  describe "suggestions/1" do
    test "pairs an Android-only app with the app of the same name or bundle id", ctx do
      %{tenant: tenant, ios: ios, android: android, gp: gp} = ctx

      by_bundle = app_fixture(tenant, %{name: "Wetter Pro", bundle_id: "com.example.weather"})

      play_weather =
        app_fixture(tenant, %{
          name: "Weather for Android",
          bundle_id: nil,
          google_play_connection_id: gp.id,
          google_package_name: "org.example.weather"
        })

      _unmatched =
        app_fixture(tenant, %{
          name: "Something else",
          bundle_id: nil,
          google_play_connection_id: gp.id,
          google_package_name: "org.example.unique"
        })

      apps = AppMerge.suggestions(all(tenant, App))
      pairs = Enum.map(apps, fn {source, target} -> {source.id, target.id} end)

      assert {android.id, ios.id} in pairs
      assert {play_weather.id, by_bundle.id} in pairs
      assert length(pairs) == 2
    end
  end

  test "no table that references apps has an expression unique index (rr_merge_app_rows rejects them)", %{schema: s} do
    %{rows: tables} =
      sql!(
        """
        SELECT DISTINCT c.conrelid::regclass::text
        FROM pg_constraint c
        WHERE c.contype = 'f' AND c.confrelid = to_regclass($1::text)
        """,
        ["#{s}.apps"]
      )

    assert ["#{s}.reviews"] in tables

    %{rows: expression_indexes} =
      sql!(
        """
        SELECT i.indexrelid::regclass::text FROM pg_index i
        WHERE i.indisunique AND i.indexprs IS NOT NULL AND i.indrelid::regclass::text = ANY($1)
        """,
        [List.flatten(tables)]
      )

    assert expression_indexes == []
  end
end
