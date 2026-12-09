defmodule MetriOwl.Support.PrivacyTest do
  # Task 2.2: the usage-data deletion (`ProductAnalytics.Privacy`) also deletes the support data of the installation
  # or app, in one step: rows, attachment files, feedback hub entries.
  use MetriOwl.DataCase, async: false

  import MetriOwl.ProductAnalyticsFixtures, only: [admin_actor: 1, key_fixture: 2, swift_event: 2, ingest!: 2]
  import MetriOwl.SupportFixtures

  alias MetriOwl.Insights.SQL
  alias MetriOwl.Intelligence.FeedbackHub
  alias MetriOwl.ProductAnalytics.Privacy, as: UsagePrivacy
  alias MetriOwl.Support.{Attachment, Conversation, Message, Privacy, Storage, SupportInstallation, SupportSetting}
  alias MetriOwl.Tenancy

  setup do
    tenant = TestTenants.a()
    on_exit(fn -> File.rm_rf(Storage.root(tenant.id)) end)
    %{tenant: tenant, app: app_fixture(tenant), admin: admin_actor(tenant), opts: Tenancy.system_opts(tenant.id)}
  end

  defp count(tenant, table),
    do: SQL.run(tenant.id, fn -> MetriOwl.Repo.query!("SELECT COUNT(*) FROM #{table}") |> SQL.scalar() end)

  # An installation with a conversation, two messages, an attachment with a real file and a feedback hub entry.
  defp populate(tenant, app, installation_id) do
    inst = installation_fixture(tenant, app, %{installation_id: installation_id})
    {:ok, source} = FeedbackHub.ensure_system_source(tenant.id, app.id, "in_app")

    {:ok, feedback_id} =
      FeedbackHub.add_system_feedback(tenant.id, source, %{external_id: "conv-#{installation_id}", body: "Hilfe"})

    conversation = conversation_fixture(tenant, app, inst, %{feedback_item_id: feedback_id})
    message = message_fixture(tenant, conversation)
    message_fixture(tenant, conversation, %{author_kind: "team"})

    relative = "support/#{app.id}/#{Ash.UUID.generate()}.jpg"
    {:ok, absolute} = Storage.resolve(tenant.id, relative)
    File.mkdir_p!(Path.dirname(absolute))
    File.write!(absolute, "jpeg-bytes")
    attachment_fixture(tenant, message, %{path: relative})

    %{installation: inst, conversation: conversation, file: absolute, feedback_id: feedback_id}
  end

  describe "Support.Privacy" do
    test "erase_installation deletes everything of one installation and keeps the others", %{tenant: t, app: app} do
      gone = populate(t, app, "install-gone-01")
      keep = populate(t, app, "install-keep-01")

      assert %{installations: 1, conversations: 1, messages: 2, attachments: 1, feedback_items: 1} =
               Privacy.erase_installation(t.id, app.id, "  INSTALL-GONE-01 ")

      assert count(t, "support_installations") == 1
      assert count(t, "support_conversations") == 1
      assert count(t, "support_messages") == 2
      assert count(t, "support_attachments") == 1
      refute File.exists?(gone.file)
      assert File.exists?(keep.file)

      ids = Enum.map(FeedbackHub.inbox(t.id), & &1.id)
      refute gone.feedback_id in ids
      assert keep.feedback_id in ids

      assert [%{id: id}] = Ash.read!(SupportInstallation, Tenancy.system_opts(t.id))
      assert id == keep.installation.id
    end

    test "erase_app deletes every installation of the app, other apps and the settings stay", %{tenant: t, app: app} do
      other = app_fixture(t)
      a1 = populate(t, app, "install-aaaa-01")
      a2 = populate(t, app, "install-aaaa-02")
      b1 = populate(t, other, "install-bbbb-01")
      setting_fixture(t, app, %{expected_response: "hours"})

      assert %{installations: 2, conversations: 2, messages: 4, attachments: 2, feedback_items: 2} =
               Privacy.erase_app(t.id, app.id)

      refute File.exists?(a1.file) or File.exists?(a2.file)
      assert File.exists?(b1.file)
      assert count(t, "support_installations") == 1
      assert count(t, "support_conversations") == 1
      assert [%{expected_response: "hours"}] = Ash.read!(SupportSetting, Tenancy.system_opts(t.id))
    end

    test "erase_installation also deletes the push token and the announcement receipts, and nothing of the others", %{
      tenant: t,
      app: app
    } do
      gone = populate(t, app, "install-gone-02")
      keep = populate(t, app, "install-keep-04")
      announcement = announcement_fixture(t, app)

      for %{installation: inst} <- [gone, keep] do
        push_token_fixture(t, inst)
        receipt_fixture(t, announcement, inst)
      end

      assert %{installations: 1, push_tokens: 1, announcement_receipts: 1} =
               Privacy.erase_installation(t.id, app.id, "install-gone-02")

      assert count(t, "support_push_tokens") == 1
      assert count(t, "support_announcement_receipts") == 1
      assert [%{installation_ref: ref}] = Ash.read!(MetriOwl.Support.PushToken, Tenancy.system_opts(t.id))
      assert ref == keep.installation.id
      # the announcement is the team's content, not the user's
      assert count(t, "support_announcements") == 1
    end

    test "erasing the usage data of an installation leaves no support data, files or push tokens", %{
      tenant: t,
      app: app,
      admin: admin
    } do
      key = key_fixture(t, app)
      id = "install-usage-01"
      ingest!(key, [swift_event("app_started", props: %{"installation_id" => id})])
      data = populate(t, app, id)
      push_token_fixture(t, data.installation)
      receipt_fixture(t, announcement_fixture(t, app), data.installation)

      assert File.exists?(data.file)
      UsagePrivacy.erase_installation(admin, app.id, id)

      for table <- ~w(support_installations support_conversations support_messages support_attachments
                      support_push_tokens support_announcement_receipts) do
        assert count(t, table) == 0, "#{table} still has rows"
      end

      refute File.exists?(data.file)
    end

    test "erase_app deletes the push tokens of the app only", %{tenant: t, app: app} do
      other = app_fixture(t)
      mine = populate(t, app, "install-aaaa-03")
      theirs = populate(t, other, "install-bbbb-02")
      push_token_fixture(t, mine.installation)
      push_token_fixture(t, theirs.installation)

      assert %{push_tokens: 1} = Privacy.erase_app(t.id, app.id)
      assert [%{app_id: app_id}] = Ash.read!(MetriOwl.Support.PushToken, Tenancy.system_opts(t.id))
      assert app_id == other.id
    end

    test "destroying an app removes announcements with their images, and the push data", %{tenant: t, app: app} do
      admin = member_actor(t, "admin")

      {:ok, a} =
        MetriOwl.Support.Announcements.create(admin, app.id, %{"title_en" => "T", "body_en" => "B"}, %{
          data: jpeg_fixture()
        })

      {:ok, path} = Storage.resolve(t.id, a.image_path)
      assert File.exists?(path)
      push_token_fixture(t, installation_fixture(t, app))
      push_credential_fixture(t, app, "apns")

      app |> Ash.Changeset.for_destroy(:destroy, %{}, Tenancy.system_opts(t.id)) |> Ash.destroy!()

      refute File.exists?(path)

      for table <- ~w(support_announcements support_push_tokens support_push_credentials support_installations),
          do: assert(count(t, table) == 0, table)
    end

    test "invalid ids and unknown installations delete nothing", %{tenant: t, app: app} do
      populate(t, app, "install-keep-02")

      empty = %{
        installations: 0,
        conversations: 0,
        messages: 0,
        attachments: 0,
        push_tokens: 0,
        announcement_receipts: 0,
        feedback_items: 0
      }

      for id <- ["x", "a b c d e f g h", "", nil, "install-other-1"] do
        assert Privacy.erase_installation(t.id, app.id, id) == empty
      end

      assert Privacy.erase_app(t.id, Ash.UUID.generate()) == empty
      assert count(t, "support_installations") == 1
    end

    test "another tenant's call deletes nothing of this tenant", %{tenant: t, app: app} do
      populate(t, app, "install-keep-03")
      b = TestTenants.b()
      Privacy.erase_installation(b.id, app.id, "install-keep-03")
      Privacy.erase_app(b.id, app.id)
      assert count(t, "support_installations") == 1
      assert count(t, "support_messages") == 2
    end

    test "attachment paths that leave the support directory are never deleted", %{tenant: t, app: app} do
      inst = installation_fixture(t, app, %{installation_id: "install-path-01"})
      message = message_fixture(t, conversation_fixture(t, app, inst))

      outside = Path.join(MetriOwl.Env.tenant_files_dir(t.id), "handoff/precious.txt")
      File.mkdir_p!(Path.dirname(outside))
      File.write!(outside, "do not delete")
      on_exit(fn -> File.rm(outside) end)

      for path <- ["support/../handoff/precious.txt", "../tenant-files/handoff/precious.txt", outside] do
        attachment_fixture(t, message, %{path: path})
      end

      assert %{attachments: 3} = Privacy.erase_installation(t.id, app.id, "install-path-01")
      assert File.exists?(outside)
    end

    test "Storage.resolve only accepts paths below the tenant's support directory", %{tenant: t} do
      root = Storage.root(t.id)
      assert {:ok, path} = Storage.resolve(t.id, "support/app/file.png")
      assert path == Path.join(root, "app/file.png")

      for bad <- [
            "",
            "support",
            "support/",
            "support/../x",
            "support/a/../../x",
            "/etc/passwd",
            "handoff/x",
            "support/a\0b"
          ] do
        assert Storage.resolve(t.id, bad) == :error, inspect(bad)
      end

      assert Storage.resolve(t.id, nil) == :error
    end
  end

  describe "ProductAnalytics.Privacy calls the hook" do
    test "erase_installation removes usage and support data together, audited with counts", ctx do
      %{tenant: t, app: app, admin: admin} = ctx
      key = key_fixture(t, app)
      ingest!(key, [swift_event("app_started", props: %{"installation_id" => "install-both-01"})])
      ingest!(key, [swift_event("app_started", props: %{"installation_id" => "install-both-02"})])
      gone = populate(t, app, "install-both-01")
      keep = populate(t, app, "install-both-02")

      assert {:ok, %{events: 1, installations: 1, support: support}} =
               UsagePrivacy.erase_installation(admin, app.id, "install-both-01")

      assert %{installations: 1, conversations: 1, messages: 2, attachments: 1, feedback_items: 1} = support
      refute File.exists?(gone.file)
      assert File.exists?(keep.file)
      assert count(t, "pa_installations") == 1
      assert count(t, "support_installations") == 1

      [detail] =
        SQL.run(t.id, fn ->
          MetriOwl.Repo.query!(
            "SELECT detail FROM audit_logs WHERE event = 'product_analytics.installation_erased' ORDER BY created_at DESC LIMIT 1"
          )
          |> SQL.rows()
          |> Enum.map(& &1["detail"])
        end)

      assert detail =~ "conversations"
      # the audit entry never carries message texts or the installation id
      refute detail =~ "Message "
      refute detail =~ "install-both-01"
    end

    test "erase_app removes the support data of the app too", ctx do
      %{tenant: t, app: app, admin: admin} = ctx
      populate(t, app, "install-both-03")
      assert {:ok, _rows} = UsagePrivacy.erase_app(admin, app.id)
      assert count(t, "support_installations") == 0
      assert count(t, "support_conversations") == 0
      assert count(t, "support_attachments") == 0
    end

    test "without the admin check nothing is deleted", ctx do
      %{tenant: t, app: app} = ctx
      populate(t, app, "install-both-04")
      editor = actor(t, user_fixture(t, %{role: "editor"}))
      assert {:error, _} = UsagePrivacy.erase_installation(editor, app.id, "install-both-04")
      assert {:error, _} = UsagePrivacy.erase_app(editor, app.id)
      assert count(t, "support_installations") == 1

      b_admin = admin_actor(TestTenants.b())
      assert {:error, _} = UsagePrivacy.erase_app(b_admin, app.id)
      assert count(t, "support_installations") == 1
    end
  end

  test "deleting rows through Ash cascades like the SQL does", %{tenant: t, app: app, opts: opts} do
    populate(t, app, "install-ash-0001")
    [inst] = Ash.read!(SupportInstallation, opts)
    Ash.destroy!(inst, opts)
    assert [] = Ash.read!(Conversation, opts)
    assert [] = Ash.read!(Message, opts)
    assert [] = Ash.read!(Attachment, opts)
  end
end
