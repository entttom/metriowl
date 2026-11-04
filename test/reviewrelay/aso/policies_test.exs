defmodule ReviewRelay.ASO.PoliciesTest do
  @moduledoc "ASO tables: app-scoped reads, admin writes, editor decisions, idempotent upserts and cascades."
  use ReviewRelay.DataCase, async: false

  import ReviewRelay.SalesFixtures

  alias ReviewRelay.ASO.{AsoAnalysis, AsoKeywordIdea, AsoListing, AsoListingSnapshot, AsoSuggestion}
  alias ReviewRelay.Tenancy

  setup do
    tenant = TestTenants.a()
    app_x = app_fixture(tenant, %{name: "X"})
    app_y = app_fixture(tenant, %{name: "Y"})

    %{
      tenant: tenant,
      x: app_x,
      y: app_y,
      sys: sys(tenant),
      admin: actor(tenant, TestTenants.admin(tenant)),
      editor: actor_for(tenant, "editor"),
      viewer_x: actor_for(tenant, "viewer", apps: [app_x])
    }
  end

  defp create(actor, resource, params, action \\ :create) do
    resource |> Ash.Changeset.for_create(action, params, Tenancy.opts(actor)) |> Ash.create()
  end

  describe "isolation" do
    test "an admin of tenant B sees no listings, suggestions or keyword ideas of tenant A", ctx do
      listing_fixture(ctx.tenant, ctx.x)
      suggestion_fixture(ctx.tenant, ctx.x)
      keyword_idea_fixture(ctx.tenant, ctx.x)
      b = TestTenants.b()
      admin_b = actor(b, TestTenants.admin(b))

      for resource <- [AsoListing, AsoSuggestion, AsoKeywordIdea, AsoAnalysis, AsoListingSnapshot] do
        assert {:ok, []} = read_as(admin_b, resource)
      end
    end

    test "tenant A's admin cannot read listings of tenant B through B's schema", ctx do
      b = TestTenants.b()
      listing_fixture(b, app_fixture(b))
      assert nothing_visible?(Ash.read(AsoListing, actor: ctx.admin, tenant: Tenancy.prefix(b.id)))
    end

    test "the same locale of the same store can exist in two tenants" do
      a = TestTenants.a()
      b = TestTenants.b()
      assert %AsoListing{} = listing_fixture(a, app_fixture(a))
      assert %AsoListing{} = listing_fixture(b, app_fixture(b))
    end
  end

  describe "app scope" do
    test "a viewer restricted to app X cannot read listings, suggestions or keyword ideas of app Y", ctx do
      listing_x = listing_fixture(ctx.tenant, ctx.x)
      listing_fixture(ctx.tenant, ctx.y)
      suggestion_fixture(ctx.tenant, ctx.y)
      keyword_idea_fixture(ctx.tenant, ctx.y)

      assert {:ok, [seen]} = read_as(ctx.viewer_x, AsoListing)
      assert seen.id == listing_x.id
      assert {:ok, []} = read_as(ctx.viewer_x, AsoSuggestion)
      assert {:ok, []} = read_as(ctx.viewer_x, AsoKeywordIdea)
    end
  end

  describe "writes" do
    test "viewers and editors cannot write listings; admins can", ctx do
      params = %{app_id: ctx.x.id, store: "apple", locale: "en-US", source: "manual", content_hash: "h"}

      assert {:error, %Ash.Error.Forbidden{}} = create(ctx.viewer_x, AsoListing, params)
      assert {:error, %Ash.Error.Forbidden{}} = create(ctx.editor, AsoListing, params)
      assert {:ok, _} = create(ctx.admin, AsoListing, params)
    end

    test "an editor can accept a suggestion, which records who decided and when", ctx do
      suggestion = suggestion_fixture(ctx.tenant, ctx.x)
      assert suggestion.status == "proposed"

      assert {:ok, decided} =
               suggestion
               |> Ash.Changeset.for_update(:decide, %{status: "accepted"}, Tenancy.opts(ctx.editor))
               |> Ash.update()

      assert decided.status == "accepted"
      assert decided.decided_by == ctx.editor.user_id
      assert %DateTime{} = decided.decided_at
    end

    test "a viewer cannot decide a suggestion", ctx do
      suggestion = suggestion_fixture(ctx.tenant, ctx.x)

      assert {:error, %Ash.Error.Forbidden{}} =
               suggestion
               |> Ash.Changeset.for_update(:decide, %{status: "dismissed"}, Tenancy.opts(ctx.viewer_x))
               |> Ash.update()
    end

    test "an editor cannot decide a suggestion for an app they cannot access", ctx do
      suggestion = suggestion_fixture(ctx.tenant, ctx.y)
      editor_x = actor_for(ctx.tenant, "editor", apps: [ctx.x])

      assert {:error, _} =
               suggestion
               |> Ash.Changeset.for_update(:decide, %{status: "accepted"}, Tenancy.opts(editor_x))
               |> Ash.update()

      assert Ash.get!(AsoSuggestion, suggestion.id, ctx.sys).status == "proposed"
    end

    test "an editor cannot rewrite the suggested text through the generic update", ctx do
      suggestion = suggestion_fixture(ctx.tenant, ctx.x)

      assert {:error, %Ash.Error.Forbidden{}} =
               suggestion
               |> Ash.Changeset.for_update(:update, %{suggested_text: "Hijack"}, Tenancy.opts(ctx.editor))
               |> Ash.update()
    end

    test "an editor can accept or dismiss keyword ideas but not create them", ctx do
      idea = keyword_idea_fixture(ctx.tenant, ctx.x)

      assert {:ok, updated} =
               idea
               |> Ash.Changeset.for_update(:set_status, %{status: "accepted"}, Tenancy.opts(ctx.editor))
               |> Ash.update()

      assert updated.status == "accepted"

      assert {:error, %Ash.Error.Forbidden{}} =
               idea
               |> Ash.Changeset.for_update(:set_status, %{status: "dismissed"}, Tenancy.opts(ctx.viewer_x))
               |> Ash.update()

      assert {:error, %Ash.Error.Forbidden{}} =
               create(ctx.editor, AsoKeywordIdea, %{app_id: ctx.x.id, locale: "de-DE", term: "t", category: "use_case"})
    end

    test "statuses, stores and scores are validated", ctx do
      assert {:error, %Ash.Error.Invalid{}} =
               ctx.sys
               |> then(
                 &Ash.Changeset.for_create(
                   AsoSuggestion,
                   :create,
                   %{
                     app_id: ctx.x.id,
                     store: "apple",
                     locale: "de-DE",
                     field: "name",
                     kind: "ai",
                     suggested_text: "x",
                     status: "published"
                   },
                   &1
                 )
               )
               |> Ash.create()

      for score <- [-1, 101] do
        assert {:error, %Ash.Error.Invalid{}} =
                 AsoAnalysis
                 |> Ash.Changeset.for_create(
                   :create,
                   %{app_id: ctx.x.id, store: "apple", listing_hash: "h", score: score},
                   ctx.sys
                 )
                 |> Ash.create()
      end
    end
  end

  describe "idempotent upserts and references" do
    test "writing the listing of an app, store and locale twice keeps one row", ctx do
      params = %{
        app_id: ctx.x.id,
        store: "apple",
        locale: "de-DE",
        name: "Alt",
        source: "api",
        content_hash: "h1"
      }

      first = AsoListing |> Ash.Changeset.for_create(:upsert, params, ctx.sys) |> Ash.create!()

      second =
        AsoListing
        |> Ash.Changeset.for_create(:upsert, %{params | name: "Neu", content_hash: "h2"}, ctx.sys)
        |> Ash.create!()

      assert first.id == second.id
      assert [%{name: "Neu", content_hash: "h2"}] = Ash.read!(AsoListing, ctx.sys)
    end

    test "regenerating a keyword idea refreshes the counts but keeps the user's decision", ctx do
      idea = keyword_idea_fixture(ctx.tenant, ctx.x, %{term: "offline", mentions: 2})

      idea
      |> Ash.Changeset.for_update(:set_status, %{status: "dismissed"}, Tenancy.opts(ctx.editor))
      |> Ash.update!()

      again =
        AsoKeywordIdea
        |> Ash.Changeset.for_create(
          :upsert,
          %{
            app_id: ctx.x.id,
            locale: "de-DE",
            term: "offline",
            category: "use_case",
            mentions: 9,
            rating_avg: Decimal.new("4.33333")
          },
          ctx.sys
        )
        |> Ash.create!()

      assert again.id == idea.id
      assert again.mentions == 9
      assert again.status == "dismissed"
      assert Decimal.equal?(again.rating_avg, "4.3333")
      assert length(Ash.read!(AsoKeywordIdea, ctx.sys)) == 1
    end

    test "deleting an app deletes its listings, snapshots, analyses, suggestions and keyword ideas", ctx do
      listing_fixture(ctx.tenant, ctx.x)
      suggestion_fixture(ctx.tenant, ctx.x)
      keyword_idea_fixture(ctx.tenant, ctx.x)
      keep = listing_fixture(ctx.tenant, ctx.y)

      ReviewRelay.Fixtures.create!(ctx.tenant, AsoListingSnapshot, %{
        app_id: ctx.x.id,
        store: "apple",
        locale: "de-DE",
        content_hash: "h"
      })

      ReviewRelay.Fixtures.create!(ctx.tenant, AsoAnalysis, %{
        app_id: ctx.x.id,
        store: "apple",
        listing_hash: "h",
        score: 80
      })

      Ash.destroy!(ctx.x, ctx.sys)

      assert [%{id: id}] = Ash.read!(AsoListing, ctx.sys)
      assert id == keep.id

      for resource <- [AsoListingSnapshot, AsoAnalysis, AsoSuggestion, AsoKeywordIdea] do
        assert [] = Ash.read!(resource, ctx.sys)
      end
    end
  end
end
