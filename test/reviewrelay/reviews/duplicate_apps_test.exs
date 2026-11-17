defmodule ReviewRelay.Reviews.DuplicateAppsTest do
  @moduledoc """
  Two App Store Connect keys of the same Apple team (e.g. one for reviews, one with the Finance role) list the same
  apps. `AppStore.sync_apps/3` keeps one app per Apple id across connections, and `AppMerge.merge_duplicates/2`
  merges the copies that were imported before into one app.
  """
  use ReviewRelay.DataCase, async: false

  import ReviewRelay.ReviewsFixtures

  alias ReviewRelay.{Repo, Tenancy}
  alias ReviewRelay.Reviews.{App, AppMerge, AppStore, Records, Review}
  alias ReviewRelay.Sales.{Filters, Metrics}
  alias ReviewRelay.{SalesFixtures, SalesIntelFixtures}

  require Ash.Query

  setup do
    tenant = TestTenants.a()
    reviews_key = asc_connection_fixture(tenant, %{name: "App Store Connect"})
    finance_key = asc_connection_fixture(tenant, %{name: "Finanzen Apple", key_id: "KEY456"})

    {:ok,
     tenant: tenant, admin: actor(tenant, TestTenants.admin(tenant)), reviews_key: reviews_key, finance_key: finance_key}
  end

  defp stub_apps(items) do
    Req.Test.stub(ReviewRelay.ExternalHTTP, fn conn ->
      if conn.request_path == "/v1/apps" do
        Req.Test.json(conn, %{
          data:
            Enum.map(items, fn {id, name, bundle} ->
              %{id: id, type: "apps", attributes: %{name: name, bundleId: bundle, primaryLocale: "de-DE"}}
            end),
          links: %{}
        })
      else
        Plug.Conn.send_resp(conn, 404, "")
      end
    end)
  end

  defp apps_with_apple_id(tenant, apple_id),
    do: App |> Ash.Query.filter(apple_id == ^apple_id) |> Ash.read!(sys(tenant))

  describe "AppStore.sync_apps/3 across connections" do
    test "a second key of the same team does not import the apps again", ctx do
      %{tenant: tenant, reviews_key: reviews_key, finance_key: finance_key} = ctx
      stub_apps([{"100", "Hitze-V", "org.example.hitzev"}, {"200", "Grist", "org.example.grist"}])

      assert {:ok, 2} = AppStore.sync_apps(tenant.id, reviews_key.id)
      stub_apps([{"100", "Hitze-V", "org.example.hitzev"}, {"300", "Noco", "org.example.noco"}])
      assert {:ok, 2} = AppStore.sync_apps(tenant.id, finance_key.id)

      assert [hitze] = apps_with_apple_id(tenant, "100")
      assert hitze.connection_id == reviews_key.id
      assert [noco] = apps_with_apple_id(tenant, "300")
      assert noco.connection_id == finance_key.id
      assert length(all(tenant, App)) == 3
    end

    test "an app whose connection is disabled moves to the syncing connection", ctx do
      %{tenant: tenant, reviews_key: reviews_key, finance_key: finance_key} = ctx
      app = app_fixture(tenant, %{name: "Hitze-V", connection_id: reviews_key.id, apple_id: "100"})
      Records.update!(tenant.id, reviews_key, %{enabled: false})

      stub_apps([{"100", "Hitze-V", "org.example.hitzev"}])
      assert {:ok, 1} = AppStore.sync_apps(tenant.id, finance_key.id)

      assert [moved] = apps_with_apple_id(tenant, "100")
      assert moved.id == app.id
      assert moved.connection_id == finance_key.id
    end
  end

  describe "AppMerge.merge_duplicates/2" do
    setup %{tenant: tenant, reviews_key: reviews_key, finance_key: finance_key} do
      gp = google_connection_fixture(tenant)

      review_copy =
        app_fixture(tenant, %{
          name: "Hitze-V",
          connection_id: reviews_key.id,
          apple_id: "100",
          support_email: "help@example.test",
          google_play_connection_id: gp.id,
          google_package_name: "org.example.hitzev",
          google_play_enabled: true,
          last_polled_at: DateTime.utc_now()
        })

      finance_copy =
        app_fixture(tenant, %{name: "Hitze-V", connection_id: finance_key.id, apple_id: "100", support_email: nil})

      single = app_fixture(tenant, %{name: "Grist", connection_id: finance_key.id, apple_id: "200"})

      {:ok, gp: gp, review_copy: review_copy, finance_copy: finance_copy, single: single}
    end

    test "groups copies by Apple id", %{tenant: tenant, review_copy: review_copy, finance_copy: finance_copy} do
      assert [[a, b]] = AppMerge.duplicate_groups(all(tenant, App))
      assert Enum.sort([a.id, b.id]) == Enum.sort([review_copy.id, finance_copy.id])
    end

    test "keeps the copy under the sales account with all reviews, access and the Google Play mapping", ctx do
      %{tenant: tenant, admin: admin, finance_key: finance_key, gp: gp} = ctx
      %{review_copy: review_copy, finance_copy: finance_copy, single: single} = ctx

      r1 = review_fixture(tenant, review_copy)
      r2 = review_fixture(tenant, finance_copy)
      user = user_fixture(tenant, %{access_all_apps: false})
      grant_app(tenant, user, review_copy)

      assert {:ok, {de, en}} = AppMerge.merge_duplicates(admin, [finance_key.id])
      assert de =~ "1 doppelte App(s) wurden zusammengeführt"
      assert en =~ "1 duplicate app(s) were merged"

      assert [kept] = apps_with_apple_id(tenant, "100")
      assert kept.id == finance_copy.id
      assert kept.connection_id == finance_key.id
      assert kept.google_package_name == "org.example.hitzev"
      assert kept.google_play_connection_id == gp.id
      assert kept.google_play_enabled
      assert kept.support_email == "help@example.test"

      assert reload(tenant, r1).app_id == kept.id
      assert reload(tenant, r2).app_id == kept.id
      assert tenant |> all(Review) |> Enum.map(& &1.app_id) |> Enum.uniq() == [kept.id]

      schema = Tenancy.prefix(tenant.id)
      %{rows: rows} = Repo.query!(~s(SELECT user_id FROM "#{schema}".user_app_access WHERE app_id = $1), [kept.id])
      assert rows == [[user.id]]

      assert reload(tenant, single).id == single.id
      assert AppMerge.duplicate_groups(all(tenant, App)) == []
      assert {:ok, {"Es gibt keine doppelten Apps.", _}} = AppMerge.merge_duplicates(admin, [finance_key.id])
    end

    test "sales data split over both copies ends up on the kept app, without double counting", ctx do
      %{tenant: tenant, admin: admin, finance_key: finance_key} = ctx
      %{review_copy: review_copy, finance_copy: finance_copy} = ctx
      source = SalesIntelFixtures.source!(tenant)
      today = ~D[2026-11-04]

      # older days were imported under one copy, the newest days under the other (as when the mapping switched)
      SalesIntelFixtures.download_series(tenant, source, review_copy, ~D[2026-10-20], ~D[2026-10-29], 7)
      SalesIntelFixtures.download_series(tenant, source, finance_copy, ~D[2026-10-30], ~D[2026-11-03], 3)

      sales_admin = SalesFixtures.actor_for(tenant, "admin")

      filters =
        Filters.normalize_filters(%{"from" => "2026-10-20", "to" => "2026-11-03"}, today: today)

      before = Metrics.apps_overview(sales_admin, filters, today: today)

      assert before |> Enum.filter(&(&1.app.name == "Hitze-V")) |> Enum.map(& &1.kpis.downloads) |> Enum.sort() == [
               15,
               70
             ]

      assert {:ok, _} = AppMerge.merge_duplicates(admin, [finance_key.id])

      after_merge = Metrics.apps_overview(sales_admin, filters, today: today)
      assert [hitze] = Enum.filter(after_merge, &(&1.app.name == "Hitze-V"))
      assert hitze.app.id == finance_copy.id
      assert hitze.kpis.downloads == 85
      assert Metrics.overview(sales_admin, filters, today: today).kpis.current.downloads == 85
    end

    test "without a preferred account the most recently fetched copy stays", ctx do
      %{tenant: tenant, admin: admin, review_copy: review_copy} = ctx

      assert {:ok, _} = AppMerge.merge_duplicates(admin, [])
      assert [kept] = apps_with_apple_id(tenant, "100")
      assert kept.id == review_copy.id
    end

    test "leaves copies with different Google Play packages alone and refuses non-admins", ctx do
      %{tenant: tenant, admin: admin, finance_copy: finance_copy, gp: gp} = ctx

      Records.update!(tenant.id, finance_copy, %{
        google_play_connection_id: gp.id,
        google_package_name: "org.example.other"
      })

      member = actor(tenant, user_fixture(tenant, %{role: "editor"}))
      assert {:error, {"Nur Admins dürfen Apps zusammenführen.", _}, nil} = AppMerge.merge_duplicates(member, [])

      assert {:error, {de, _en}, nil} = AppMerge.merge_duplicates(admin, [])
      assert de =~ "konnten nicht zusammengeführt werden"
      assert length(apps_with_apple_id(tenant, "100")) == 2
    end
  end
end
