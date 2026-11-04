defmodule ReviewRelay.ASO.ListingsTest do
  @moduledoc "Listings: manual entry, content hash, snapshots on change only, history, diff, authorization."
  use ReviewRelay.DataCase, async: false

  import ReviewRelay.ReviewsFixtures, only: [audit_exists?: 3, all: 2]

  alias ReviewRelay.ASO.{AsoListingSnapshot, Listings}
  alias ReviewRelay.{SalesFixtures, TestTenants, UserError}

  doctest ReviewRelay.ASO.Listings
  doctest ReviewRelay.ASO.Diff

  setup do
    tenant = TestTenants.a()
    app = app_fixture(tenant)
    %{tenant: tenant, app: app, editor: SalesFixtures.actor_for(tenant, "editor")}
  end

  defp attrs(extra \\ %{}) do
    Map.merge(
      %{name: "Kochbuch Pro", subtitle: "Rezepte, Wochenplan, Einkauf", keywords: "rezepte,wochenplan,einkaufsliste"},
      extra
    )
  end

  describe "save_manual/5" do
    test "stores the listing as manual, appends a baseline snapshot and audits without texts", %{
      tenant: tenant,
      app: app,
      editor: editor
    } do
      assert {:ok, listing} =
               Listings.save_manual(editor, app.id, "apple", "de-DE", attrs(%{description: "Zeile 1\r\nZeile 2"}))

      assert %{source: "manual", store: "apple", locale: "de-DE", name: "Kochbuch Pro", fetched_at: nil} = listing
      assert listing.description == "Zeile 1\nZeile 2"
      assert listing.content_hash == Listings.content_hash(attrs(%{description: "Zeile 1\nZeile 2"}))

      assert [%{baseline?: true, changed_fields: [], content_hash: hash}] =
               Listings.history(editor, app.id, "apple", "de-DE")

      assert hash == listing.content_hash
      assert audit_exists?(tenant, "aso.listing_saved", listing.id)

      audit = Enum.find(all(tenant, ReviewRelay.Accounts.AuditLog), &(&1.event == "aso.listing_saved"))
      refute audit.detail =~ "Rezepte"
    end

    test "a snapshot is appended only when the content changed", %{app: app, editor: editor} do
      {:ok, _} = Listings.save_manual(editor, app.id, "apple", "de-DE", attrs())
      {:ok, _} = Listings.save_manual(editor, app.id, "apple", "de-DE", attrs())
      assert [_baseline] = Listings.history(editor, app.id, "apple", "de-DE")

      {:ok, _} = Listings.save_manual(editor, app.id, "apple", "de-DE", attrs(%{subtitle: "Rezepte und Planer"}))

      {:ok, _} =
        Listings.save_manual(
          editor,
          app.id,
          "apple",
          "de-DE",
          attrs(%{subtitle: "Rezepte und Planer", keywords: "a1b,c2d"})
        )

      assert [%{changed_fields: ["keywords"], baseline?: false}, %{changed_fields: ["subtitle"]}, %{baseline?: true}] =
               Listings.history(editor, app.id, "apple", "de-DE")

      assert [%{subtitle: "Rezepte und Planer", keywords: "a1b,c2d"}] = Listings.list(editor, app.id)
    end

    test "texts above the store limit are accepted (reported by the analysis), absurd lengths are not", %{
      app: app,
      editor: editor
    } do
      assert {:ok, %{name: name}} =
               Listings.save_manual(editor, app.id, "apple", "de-DE", %{name: String.duplicate("a", 31)})

      assert String.length(name) == 31

      assert {:error, %UserError{de: de, en: en}} =
               Listings.save_manual(editor, app.id, "apple", "de-DE", %{name: String.duplicate("a", 61)})

      assert de =~ "Name" and en =~ "name"

      assert {:ok, _} =
               Listings.save_manual(editor, app.id, "google_play", "de-DE", %{description: String.duplicate("a", 8000)})

      assert {:error, %UserError{}} =
               Listings.save_manual(editor, app.id, "google_play", "de-DE", %{description: String.duplicate("a", 8001)})
    end

    test "validates store, locale, fields and URLs", %{app: app, editor: editor} do
      assert {:error, %UserError{}} = Listings.save_manual(editor, app.id, "huawei", "de-DE", attrs())
      assert {:error, %UserError{}} = Listings.save_manual(editor, app.id, "apple", "not a locale!", attrs())
      assert {:error, %UserError{}} = Listings.save_manual(editor, app.id, "apple", "de-DE", %{})

      assert {:error, %UserError{}} =
               Listings.save_manual(editor, app.id, "apple", "de-DE", %{name: "x", marketing_url: "javascript:alert(1)"})

      assert {:ok, %{marketing_url: "https://example.test"}} =
               Listings.save_manual(editor, app.id, "apple", "de_DE", %{
                 name: "x",
                 marketing_url: "https://example.test"
               })

      assert [%{locale: "de-DE"}] = Listings.list(editor, app.id)

      # fields the store does not have are dropped
      assert {:ok, %{subtitle: nil, short_description: "Kurz"}} =
               Listings.save_manual(editor, app.id, "google_play", "en-US", %{
                 name: "x",
                 subtitle: "nope",
                 short_description: "Kurz"
               })
    end

    test "viewers cannot save, restricted users cannot reach other apps", %{tenant: tenant, app: app} do
      viewer = SalesFixtures.actor_for(tenant, "viewer")
      assert {:error, %UserError{}} = Listings.save_manual(viewer, app.id, "apple", "de-DE", attrs())

      other = app_fixture(tenant)
      restricted = SalesFixtures.actor_for(tenant, "editor", apps: [other])

      assert {:error, %UserError{en: "App not found."}} =
               Listings.save_manual(restricted, app.id, "apple", "de-DE", attrs())

      assert {:ok, _} = Listings.save_manual(restricted, other.id, "apple", "de-DE", attrs())

      assert all(tenant, ReviewRelay.ASO.AsoListing) |> Enum.map(& &1.app_id) == [other.id]
    end

    test "another tenant can neither save nor read", %{tenant: tenant, app: app, editor: editor} do
      {:ok, _} = Listings.save_manual(editor, app.id, "apple", "de-DE", attrs())
      foreign = SalesFixtures.actor_for(TestTenants.b(), "admin")

      assert {:error, %UserError{}} = Listings.save_manual(foreign, app.id, "apple", "de-DE", attrs())
      assert Listings.list(foreign, app.id) == []
      assert Listings.history(foreign, app.id, "apple", "de-DE") == []
      assert length(all(tenant, ReviewRelay.ASO.AsoListing)) == 1
    end

    test "readers (viewer) see listings and history of accessible apps only", %{
      tenant: tenant,
      app: app,
      editor: editor
    } do
      {:ok, _} = Listings.save_manual(editor, app.id, "apple", "de-DE", attrs())
      other = app_fixture(tenant)
      viewer = SalesFixtures.actor_for(tenant, "viewer", apps: [other])
      assert Listings.list(viewer, app.id) == []
      assert Listings.history(viewer, app.id, "apple", "de-DE") == []

      all_apps_viewer = SalesFixtures.actor_for(tenant, "viewer")
      assert [%{name: "Kochbuch Pro"}] = Listings.list(all_apps_viewer, app.id)
      assert %{name: "Kochbuch Pro"} = Listings.get(all_apps_viewer, app.id, "apple", "de-DE")
    end
  end

  describe "hash and diff" do
    test "the content hash ignores key type, whitespace at the edges and line ending style" do
      a = Listings.content_hash(%{name: " Foo ", description: "a\r\nb"})
      b = Listings.content_hash(%{"name" => "Foo", "description" => "a\nb", "subtitle" => nil})
      assert a == b
      refute a == Listings.content_hash(%{name: "Foo", description: "a b"})
    end

    test "changed_fields and diff list only what differs" do
      old = %{name: "Foo", subtitle: "Alt", description: "x"}
      new = %{name: "Foo", subtitle: "Neu", description: "x", keywords: "abc"}
      assert Enum.sort(Listings.changed_fields(old, new)) == ["keywords", "subtitle"]

      assert [%{field: "keywords", old: nil, new: "abc"}, %{field: "subtitle", diff: [del: "Alt", ins: "Neu"]}] =
               Enum.sort_by(Listings.diff(old, new), & &1.field)
    end
  end

  describe "snapshots" do
    test "app_history lists changes of all listings and marks the first snapshot as baseline", %{
      tenant: tenant,
      app: app,
      editor: editor
    } do
      {:ok, _} = Listings.save_manual(editor, app.id, "apple", "de-DE", attrs())
      {:ok, _} = Listings.save_manual(editor, app.id, "apple", "de-DE", attrs(%{subtitle: "Neu"}))
      {:ok, _} = Listings.save_manual(editor, app.id, "google_play", "en-US", %{name: "Foo"})

      history = Listings.app_history(editor, app.id)
      assert length(history) == 3
      assert Enum.count(history, & &1.baseline?) == 2
      assert length(all(tenant, AsoListingSnapshot)) == 3
    end
  end
end
