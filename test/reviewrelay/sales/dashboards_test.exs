defmodule ReviewRelay.Sales.DashboardsTest do
  @moduledoc """
  Saved dashboards of `/sales`: lazy first dashboard, create from presets, copies and team templates, limits and
  names, stored filters and layouts, and the policies across users and tenants (`ReviewRelay.TestTenants.a/0`, `b/0`).
  """
  use ReviewRelay.DataCase

  require Ash.Query

  alias ReviewRelay.Sales.{DashboardLayout, Dashboards, SalesDashboard}
  alias ReviewRelay.{SalesFixtures, Tenancy, TestTenants, UserError}

  setup do
    tenant = TestTenants.a()

    %{
      tenant: tenant,
      admin: SalesFixtures.actor_for(tenant, "admin"),
      editor: SalesFixtures.actor_for(tenant, "editor"),
      viewer: SalesFixtures.actor_for(tenant, "viewer")
    }
  end

  describe "personal dashboards" do
    test "the first dashboard is created lazily, named in the user's language, once", %{editor: editor} do
      assert [first] = Dashboards.ensure(editor, "de")
      assert first.name == "Überblick"
      assert first.user_id == editor.user_id
      assert Dashboards.layout(first) == DashboardLayout.default()
      assert Dashboards.filters(first) == %{}
      assert [same] = Dashboards.ensure(editor, "de")
      assert same.id == first.id

      viewer = SalesFixtures.actor_for(TestTenants.a(), "viewer")
      assert [%{name: "Overview"}] = Dashboards.ensure(viewer, "en")
    end

    test "create from a preset, as a copy and blank; the copy keeps filters and layout", %{editor: editor} do
      [first] = Dashboards.ensure(editor, "de")

      assert {:ok, revenue} = Dashboards.create(editor, "Geld", {:preset, "revenue"})
      assert revenue.name == "Geld"
      assert %{width: "half", settings: %{"view" => "table"}} = DashboardLayout.get(Dashboards.layout(revenue), "apps")
      assert DashboardLayout.get(Dashboards.layout(revenue), "breakdown").hidden

      assert {:ok, downloads} = Dashboards.create(editor, nil, {:preset, "downloads"})
      assert downloads.name == "Downloads"
      assert Dashboards.filters(downloads) == %{"kind" => "app"}

      {:ok, first} = Dashboards.save_filters(editor, first, %{"period" => "7", "country" => "DE"})
      assert {:ok, copy} = Dashboards.create(editor, "", {:copy, first.id})
      assert copy.name == "Überblick (2)"
      assert Dashboards.filters(copy) == %{"period" => "7", "country" => "DE"}

      assert {:ok, blank} = Dashboards.create(editor, "Leer")
      assert Dashboards.layout(blank) == DashboardLayout.default()

      assert Enum.map(Dashboards.list(editor), & &1.name) == ["Überblick", "Geld", "Downloads", "Überblick (2)", "Leer"]
      assert Enum.map(Dashboards.list(editor), & &1.position) == [0, 1, 2, 3, 4]
    end

    test "names are required and at most 60 characters; unknown sources are refused", %{editor: editor} do
      assert {:error, %UserError{de: "Bitte einen Namen eingeben."}} = Dashboards.create(editor, "  ")

      assert {:error, %UserError{en: "The name may be at most 60 characters long."}} =
               Dashboards.create(editor, String.duplicate("x", 61))

      assert {:error, %UserError{en: "The dashboard was not found."}} =
               Dashboards.create(editor, "x", {:preset, "nope"})

      assert {:error, %UserError{}} = Dashboards.create(editor, "x", {:copy, Ecto.UUID.generate()})
      assert {:error, %UserError{}} = Dashboards.create(editor, "x", {:template, Ecto.UUID.generate()})
    end

    test "at most 20 dashboards per user", %{viewer: viewer} do
      for n <- 1..20, do: assert({:ok, _} = Dashboards.create(viewer, "D#{n}"))

      assert {:error, %UserError{en: "At most 20 dashboards are possible. Please delete one first."}} =
               Dashboards.create(viewer, "one more")
    end

    test "rename and delete; the last dashboard stays", %{editor: editor} do
      [first] = Dashboards.ensure(editor, "de")
      assert {:ok, %{name: "Mein Blick"}} = Dashboards.rename(editor, first.id, " Mein Blick ")
      assert {:error, %UserError{en: "The last dashboard cannot be deleted."}} = Dashboards.delete(editor, first.id)

      {:ok, second} = Dashboards.create(editor, "Zweites")
      assert :ok = Dashboards.delete(editor, first.id)
      assert [%{id: id}] = Dashboards.list(editor)
      assert id == second.id
    end

    test "stored filters keep only filter keys and string values; unchanged values are not written", %{editor: editor} do
      [dashboard] = Dashboards.ensure(editor, "de")

      {:ok, saved} =
        Dashboards.save_filters(editor, dashboard, %{
          "period" => "90",
          "kind" => "iap",
          "d" => "ignored",
          "evil" => "<script>",
          "apps" => ["not", "a", "string"],
          "country" => ""
        })

      assert Dashboards.filters(saved) == %{"period" => "90", "kind" => "iap"}
      assert {:ok, ^saved} = Dashboards.save_filters(editor, saved, %{"kind" => "iap", "period" => "90"})
      assert Dashboards.filters(%{filters_json: "not json"}) == %{}
    end

    test "layouts are normalised before they are stored", %{editor: editor} do
      [dashboard] = Dashboards.ensure(editor, "de")
      layout = [%{"id" => "apps", "width" => "half", "settings" => %{"view" => "table", "top" => "10"}}, %{"id" => "x"}]
      {:ok, saved} = Dashboards.save_layout(editor, dashboard, layout)

      stored = Dashboards.layout(saved)

      assert hd(stored) == %{
               id: "apps",
               width: "half",
               collapsed: false,
               hidden: false,
               settings: %{"view" => "table", "top" => 10}
             }

      assert length(stored) == length(DashboardLayout.blocks())
    end

    test "the dashboard used last is picked unless an id is given", %{editor: editor} do
      [first] = Dashboards.ensure(editor, "de")
      {:ok, second} = Dashboards.create(editor, "Zweites")
      assert Dashboards.pick(Dashboards.list(editor), nil).id == second.id

      {:ok, _} = Dashboards.touch(editor, first)
      assert Dashboards.pick(Dashboards.list(editor), nil).id == first.id
      assert Dashboards.pick(Dashboards.list(editor), second.id).id == second.id
      assert Dashboards.pick(Dashboards.list(editor), "unknown").id == first.id
      assert Dashboards.pick([], nil) == nil
    end
  end

  describe "team templates" do
    test "admins publish and delete templates (audited); everyone copies them", %{
      tenant: tenant,
      admin: admin,
      viewer: viewer
    } do
      [mine] = Dashboards.ensure(admin, "de")
      {:ok, mine} = Dashboards.save_filters(admin, mine, %{"kind" => "subscription"})

      assert {:ok, template} = Dashboards.publish_template(admin, mine.id, "Abo-Blick")
      assert template.user_id == nil
      assert [%{name: "Abo-Blick"}] = Dashboards.templates(viewer)

      assert {:ok, copy} = Dashboards.create(viewer, nil, {:template, template.id})
      assert copy.name == "Abo-Blick"
      assert copy.user_id == viewer.user_id
      assert Dashboards.filters(copy) == %{"kind" => "subscription"}
      # a template is not a personal dashboard of anybody
      refute Enum.any?(Dashboards.list(admin), &(&1.id == template.id))

      assert :ok = Dashboards.delete_template(admin, template.id)
      assert Dashboards.templates(viewer) == []

      events =
        ReviewRelay.Accounts.AuditLog
        |> Ash.Query.filter(entity_id == ^template.id)
        |> Ash.read!(Tenancy.system_opts(tenant.id))
        |> Enum.map(& &1.event)
        |> Enum.sort()

      assert events == ["sales.dashboard_template_deleted", "sales.dashboard_template_published"]
    end

    test "non-admins can neither publish nor delete templates", %{admin: admin, editor: editor} do
      [mine] = Dashboards.ensure(editor, "de")

      assert {:error, %UserError{en: "You are not allowed to do this."}} =
               Dashboards.publish_template(editor, mine.id, "x")

      [admin_dashboard] = Dashboards.ensure(admin, "de")
      {:ok, template} = Dashboards.publish_template(admin, admin_dashboard.id, "Team")
      assert {:error, %UserError{}} = Dashboards.delete_template(editor, template.id)

      # bypassing the module: the policies refuse it too
      assert {:error, %Ash.Error.Forbidden{}} =
               SalesDashboard
               |> Ash.Changeset.for_create(:create, %{user_id: nil, name: "Sneaky"})
               |> Ash.create(Tenancy.opts(editor))

      assert {:error, %Ash.Error.Forbidden{}} =
               template |> Ash.Changeset.for_update(:update, %{name: "Mine now"}) |> Ash.update(Tenancy.opts(editor))

      assert {:error, %Ash.Error.Forbidden{}} = Ash.destroy(template, Tenancy.opts(editor))
    end
  end

  describe "policies across users and tenants" do
    test "a user never reads, changes or deletes another user's dashboard", %{editor: editor, viewer: viewer} do
      [theirs] = Dashboards.ensure(editor, "de")

      refute Enum.any?(Ash.read!(SalesDashboard, Tenancy.opts(viewer)), &(&1.id == theirs.id))
      assert {:error, %UserError{}} = Dashboards.rename(viewer, theirs.id, "taken")
      assert {:error, %UserError{}} = Dashboards.delete(viewer, theirs.id)
      assert {:error, %UserError{}} = Dashboards.create(viewer, "copy", {:copy, theirs.id})

      assert {:error, %Ash.Error.Forbidden{}} =
               theirs |> Ash.Changeset.for_update(:update, %{name: "taken"}) |> Ash.update(Tenancy.opts(viewer))

      assert {:error, %Ash.Error.Forbidden{}} = Ash.destroy(theirs, Tenancy.opts(viewer))

      # and cannot create one in somebody else's name
      assert {:error, %Ash.Error.Forbidden{}} =
               SalesDashboard
               |> Ash.Changeset.for_create(:create, %{user_id: editor.user_id, name: "Planted"})
               |> Ash.create(Tenancy.opts(viewer))
    end

    test "another tenant sees neither dashboards nor templates", %{admin: admin} do
      [mine] = Dashboards.ensure(admin, "de")
      {:ok, _template} = Dashboards.publish_template(admin, mine.id, "Team A")

      other_admin = SalesFixtures.actor_for(TestTenants.b(), "admin")
      assert Dashboards.templates(other_admin) == []
      assert Dashboards.list(other_admin) == []

      # querying tenant A's schema with tenant B's actor returns nothing (or is refused)
      assert SalesFixtures.nothing_visible?(
               Ash.read(SalesDashboard, actor: other_admin, tenant: Tenancy.prefix(admin.tenant_id))
             )
    end
  end
end
