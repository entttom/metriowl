defmodule ReviewRelay.ASO.MetadataSyncTest do
  @moduledoc "Store listing sync: Apple and Google Play with stubbed HTTP, permissions, change detection, read-only guarantee."
  use ReviewRelay.DataCase, async: false

  import ReviewRelay.ASOFixtures
  import ReviewRelay.ReviewsFixtures, only: [all: 2]

  alias ReviewRelay.ASO.{AsoListing, AsoListingSnapshot, GooglePlayListings, Listings, MetadataSync}
  alias ReviewRelay.{SalesFixtures, TestTenants, UserError}

  setup do
    tenant = TestTenants.a()

    %{
      tenant: tenant,
      admin: SalesFixtures.actor_for(tenant, "admin"),
      editor: SalesFixtures.actor_for(tenant, "editor")
    }
  end

  defp apple_state(extra \\ %{}) do
    Map.merge(
      %{
        infos: [
          info("info-live", "READY_FOR_SALE", ["il-de", "il-en"]),
          info("info-edit", "PREPARE_FOR_SUBMISSION", ["ie-de"])
        ],
        info_localizations: [
          info_localization("il-de", "de-DE", "Kochbuch Pro", "Rezepte und Planer"),
          info_localization("il-en", "en-US", "Cookbook Pro", "Recipes and planner"),
          info_localization("ie-de", "de-DE", "Kochbuch Pro NEU", "Entwurf")
        ],
        versions: [
          version("v-live", "5.2.0", "READY_FOR_SALE", "2026-09-01T10:00:00Z"),
          version("v-edit", "5.3.0", "PREPARE_FOR_SUBMISSION", "2026-10-20T10:00:00Z")
        ],
        version_localizations: %{
          "v-live" => [
            version_localization("vl-de", "de-DE", %{
              "description" => "Plane deine Woche.",
              "keywords" => "rezepte,planer",
              "promotionalText" => "Neu",
              "whatsNew" => "Fehlerbehebungen",
              "supportUrl" => "https://example.test/hilfe"
            }),
            version_localization("vl-en", "en-US", %{
              "description" => "Plan your week.",
              "keywords" => "recipes,planner"
            })
          ],
          "v-edit" => [version_localization("ve-de", "de-DE", %{"description" => "ENTWURF"})]
        }
      },
      extra
    )
  end

  describe "Apple" do
    test "reads name/subtitle and version texts of the live version for every locale, read-only", %{
      tenant: tenant,
      editor: editor
    } do
      app = apple_app(tenant)
      stub_apple(app.apple_id, apple_state())

      assert {:ok, summary} = MetadataSync.sync_app(editor, app.id, rate_limit: false)

      assert %{apps: 1, listings_updated: 2, listings_unchanged: 0, snapshots_added: 2, skipped: [], errors: []} =
               summary

      de = Listings.get(editor, app.id, "apple", "de-DE")

      assert %{
               name: "Kochbuch Pro",
               subtitle: "Rezepte und Planer",
               description: "Plane deine Woche.",
               keywords: "rezepte,planer"
             } = de

      assert %{
               promotional_text: "Neu",
               whats_new: "Fehlerbehebungen",
               support_url: "https://example.test/hilfe",
               source: "api"
             } = de

      assert de.version_label == "5.2.0 (READY_FOR_SALE)"
      assert %DateTime{} = de.fetched_at
      assert %{name: "Cookbook Pro", description: "Plan your week."} = Listings.get(editor, app.id, "apple", "en-US")

      requests = requests()
      assert requests != []
      assert Enum.all?(requests, fn {method, _path} -> method == "GET" end)
      assert {"GET", "/v1/apps/#{app.apple_id}/appInfos"} in requests
      assert {"GET", "/v1/appStoreVersions/v-live/appStoreVersionLocalizations"} in requests
      refute Enum.any?(requests, fn {_method, path} -> String.contains?(path, "v-edit") end)
      assert ReviewRelay.ReviewsFixtures.audit_exists?(tenant, "aso.listings_synced", app.id)
    end

    test "without a live version the editable one is used", %{tenant: tenant, editor: editor} do
      app = apple_app(tenant)

      stub_apple(
        app.apple_id,
        apple_state(%{
          infos: [info("info-edit", "PREPARE_FOR_SUBMISSION", ["ie-de"])],
          info_localizations: [info_localization("ie-de", "de-DE", "Kochbuch Pro", "Entwurf")],
          versions: [version("v-edit", "5.3.0", "PREPARE_FOR_SUBMISSION", "2026-10-20T10:00:00Z")]
        })
      )

      assert {:ok, %{listings_updated: 1}} = MetadataSync.sync_app(editor, app.id, rate_limit: false)

      assert %{description: "ENTWURF", subtitle: "Entwurf", version_label: "5.3.0 (PREPARE_FOR_SUBMISSION)"} =
               Listings.get(editor, app.id, "apple", "de-DE")
    end

    test "pagination of the version localizations is followed on Apple's host", %{tenant: tenant, editor: editor} do
      app = apple_app(tenant)
      stub_apple(app.apple_id, apple_state(%{paginate: true}))

      assert {:ok, %{listings_updated: 2}} = MetadataSync.sync_app(editor, app.id, rate_limit: false)
      assert %{description: "Plan your week."} = Listings.get(editor, app.id, "apple", "en-US")

      paths = requests() |> Enum.filter(fn {_m, path} -> String.ends_with?(path, "appStoreVersionLocalizations") end)
      assert length(paths) == 2
    end

    test "a second sync with unchanged texts adds no snapshot, a changed text adds exactly one", %{
      tenant: tenant,
      editor: editor
    } do
      app = apple_app(tenant)
      stub_apple(app.apple_id, apple_state())
      {:ok, _} = MetadataSync.sync_app(editor, app.id, rate_limit: false)

      assert {:ok, %{listings_updated: 0, listings_unchanged: 2, snapshots_added: 0}} =
               MetadataSync.sync_app(editor, app.id, rate_limit: false)

      assert length(all(tenant, AsoListingSnapshot)) == 2

      changed = apple_state()

      changed =
        put_in(
          changed,
          [:info_localizations],
          List.replace_at(
            changed.info_localizations,
            0,
            info_localization("il-de", "de-DE", "Kochbuch Pro", "Neuer Untertitel")
          )
        )

      stub_apple(app.apple_id, changed)

      assert {:ok, %{listings_updated: 1, listings_unchanged: 1, snapshots_added: 1}} =
               MetadataSync.sync_app(editor, app.id, rate_limit: false)

      assert [%{changed_fields: ["subtitle"]}, %{baseline?: true}] = Listings.history(editor, app.id, "apple", "de-DE")
    end

    test "403 keeps manual listings, reports the missing role and does not crash the tenant sync", %{
      tenant: tenant,
      editor: editor
    } do
      app = apple_app(tenant)
      {:ok, _} = Listings.save_manual(editor, app.id, "apple", "de-DE", %{name: "Manuell", description: "Von Hand"})
      stub_apple(app.apple_id, %{status: 403})

      assert {:error, %UserError{de: de, en: en}} = MetadataSync.sync_app(editor, app.id, rate_limit: false)
      assert de =~ "App Manager" and en =~ "App Manager"
      assert [%{name: "Manuell", source: "manual"}] = Listings.list(editor, app.id)

      assert {:ok, %{apps: 0, skipped: [%{app_id: app_id, store: "apple", reason: %{de: _, en: _}}], errors: []}} =
               MetadataSync.sync_tenant(tenant.id)

      assert app_id == app.id
    end

    test "manual listings are kept unless the sync is told to overwrite them", %{tenant: tenant, editor: editor} do
      app = apple_app(tenant)
      {:ok, _} = Listings.save_manual(editor, app.id, "apple", "de-DE", %{name: "Manuell", description: "Von Hand"})
      stub_apple(app.apple_id, apple_state())

      assert {:ok, %{manual_kept: 1, listings_updated: 1}} = MetadataSync.sync_app(editor, app.id, rate_limit: false)
      assert %{name: "Manuell", source: "manual"} = Listings.get(editor, app.id, "apple", "de-DE")

      assert {:ok, %{manual_kept: 0, listings_updated: 1}} =
               MetadataSync.sync_app(editor, app.id, rate_limit: false, overwrite_manual: true)

      assert %{name: "Kochbuch Pro", source: "api"} = Listings.get(editor, app.id, "apple", "de-DE")
    end

    test "other errors are listed with sanitised text, never raw upstream bodies", %{tenant: tenant} do
      app = apple_app(tenant)
      stub_apple(app.apple_id, %{status: 500})

      assert {:ok, %{apps: 0, errors: [%{reason: %{de: de, en: en}}]}} = MetadataSync.sync_tenant(tenant.id)
      assert en =~ "could not be read" and de =~ "nicht gelesen"
      refute en =~ "<html"
      assert all(tenant, AsoListing) == []
    end
  end

  describe "Google Play" do
    test "reads the listings inside an edit that is deleted and never committed", %{tenant: tenant, editor: editor} do
      app = google_app(tenant)

      stub_google(app.google_package_name, [
        %{
          "language" => "de-DE",
          "title" => "Haushaltsbuch Plus",
          "shortDescription" => "Ausgaben im Blick",
          "fullDescription" => "Lange Beschreibung"
        },
        %{
          "language" => "en-US",
          "title" => "Budget Plus",
          "shortDescription" => "Track spending",
          "fullDescription" => "Long description"
        }
      ])

      assert {:ok, %{apps: 1, listings_updated: 2, snapshots_added: 2}} =
               MetadataSync.sync_app(editor, app.id, rate_limit: false)

      assert %{
               name: "Haushaltsbuch Plus",
               short_description: "Ausgaben im Blick",
               description: "Lange Beschreibung",
               source: "api"
             } = Listings.get(editor, app.id, "google_play", "de-DE")

      base = "/androidpublisher/v3/applications/#{app.google_package_name}/edits"

      assert requests() == [
               {"POST", base},
               {"GET", base <> "/edit-1/listings"},
               {"DELETE", base <> "/edit-1"}
             ]

      assert {:ok, %{listings_unchanged: 2, snapshots_added: 0}} =
               MetadataSync.sync_app(editor, app.id, rate_limit: false)
    end

    test "the edit is deleted when reading the listings fails, a permission error is a friendly skip", %{
      tenant: tenant,
      editor: editor
    } do
      app = google_app(tenant)
      stub_google(app.google_package_name, [], listings_status: 500)
      assert {:error, %UserError{}} = MetadataSync.sync_app(editor, app.id, rate_limit: false)
      assert {"DELETE", "/androidpublisher/v3/applications/#{app.google_package_name}/edits/edit-1"} in requests()

      stub_google(app.google_package_name, [], insert_status: 403)
      assert {:error, %UserError{de: de}} = MetadataSync.sync_app(editor, app.id, rate_limit: false)
      assert de =~ "Service-Account"
      assert all(tenant, AsoListing) == []
    end

    test "the Google module refuses every request other than insert, list and delete" do
      base = "/androidpublisher/v3/applications/com.example/edits"
      assert GooglePlayListings.allowed?(:post, base)
      assert GooglePlayListings.allowed?(:get, base <> "/e1/listings")
      assert GooglePlayListings.allowed?(:delete, base <> "/e1")

      refute GooglePlayListings.allowed?(:post, base <> "/e1:commit")
      refute GooglePlayListings.allowed?(:delete, base <> "/e1:commit")
      refute GooglePlayListings.allowed?(:put, base <> "/e1/listings/de-DE")
      refute GooglePlayListings.allowed?(:patch, base <> "/e1/listings/de-DE")
      refute GooglePlayListings.allowed?(:post, base <> "/e1/listings")
      refute GooglePlayListings.allowed?(:post, "/androidpublisher/v3/applications/com.example/tracks/production")
    end
  end

  describe "permissions, limits and demo mode" do
    test "viewers and other tenants cannot start a sync, apps without a store connection explain manual entry", %{
      tenant: tenant,
      editor: editor
    } do
      app = apple_app(tenant)
      stub_apple(app.apple_id, apple_state())

      viewer = SalesFixtures.actor_for(tenant, "viewer")
      assert {:error, %UserError{}} = MetadataSync.sync_app(viewer, app.id, rate_limit: false)

      assert {:error, %UserError{}} =
               MetadataSync.sync_app(SalesFixtures.actor_for(TestTenants.b(), "admin"), app.id, rate_limit: false)

      assert requests() == []

      plain = app_fixture(tenant)
      assert {:error, %UserError{de: de}} = MetadataSync.sync_app(editor, plain.id, rate_limit: false)
      assert de =~ "manuell"
    end

    test "restricted users cannot sync apps they cannot access", %{tenant: tenant} do
      app = apple_app(tenant)
      other = app_fixture(tenant)
      restricted = SalesFixtures.actor_for(tenant, "editor", apps: [other])
      assert {:error, %UserError{en: "App not found."}} = MetadataSync.sync_app(restricted, app.id, rate_limit: false)
    end

    test "a second request within two minutes is refused", %{tenant: tenant, editor: editor} do
      app = apple_app(tenant)
      stub_apple(app.apple_id, apple_state())
      assert {:ok, _} = MetadataSync.sync_app(editor, app.id)
      assert {:error, %UserError{de: de}} = MetadataSync.sync_app(editor, app.id)
      assert de =~ "Minuten"
    end

    test "demo mode sends no request at all", %{tenant: tenant, editor: editor} do
      app = apple_app(tenant)
      stub_apple(app.apple_id, apple_state())
      enable_demo()

      assert {:ok, %{apps: 0, listings_updated: 0, errors: []}} = MetadataSync.sync_tenant(tenant.id)
      assert {:error, %UserError{}} = MetadataSync.sync_app(editor, app.id, rate_limit: false)
      assert requests() == []
    end

    test "disabled apps are not synced by the tenant pass", %{tenant: tenant} do
      app = apple_app(tenant, %{enabled: false})
      stub_apple(app.apple_id, apple_state())
      assert {:ok, %{apps: 0}} = MetadataSync.sync_tenant(tenant.id)
      assert requests() == []
    end
  end
end
