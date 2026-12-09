defmodule MetriOwl.Support.RetentionTest do
  # Task 3.5: retention in the maintenance job (fixed timestamps, never the calendar), orphaned files, app deletion.
  use MetriOwl.DataCase, async: false

  import MetriOwl.SupportFixtures

  alias MetriOwl.Insights.SQL
  alias MetriOwl.Intelligence.FeedbackHub
  alias MetriOwl.Support.{Attachment, Conversation, Retention, Storage, SupportInstallation}
  alias MetriOwl.Tenancy

  @now ~U[2026-12-08 12:00:00.000000Z]

  setup do
    tenant = TestTenants.a()
    on_exit(fn -> File.rm_rf(Storage.root(tenant.id)) end)
    %{tenant: tenant, app: app_fixture(tenant), opts: Tenancy.system_opts(tenant.id)}
  end

  defp days_ago(days), do: DateTime.add(@now, -days * 86_400, :second)

  defp count(tenant, table),
    do: SQL.run(tenant.id, fn -> MetriOwl.Repo.query!("SELECT COUNT(*) FROM #{table}") |> SQL.scalar() end)

  # A conversation whose last message is `age_days` old, with an attachment file and a feedback hub entry.
  defp conversation_with_file(tenant, app, age_days, installation_attrs \\ %{}) do
    inst = installation_fixture(tenant, app, Map.merge(%{last_seen_at: days_ago(age_days)}, installation_attrs))
    {:ok, source} = FeedbackHub.ensure_system_source(tenant.id, app.id, "in_app")

    {:ok, feedback_id} =
      FeedbackHub.add_system_feedback(tenant.id, source, %{external_id: "conv-#{Ash.UUID.generate()}", body: "Hilfe"})

    conversation =
      conversation_fixture(tenant, app, inst, %{
        feedback_item_id: feedback_id,
        last_message_at: days_ago(age_days)
      })

    message = message_fixture(tenant, conversation, %{created_at: days_ago(age_days)})
    relative = "support/#{app.id}/#{Ash.UUID.generate()}.jpg"
    {:ok, absolute} = Storage.resolve(tenant.id, relative)
    File.mkdir_p!(Path.dirname(absolute))
    File.write!(absolute, "jpeg")
    attachment_fixture(tenant, message, %{path: relative})
    %{installation: inst, conversation: conversation, file: absolute, feedback_id: feedback_id}
  end

  test "the default retention is 365 days", %{tenant: t} do
    assert Retention.retention_days(t.id) == 365
  end

  test "conversations older than the period go with messages, attachments, files and feedback entries", ctx do
    %{tenant: t, app: app, opts: opts} = ctx
    old = conversation_with_file(t, app, 366)
    fresh = conversation_with_file(t, app, 364)

    assert %{conversations: 1} = Retention.run(t.id, now: @now)

    assert [%{id: kept}] = Ash.read!(Conversation, opts)
    assert kept == fresh.conversation.id
    assert count(t, "support_messages") == 1
    assert count(t, "support_attachments") == 1
    refute File.exists?(old.file)
    assert File.exists?(fresh.file)

    ids =
      SQL.run(t.id, fn ->
        MetriOwl.Repo.query!("SELECT id FROM feedback_items") |> SQL.rows() |> Enum.map(& &1["id"])
      end)

    refute old.feedback_id in ids
    assert fresh.feedback_id in ids
  end

  test "the period is a workspace setting", %{tenant: t, app: app} do
    setting_fixture(t, nil, %{retention_days: 30})
    assert Retention.retention_days(t.id) == 30

    old = conversation_with_file(t, app, 31)
    fresh = conversation_with_file(t, app, 29)
    assert %{conversations: 1} = Retention.run(t.id, now: @now)
    refute File.exists?(old.file)
    assert File.exists?(fresh.file)
  end

  test "resolved and inactive conversations expire alike, the last message counts", %{tenant: t, app: app} do
    inst = installation_fixture(t, app, %{last_seen_at: @now})
    resolved = conversation_fixture(t, app, inst, %{status: "resolved", last_message_at: days_ago(400)})
    open = conversation_fixture(t, app, inst, %{status: "open", last_message_at: days_ago(400)})
    active = conversation_fixture(t, app, inst, %{status: "open", last_message_at: days_ago(400)})
    # an old conversation with a recent message stays
    ongoing = conversation_fixture(t, app, inst, %{status: "resolved", last_message_at: days_ago(2)})
    _ = {resolved, open, active}

    assert %{conversations: 3} = Retention.run(t.id, now: @now)
    assert [%{id: id}] = Ash.read!(Conversation, Tenancy.system_opts(t.id))
    assert id == ongoing.id
  end

  test "hidden conversations expire too", %{tenant: t, app: app} do
    inst = installation_fixture(t, app, %{last_seen_at: @now})
    conversation_fixture(t, app, inst, %{hidden: true, last_message_at: days_ago(500)})
    assert %{conversations: 1} = Retention.run(t.id, now: @now)
    assert count(t, "support_conversations") == 0
  end

  test "registrations without activity and without conversations go, blocked ones stay", %{
    tenant: t,
    app: app,
    opts: opts
  } do
    stale = installation_fixture(t, app, %{last_seen_at: days_ago(400)})
    blocked = installation_fixture(t, app, %{last_seen_at: days_ago(400), blocked_at: days_ago(300)})
    recent = installation_fixture(t, app, %{last_seen_at: days_ago(10)})
    with_conversation = installation_fixture(t, app, %{last_seen_at: days_ago(400)})
    conversation_fixture(t, app, with_conversation, %{last_message_at: days_ago(10)})

    assert %{installations: 1} = Retention.run(t.id, now: @now)

    remaining = SupportInstallation |> Ash.read!(opts) |> Enum.map(& &1.id) |> Enum.sort()
    assert remaining == Enum.sort([blocked.id, recent.id, with_conversation.id])
    refute stale.id in remaining
  end

  test "running again changes nothing", %{tenant: t, app: app} do
    conversation_with_file(t, app, 400)
    assert %{conversations: 1} = Retention.run(t.id, now: @now)
    assert %{conversations: 0, installations: 0, orphaned_files: 0} = Retention.run(t.id, now: @now)
  end

  describe "orphaned files" do
    defp orphan(tenant, app, name, mtime) do
      absolute = Path.join([Storage.root(tenant.id), app.id, name])
      File.mkdir_p!(Path.dirname(absolute))
      File.write!(absolute, "x")
      File.touch!(absolute, mtime)
      absolute
    end

    test "files without a row and older than a day are deleted, referenced and recent ones stay", ctx do
      %{tenant: t, app: app} = ctx
      kept = conversation_with_file(t, app, 1)
      # the file of the kept conversation is old on disk but referenced
      File.touch!(kept.file, DateTime.to_unix(days_ago(30)))

      old = orphan(t, app, "old.jpg", DateTime.to_unix(days_ago(2)))
      recent = orphan(t, app, "recent.jpg", DateTime.to_unix(DateTime.add(@now, -3600, :second)))

      assert %{orphaned_files: 1} = Retention.run(t.id, now: @now)
      refute File.exists?(old)
      assert File.exists?(recent)
      assert File.exists?(kept.file)
    end

    test "files of a deleted app are swept (cascade removed the rows, not the files)", %{tenant: t, opts: opts} do
      doomed_app = app_fixture(t)
      conversation = conversation_with_file(t, doomed_app, 1)
      File.touch!(conversation.file, DateTime.to_unix(days_ago(5)))

      # a raw delete of the app row: the database cascade drops all support rows and leaves the files
      SQL.run(t.id, fn -> MetriOwl.Repo.query!("DELETE FROM apps WHERE id = $1", [doomed_app.id]) end)
      assert Ash.read!(Attachment, opts) == []
      assert File.exists?(conversation.file)

      assert %{orphaned_files: 1} = Retention.run(t.id, now: @now)
      refute File.exists?(conversation.file)
    end

    test "nothing outside the support directory is ever touched", %{tenant: t} do
      outside = Path.join(MetriOwl.Env.tenant_files_dir(t.id), "handoff-attachment.bin")
      File.mkdir_p!(Path.dirname(outside))
      File.write!(outside, "keep")
      File.touch!(outside, 1)
      on_exit(fn -> File.rm(outside) end)

      Retention.run(t.id, now: @now)
      assert File.exists?(outside)
    end
  end

  describe "deleting an app" do
    test "Ash.destroy removes the support rows and the attachment files", %{tenant: t, opts: opts} do
      app = app_fixture(t)
      other = app_fixture(t)
      doomed = conversation_with_file(t, app, 1)
      kept = conversation_with_file(t, other, 1)

      admin = MetriOwl.Fixtures.actor(t, MetriOwl.TestTenants.admin(t))
      Ash.destroy!(app, Tenancy.opts(admin))

      refute File.exists?(doomed.file)
      assert File.exists?(kept.file)
      assert [%{id: id}] = Ash.read!(Conversation, opts)
      assert id == kept.conversation.id
      assert count(t, "support_attachments") == 1
    end

    test "a failed delete keeps the files", %{tenant: t} do
      app = app_fixture(t)
      conversation = conversation_with_file(t, app, 1)

      # an editor may not delete apps
      editor = member_actor(t, "editor")
      assert {:error, _} = Ash.destroy(app, Tenancy.opts(editor))
      assert File.exists?(conversation.file)
      assert count(t, "support_attachments") == 1
    end

    test "deleting an app without support data works", %{tenant: t} do
      app = app_fixture(t)
      admin = MetriOwl.Fixtures.actor(t, MetriOwl.TestTenants.admin(t))
      assert :ok = Ash.destroy!(app, Tenancy.opts(admin))
    end
  end

  test "the worker runs the retention of an enabled tenant", %{tenant: t, app: app} do
    old = conversation_with_file(t, app, 3000)
    assert :ok = Oban.Testing.perform_job(MetriOwl.Workers.SupportMaintenance, %{tenant_id: t.id}, repo: MetriOwl.Repo)
    refute File.exists?(old.file)
    assert count(t, "support_conversations") == 0
  end
end
