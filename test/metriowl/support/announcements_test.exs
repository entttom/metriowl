defmodule MetriOwl.Support.AnnouncementsTest do
  # Tasks 7.1, 7.2 (context), 7.3 (selection and receipts), 7.4 (counts): `MetriOwl.Support.Announcements`.
  use MetriOwl.DataCase, async: false

  import MetriOwl.ProductAnalyticsFixtures, only: [key_fixture: 2, swift_event: 2, ingest!: 2, swift_session_id: 0]
  import MetriOwl.SupportFixtures

  require Ash.Query

  alias MetriOwl.Accounts.AuditLog
  alias MetriOwl.Insights.SQL
  alias MetriOwl.Support.{Announcement, AnnouncementReceipt, Announcements, Storage}
  alias MetriOwl.{Tenancy, UserError}

  setup do
    tenant = TestTenants.a()
    on_exit(fn -> File.rm_rf(Storage.root(tenant.id)) end)

    %{
      tenant: tenant,
      app: app_fixture(tenant),
      admin: member_actor(tenant, "admin"),
      editor: member_actor(tenant, "editor"),
      viewer: member_actor(tenant, "viewer")
    }
  end

  defp params(extra \\ %{}), do: Map.merge(%{"title_en" => "Hello", "body_en" => "A *new* feature"}, extra)

  defp draft!(admin, app, extra \\ %{}, image \\ nil) do
    {:ok, announcement} = Announcements.create(admin, app.id, params(extra), image)
    announcement
  end

  defp events(tenant, event) do
    AuditLog |> Ash.Query.filter(event == ^event) |> Ash.read!(Tenancy.system_opts(tenant.id))
  end

  defp due_ctx(tenant, installation), do: %{tenant_id: tenant.id, installation: installation}

  describe "creating (7.1, 7.2)" do
    test "a new announcement is a draft with English and German text and reaches nobody", ctx do
      %{tenant: tenant, app: app, admin: admin} = ctx

      {:ok, announcement} =
        Announcements.create(
          admin,
          app.id,
          params(%{"title_de" => "Hallo", "body_de" => "Eine *neue* Funktion"})
        )

      assert announcement.status == "draft"
      assert announcement.translations["de"] == %{"title" => "Hallo", "body" => "Eine *neue* Funktion"}
      assert announcement.translations["en"]["title"] == "Hello"
      assert announcement.created_by_id == admin.user_id

      installation = installation_fixture(tenant, app)
      assert Announcements.next_due(due_ctx(tenant, installation)) == nil
      assert [%{entity_id: id}] = events(tenant, "support.announcement_created")
      assert id == announcement.id
    end

    test "English text is required, a language needs title and text together", ctx do
      assert {:error, %UserError{en: en}} =
               Announcements.create(ctx.admin, ctx.app.id, %{"title_de" => "a", "body_de" => "b"})

      assert en =~ "English"
      assert {:error, %UserError{}} = Announcements.create(ctx.admin, ctx.app.id, params(%{"title_de" => "Nur Titel"}))
      assert {:error, %UserError{}} = Announcements.create(ctx.admin, ctx.app.id, params(%{"title_en" => ""}))
      long = String.duplicate("x", 2001)
      assert {:error, %UserError{en: en}} = Announcements.create(ctx.admin, ctx.app.id, params(%{"body_en" => long}))
      assert en =~ "2000"
    end

    test "the API form with a translations map works for further languages" do
      tenant = TestTenants.a()
      app = app_fixture(tenant)
      admin = member_actor(tenant, "admin")

      assert {:ok, a} =
               Announcements.create(admin, app.id, %{
                 "translations" => %{
                   "en" => %{"title" => "Hi", "body" => "Text"},
                   "fr" => %{"title" => "Salut", "body" => "Texte"}
                 }
               })

      assert a.translations["fr"]["title"] == "Salut"

      assert {:error, _} =
               Announcements.create(admin, app.id, %{"translations" => %{"english" => %{"title" => "a", "body" => "b"}}})
    end

    test "the button takes https addresses and deep links only", ctx do
      ok = ["https://example.com/offer", "myapp://offers/42", "my-app+x://open"]

      for url <- ok do
        assert {:ok, a} =
                 Announcements.create(ctx.admin, ctx.app.id, params(%{"cta_label" => "Open", "cta_url" => url}))

        assert a.cta_url == url and a.cta_label == "Open"
      end

      bad = [
        "http://example.com",
        "javascript:alert(1)",
        "JavaScript://x%0Aalert(1)",
        "data://text/html,hi",
        "file:///etc/passwd",
        "https://",
        "example.com",
        "https://exa mple.com",
        "myapp://has space",
        "ftp://example.com/x"
      ]

      for url <- bad do
        assert {:error, %UserError{}} =
                 Announcements.create(ctx.admin, ctx.app.id, params(%{"cta_label" => "Open", "cta_url" => url})),
               "#{url} must be refused"
      end

      assert {:error, %UserError{}} =
               Announcements.create(ctx.admin, ctx.app.id, params(%{"cta_url" => "https://example.com"}))

      assert {:error, %UserError{}} = Announcements.create(ctx.admin, ctx.app.id, params(%{"cta_label" => "Open"}))
      assert {:ok, %{cta_url: nil}} = Announcements.create(ctx.admin, ctx.app.id, params())
    end

    test "the button label is translated, with the English one as the fallback", ctx do
      assert {:ok, a} =
               Announcements.create(
                 ctx.admin,
                 ctx.app.id,
                 params(%{
                   "title_de" => "Hallo",
                   "body_de" => "Neu",
                   "cta_label" => "Learn more",
                   "cta_label_de" => "Mehr erfahren",
                   "cta_url" => "https://example.com/news"
                 })
               )

      assert %{cta: %{label: "Mehr erfahren"}} = Announcements.state_json(a, "de")
      assert %{cta: %{label: "Learn more"}} = Announcements.state_json(a, "en")
      assert %{cta: %{label: "Learn more"}} = Announcements.state_json(a, "fr")

      assert {:error, %UserError{}} =
               Announcements.create(
                 ctx.admin,
                 ctx.app.id,
                 params(%{"title_de" => "Hallo", "body_de" => "Neu", "cta_label_de" => String.duplicate("x", 41)})
               )
    end

    test "the schedule and the audience are validated and stored", ctx do
      {:ok, a} =
        Announcements.create(
          ctx.admin,
          ctx.app.id,
          params(%{
            "starts_at" => "2030-01-01T09:00",
            "ends_at" => "2030-01-02T09:00:00Z",
            "platforms" => "ios, android",
            "max_version" => "2.3",
            "languages" => "de",
            "countries" => "AT",
            "flag" => "beta",
            "push" => "true"
          })
        )

      assert a.starts_at == ~U[2030-01-01 09:00:00.000000Z]
      assert a.ends_at == ~U[2030-01-02 09:00:00.000000Z]
      assert a.push

      assert a.targeting == %{
               "platforms" => ["ios", "android"],
               "max_version" => "2.3",
               "languages" => ["de"],
               "countries" => ["AT"],
               "flag" => "beta"
             }

      assert {:error, %UserError{}} =
               Announcements.create(
                 ctx.admin,
                 ctx.app.id,
                 params(%{"starts_at" => "2030-01-02T09:00", "ends_at" => "2030-01-01T09:00"})
               )

      assert {:error, %UserError{}} = Announcements.create(ctx.admin, ctx.app.id, params(%{"starts_at" => "tomorrow"}))
      assert {:error, %UserError{}} = Announcements.create(ctx.admin, ctx.app.id, params(%{"max_version" => "x"}))
    end

    test "only admins with access to the app write; members read", ctx do
      %{tenant: tenant, app: app} = ctx
      assert {:error, %UserError{}} = Announcements.create(ctx.editor, app.id, params())
      assert {:error, %UserError{}} = Announcements.create(ctx.viewer, app.id, params())

      other = app_fixture(tenant)

      announcement = draft!(ctx.admin, app)
      assert [%{id: id}] = Announcements.list(ctx.viewer, app.id)
      assert id == announcement.id
      assert {:ok, _} = Announcements.get(ctx.viewer, announcement.id)
      assert {:error, _} = Announcements.update(ctx.editor, announcement.id, params())
      assert {:error, _} = Announcements.publish(ctx.editor, announcement.id)
      assert {:error, _} = Announcements.delete(ctx.viewer, announcement.id)

      # a member without access to the app sees nothing of it
      assert Announcements.list(restricted_actor(tenant, "viewer", [other]), app.id) == []
      assert {:error, _} = Announcements.get(restricted_actor(tenant, "viewer", [other]), announcement.id)
    end

    test "two tenants never see or change each other's announcements", ctx do
      b = TestTenants.b()
      app_b = app_fixture(b)
      admin_b = member_actor(b, "admin")
      announcement_b = draft!(admin_b, app_b)
      announcement_a = draft!(ctx.admin, ctx.app)

      assert {:error, _} = Announcements.get(ctx.admin, announcement_b.id)
      assert {:error, _} = Announcements.publish(ctx.admin, announcement_b.id)
      assert {:error, _} = Announcements.delete(admin_b, announcement_a.id)
      assert Announcements.list(ctx.admin, app_b.id) == []
      assert {:error, %UserError{}} = Announcements.create(ctx.admin, app_b.id, params())

      assert {:ok, [_]} =
               Ash.read(Announcement, actor: ctx.admin, tenant: Tenancy.prefix(ctx.tenant.id))
               |> then(fn {:ok, rows} -> {:ok, Enum.filter(rows, &(&1.app_id == ctx.app.id))} end)

      assert {:ok, []} = Ash.read(Announcement, actor: ctx.admin, tenant: Tenancy.prefix(b.id))
    end
  end

  describe "life cycle and audit (7.2)" do
    test "draft -> published -> paused -> published -> ended, each audited with the id and no texts", ctx do
      %{tenant: tenant, app: app, admin: admin} = ctx
      a = draft!(admin, app, %{"title_en" => "Secret title"})

      assert {:ok, %{status: "published", published_at: %DateTime{} = first}} = Announcements.publish(admin, a.id)
      assert {:ok, %{status: "paused"}} = Announcements.pause(admin, a.id)
      assert {:ok, %{status: "published", published_at: again}} = Announcements.publish(admin, a.id)
      assert first == again
      assert {:ok, %{status: "ended"}} = Announcements.finish(admin, a.id)

      for event <- ~w(created published paused ended) do
        entries = events(tenant, "support.announcement_#{event}")
        assert Enum.any?(entries, &(&1.entity_id == a.id)), "missing #{event}"
        refute Enum.any?(entries, &String.contains?(to_string(&1.detail), "Secret title"))
      end

      assert length(events(tenant, "support.announcement_published")) == 2
    end

    test "impossible transitions and edits of ended announcements are refused", ctx do
      a = draft!(ctx.admin, ctx.app)
      assert {:error, %UserError{}} = Announcements.pause(ctx.admin, a.id)
      assert {:error, %UserError{}} = Announcements.finish(ctx.admin, a.id)
      {:ok, _} = Announcements.publish(ctx.admin, a.id)
      assert {:error, %UserError{}} = Announcements.publish(ctx.admin, a.id)
      {:ok, _} = Announcements.finish(ctx.admin, a.id)
      assert {:error, %UserError{}} = Announcements.publish(ctx.admin, a.id)
      assert {:error, %UserError{}} = Announcements.update(ctx.admin, a.id, params())
    end

    test "update changes the texts, audited", ctx do
      a = draft!(ctx.admin, ctx.app)

      assert {:ok, updated} =
               Announcements.update(ctx.admin, a.id, params(%{"title_en" => "Changed", "push" => "true"}))

      assert updated.translations["en"]["title"] == "Changed" and updated.push
      assert [_] = events(ctx.tenant, "support.announcement_updated")
    end

    test "delete removes the announcement, its receipts and its image file, audited", ctx do
      %{tenant: tenant, app: app, admin: admin} = ctx
      {:ok, a} = Announcements.create(admin, app.id, params(), %{data: jpeg_fixture()})
      assert "support/" <> _ = a.image_path
      assert {:ok, abs} = Storage.resolve(tenant.id, a.image_path)
      assert File.exists?(abs)

      installation = installation_fixture(tenant, app)
      receipt_fixture(tenant, a, installation)

      assert :ok = Announcements.delete(admin, a.id)
      refute File.exists?(abs)
      assert {:error, _} = Announcements.get(admin, a.id)
      assert [] = Ash.read!(AnnouncementReceipt, Tenancy.system_opts(tenant.id))
      assert [%{entity_id: id}] = events(tenant, "support.announcement_deleted")
      assert id == a.id
    end

    test "an image is cleaned of metadata, replaced and removed", ctx do
      %{tenant: tenant, app: app, admin: admin} = ctx
      {:ok, a} = Announcements.create(admin, app.id, params(), %{data: jpeg_fixture()})
      {:ok, data} = Storage.read(tenant.id, a.image_path)
      refute data =~ "secret"
      assert String.starts_with?(a.image_path, "support/#{app.id}/announcements/")

      {:ok, replaced} = Announcements.update(admin, a.id, params(), %{data: png_fixture()})
      assert replaced.image_path != a.image_path and String.ends_with?(replaced.image_path, ".png")
      assert :error = Storage.read(tenant.id, a.image_path)
      assert {:ok, _} = Storage.read(tenant.id, replaced.image_path)

      {:ok, removed} = Announcements.update(admin, a.id, params(%{"remove_image" => "true"}))
      assert removed.image_path == nil

      assert {:error, %UserError{}} = Announcements.create(admin, app.id, params(), %{data: "not an image"})

      assert {:error, %UserError{}} =
               Announcements.create(admin, app.id, params(), %{data: String.duplicate("x", 8_000_001)})
    end
  end

  describe "who gets an announcement (7.3)" do
    setup %{tenant: tenant, app: app} do
      %{installation: installation_fixture(tenant, app, %{platform: "ios", locale: "de-AT"})}
    end

    test "draft, paused, ended and other apps' announcements are not due", ctx do
      %{tenant: tenant, app: app, installation: installation} = ctx
      announcement_fixture(tenant, app, %{status: "draft"})
      announcement_fixture(tenant, app, %{status: "paused"})
      announcement_fixture(tenant, app, %{status: "ended"})
      announcement_fixture(tenant, app_fixture(tenant), %{status: "published"})
      assert Announcements.next_due(due_ctx(tenant, installation)) == nil

      live = announcement_fixture(tenant, app)
      assert %{id: id} = Announcements.next_due(due_ctx(tenant, installation))
      assert id == live.id
    end

    test "a scheduled start and end gate the delivery by the clock", ctx do
      %{tenant: tenant, app: app, installation: installation} = ctx
      now = ~U[2030-06-01 12:00:00.000000Z]
      future = announcement_fixture(tenant, app, %{starts_at: DateTime.add(now, 3600)})
      assert Announcements.next_due(due_ctx(tenant, installation), now: now) == nil
      assert %{id: id} = Announcements.next_due(due_ctx(tenant, installation), now: DateTime.add(now, 3601))
      assert id == future.id

      ended =
        announcement_fixture(tenant, app, %{ends_at: DateTime.add(now, 100), published_at: DateTime.add(now, -9999)})

      assert %{id: ^id} = Announcements.next_due(due_ctx(tenant, installation), now: DateTime.add(now, 3601))
      _ = ended
      assert Announcements.next_due(due_ctx(tenant, installation), now: DateTime.add(now, 100)) == nil
    end

    test "the oldest publication comes first, the next one after the first was shown", ctx do
      %{tenant: tenant, app: app, installation: installation} = ctx
      now = DateTime.utc_now()
      second = announcement_fixture(tenant, app, %{published_at: DateTime.add(now, -100)})
      first = announcement_fixture(tenant, app, %{published_at: DateTime.add(now, -500)})

      assert %{id: id} = Announcements.next_due(due_ctx(tenant, installation))
      assert id == first.id
      assert {:ok, true} = Announcements.receipt(tenant.id, installation, first.id, "shown")
      assert %{id: id} = Announcements.next_due(due_ctx(tenant, installation))
      assert id == second.id
      assert {:ok, true} = Announcements.receipt(tenant.id, installation, second.id, "shown")
      assert Announcements.next_due(due_ctx(tenant, installation)) == nil
    end

    test "other installations still get what one has seen", ctx do
      %{tenant: tenant, app: app, installation: installation} = ctx
      other = installation_fixture(tenant, app)
      a = announcement_fixture(tenant, app)
      {:ok, true} = Announcements.receipt(tenant.id, installation, a.id, "shown")
      assert Announcements.next_due(due_ctx(tenant, installation)) == nil
      assert %{id: id} = Announcements.next_due(due_ctx(tenant, other))
      assert id == a.id
    end

    test "a blocked installation gets announcements like everybody else", ctx do
      %{tenant: tenant, app: app} = ctx
      blocked = installation_fixture(tenant, app, %{blocked_at: DateTime.utc_now()})
      a = announcement_fixture(tenant, app)
      assert %{id: id} = Announcements.next_due(due_ctx(tenant, blocked))
      assert id == a.id
    end

    test "language: the device language, English as the fallback", ctx do
      a =
        announcement_fixture(ctx.tenant, ctx.app, %{
          translations: %{
            "en" => %{"title" => "Hello", "body" => "Body"},
            "de" => %{"title" => "Hallo", "body" => "Text"}
          }
        })

      assert %{title: "Hallo", body: "Text", language: "de"} = Announcements.state_json(a, "de")
      assert %{title: "Hello", language: "en"} = Announcements.state_json(a, "fr")
      assert %{title: "Hello"} = Announcements.state_json(a, "en")

      assert Announcements.language("fr-FR,fr;q=0.9", ctx.installation) == "fr"
      assert Announcements.language("de-AT", ctx.installation) == "de"
      assert Announcements.language(nil, ctx.installation) == "de"
      assert Announcements.language(nil, %{locale: ""}) == "en"
      assert Announcements.language("*", nil) == "en"
    end

    test "state_json has the button, the image path and no draft fields", ctx do
      a =
        announcement_fixture(ctx.tenant, ctx.app, %{
          cta_label: "Open",
          cta_url: "myapp://x",
          image_path: "support/a/announcements/x.png"
        })

      json = Announcements.state_json(a, "en")
      assert json.cta == %{label: "Open", url: "myapp://x"}
      assert json.image_path == "/api/v0/support/announcements/#{a.id}/image"
      assert Map.keys(json) |> Enum.sort() == ~w(body cta id image_path language published_at title)a |> Enum.sort()
      assert %{cta: nil, image_path: nil} = Announcements.state_json(announcement_fixture(ctx.tenant, ctx.app), "en")
    end
  end

  describe "audience from the usage analytics (7.3)" do
    setup %{tenant: tenant, app: app} do
      key = key_fixture(tenant, app)
      id = "target-install-1"

      %{
        key: key,
        id: id,
        installation: installation_fixture(tenant, app, %{installation_id: id, platform: "ios", locale: "en"})
      }
    end

    defp report(key, id, opts) do
      session = swift_session_id()
      props = Map.merge(%{"installation_id" => id}, Keyword.get(opts, :props, %{}))

      ingest!(key, [
        swift_event(Keyword.get(opts, :name, "app_started"), Keyword.merge(opts, session_id: session, props: props))
      ])

      session
    end

    test "an old version stays out, a matching one is in", ctx do
      %{tenant: tenant, app: app, installation: installation} = ctx
      report(ctx.key, ctx.id, version: "2.4.0")
      a = announcement_fixture(tenant, app, %{targeting: %{"max_version" => "2.3"}})
      assert Announcements.next_due(due_ctx(tenant, installation)) == nil

      b = announcement_fixture(tenant, app, %{targeting: %{"min_version" => "2.4", "platforms" => ["ios"]}})
      assert %{id: id} = Announcements.next_due(due_ctx(tenant, installation))
      assert id == b.id
      _ = a
    end

    test "version 2.3.1 is inside 'up to 2.3'", ctx do
      %{tenant: tenant, app: app, installation: installation} = ctx
      report(ctx.key, ctx.id, version: "2.3.1")
      a = announcement_fixture(tenant, app, %{targeting: %{"max_version" => "2.3"}})
      assert %{id: id} = Announcements.next_due(due_ctx(tenant, installation))
      assert id == a.id
    end

    test "no usage data: restrictions by version, country or flag keep the announcement away, unrestricted ones show",
         ctx do
      %{tenant: tenant, app: app, installation: installation} = ctx
      announcement_fixture(tenant, app, %{targeting: %{"min_version" => "1.0"}})
      announcement_fixture(tenant, app, %{targeting: %{"countries" => ["AT"]}})
      announcement_fixture(tenant, app, %{targeting: %{"flag" => "beta"}})
      assert Announcements.next_due(due_ctx(tenant, installation)) == nil
      open = announcement_fixture(tenant, app, %{targeting: %{"languages" => ["en"]}})
      assert %{id: id} = Announcements.next_due(due_ctx(tenant, installation))
      assert id == open.id
    end

    test "the feature flag and the country come from the usage analytics", ctx do
      %{tenant: tenant, app: app, installation: installation} = ctx
      session = report(ctx.key, ctx.id, name: "feature_state", props: %{"beta" => 1, "classic" => 0})

      SQL.run(tenant.id, fn ->
        MetriOwl.Repo.query!("UPDATE pa_sessions SET country_code = 'AT' WHERE session_id = $1", [session])
      end)

      announcement_fixture(tenant, app, %{targeting: %{"flag" => "classic"}})
      announcement_fixture(tenant, app, %{targeting: %{"countries" => ["DE"]}})
      assert Announcements.next_due(due_ctx(tenant, installation)) == nil

      both = announcement_fixture(tenant, app, %{targeting: %{"flag" => "beta", "countries" => ["AT", "DE"]}})
      assert %{id: id} = Announcements.next_due(due_ctx(tenant, installation))
      assert id == both.id
    end

    test "the language of the device (Accept-Language) can restrict as well", ctx do
      %{tenant: tenant, app: app, installation: installation} = ctx
      a = announcement_fixture(tenant, app, %{targeting: %{"languages" => ["fr"]}})
      assert Announcements.next_due(due_ctx(tenant, installation)) == nil
      assert %{id: id} = Announcements.next_due(due_ctx(tenant, installation), language: "fr-CH")
      assert id == a.id
    end
  end

  describe "receipts and counts (7.3, 7.4)" do
    setup %{tenant: tenant, app: app} do
      %{installation: installation_fixture(tenant, app), announcement: announcement_fixture(tenant, app)}
    end

    test "every kind is recorded once, a repeat changes nothing and counts nothing", ctx do
      %{tenant: tenant, installation: installation, announcement: a, viewer: viewer, app: app} = ctx
      assert {:ok, true} = Announcements.receipt(tenant.id, installation, a.id, "shown")
      assert {:ok, false} = Announcements.receipt(tenant.id, installation, a.id, "shown")
      assert {:ok, true} = Announcements.receipt(tenant.id, installation, a.id, "clicked")
      assert {:ok, false} = Announcements.receipt(tenant.id, installation, a.id, "clicked")
      assert {:ok, false} = Announcements.receipt(tenant.id, installation, a.id, "clicked")
      assert {:ok, true} = Announcements.receipt(tenant.id, installation, a.id, "dismissed")
      assert {:ok, false} = Announcements.receipt(tenant.id, installation, a.id, "dismissed")

      assert [%{shown_count: 1, dismissed_count: 1, clicked_count: 1}] = Announcements.list(viewer, app.id)
      assert [_] = Ash.read!(AnnouncementReceipt, Tenancy.system_opts(tenant.id))
    end

    test "the first report of a kind keeps its time", ctx do
      %{tenant: tenant, installation: installation, announcement: a} = ctx
      {:ok, true} = Announcements.receipt(tenant.id, installation, a.id, "clicked")
      [first] = Ash.read!(AnnouncementReceipt, Tenancy.system_opts(tenant.id))
      Process.sleep(5)
      {:ok, false} = Announcements.receipt(tenant.id, installation, a.id, "clicked")
      [second] = Ash.read!(AnnouncementReceipt, Tenancy.system_opts(tenant.id))
      assert first.clicked_at == second.clicked_at
    end

    test "clicking or closing also counts as shown and stops the delivery", ctx do
      %{tenant: tenant, installation: installation, announcement: a} = ctx
      assert {:ok, true} = Announcements.receipt(tenant.id, installation, a.id, "dismissed")
      assert Announcements.next_due(due_ctx(tenant, installation)) == nil
      assert {:ok, false} = Announcements.receipt(tenant.id, installation, a.id, "shown")

      assert [%{shown_at: %DateTime{}, dismissed_at: %DateTime{}}] =
               Ash.read!(AnnouncementReceipt, Tenancy.system_opts(tenant.id))
    end

    test "counts add up over installations; each counts once per kind", ctx do
      %{tenant: tenant, app: app, installation: one, announcement: a, viewer: viewer} = ctx
      two = installation_fixture(tenant, app)
      three = installation_fixture(tenant, app)

      for {inst, kinds} <- [{one, ~w(shown shown clicked)}, {two, ~w(shown dismissed dismissed)}, {three, []}],
          kind <- kinds,
          do: Announcements.receipt(tenant.id, inst, a.id, kind)

      assert [%{shown_count: 2, dismissed_count: 1, clicked_count: 1}] = Announcements.list(viewer, app.id)
    end

    test "unknown kinds, drafts, unknown ids and other apps' announcements are refused", ctx do
      %{tenant: tenant, app: app, installation: installation, announcement: a} = ctx
      assert {:error, :invalid_receipt} = Announcements.receipt(tenant.id, installation, a.id, "seen")
      assert {:error, :invalid_receipt} = Announcements.receipt(tenant.id, installation, a.id, nil)
      assert {:error, :not_found} = Announcements.receipt(tenant.id, installation, Ash.UUID.generate(), "shown")
      assert {:error, :not_found} = Announcements.receipt(tenant.id, installation, nil, "shown")

      draft = announcement_fixture(tenant, app, %{status: "draft"})
      assert {:error, :not_found} = Announcements.receipt(tenant.id, installation, draft.id, "shown")

      other = announcement_fixture(tenant, app_fixture(tenant))
      assert {:error, :not_found} = Announcements.receipt(tenant.id, installation, other.id, "shown")

      # a paused one still accepts a receipt (it may be on screen right now)
      paused = announcement_fixture(tenant, app, %{status: "paused"})
      assert {:ok, true} = Announcements.receipt(tenant.id, installation, paused.id, "shown")
    end

    test "a parallel double report counts once", ctx do
      %{tenant: tenant, installation: installation, announcement: a, viewer: viewer, app: app} = ctx

      results =
        1..8
        |> Task.async_stream(fn _ -> Announcements.receipt(tenant.id, installation, a.id, "clicked") end,
          ordered: false
        )
        |> Enum.map(fn {:ok, r} -> r end)

      assert Enum.all?(results, &match?({:ok, _}, &1))
      assert [%{clicked_count: 1}] = Announcements.list(viewer, app.id)
    end
  end
end
