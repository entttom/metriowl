defmodule MetriOwl.Support.SchemaTest do
  # Task 1.2: resources, migration (fresh tenant), indexes, identities and constraints of the support tables.
  use MetriOwl.DataCase, async: false

  import MetriOwl.SupportFixtures

  alias MetriOwl.Support.{Attachment, Conversation, Message, SupportInstallation, SupportSetting}
  alias MetriOwl.Tenancy

  @tables ~w(support_installations support_conversations support_messages support_attachments support_settings)

  defp tables(prefix) do
    %{rows: rows} =
      MetriOwl.Repo.query!(
        "SELECT table_name FROM information_schema.tables WHERE table_schema = $1 AND table_name = ANY($2)",
        [prefix, @tables]
      )

    rows |> List.flatten() |> Enum.sort()
  end

  defp scalar(sql, params) do
    %{rows: [[value]]} = MetriOwl.Repo.query!(sql, params)
    value
  end

  test "a freshly created tenant gets all five support tables from the migration" do
    id = Ecto.UUID.generate()
    Tenancy.create_schema!(id)
    prefix = Tenancy.prefix(id)

    assert tables(prefix) == Enum.sort(@tables)

    indexes =
      scalar("SELECT array_agg(indexname) FROM pg_indexes WHERE schemaname = $1 AND tablename LIKE 'support\\_%'", [
        prefix
      ])

    for name <- ~w(support_installations_unique support_conversations_idempotency support_messages_idempotency
                   support_settings_unique support_conversations_inbox_idx support_messages_conversation_idx) do
      assert name in indexes, "missing index #{name}"
    end
  end

  test "the announcement and push tables exist in the test tenants, tokens and receipts cascade with the installation" do
    tenant = TestTenants.a()
    new = ~w(support_announcements support_announcement_receipts support_push_credentials support_push_tokens)

    %{rows: rows} =
      MetriOwl.Repo.query!(
        "SELECT table_name FROM information_schema.tables WHERE table_schema = $1 AND table_name = ANY($2)",
        [Tenancy.prefix(tenant.id), new]
      )

    assert rows |> List.flatten() |> Enum.sort() == Enum.sort(new)

    app = app_fixture(tenant)
    inst = installation_fixture(tenant, app)
    push_token_fixture(tenant, inst)
    receipt_fixture(tenant, announcement_fixture(tenant, app), inst)

    opts = Tenancy.system_opts(tenant.id)
    Ash.destroy!(inst, opts)
    assert [] = Ash.read!(MetriOwl.Support.PushToken, opts)
    assert [] = Ash.read!(MetriOwl.Support.AnnouncementReceipt, opts)
    assert [%{}] = Ash.read!(MetriOwl.Support.Announcement, opts)
  end

  test "the test tenants have the tables, and a conversation cascades to messages and attachments" do
    tenant = TestTenants.a()
    assert tables(Tenancy.prefix(tenant.id)) == Enum.sort(@tables)

    app = app_fixture(tenant)
    inst = installation_fixture(tenant, app)
    conversation = conversation_fixture(tenant, app, inst)
    message = message_fixture(tenant, conversation)
    attachment_fixture(tenant, message)

    opts = Tenancy.system_opts(tenant.id)
    Ash.destroy!(conversation, opts)
    assert [] = Ash.read!(Message, opts)
    assert [] = Ash.read!(Attachment, opts)
    assert [%{}] = Ash.read!(SupportInstallation, opts)
  end

  test "deleting the installation or the app removes everything below it" do
    tenant = TestTenants.a()
    opts = Tenancy.system_opts(tenant.id)
    app = app_fixture(tenant)
    inst = installation_fixture(tenant, app)
    conversation = conversation_fixture(tenant, app, inst)
    message_fixture(tenant, conversation)
    setting_fixture(tenant, app)

    Ash.destroy!(inst, opts)
    assert [] = Ash.read!(Conversation, opts)
    assert [] = Ash.read!(Message, opts)

    inst2 = installation_fixture(tenant, app)
    conversation_fixture(tenant, app, inst2)
    Ash.destroy!(app, opts)
    assert [] = Ash.read!(SupportInstallation, opts)
    assert [] = Ash.read!(Conversation, opts)
    assert [] = Ash.read!(SupportSetting, opts)
  end

  test "identities: installation per app, idempotency keys, one setting per app and one workspace row" do
    tenant = TestTenants.a()
    app = app_fixture(tenant)
    other_app = app_fixture(tenant)
    inst = installation_fixture(tenant, app, %{installation_id: "same-installation-id"})

    assert_raise Ash.Error.Invalid, fn ->
      installation_fixture(tenant, app, %{installation_id: "same-installation-id"})
    end

    # the same id in another app is another installation
    assert installation_fixture(tenant, other_app, %{installation_id: "same-installation-id"})

    conversation_fixture(tenant, app, inst, %{idempotency_key: "key-1"})
    assert_raise Ash.Error.Invalid, fn -> conversation_fixture(tenant, app, inst, %{idempotency_key: "key-1"}) end
    # no key: any number of conversations
    conversation_fixture(tenant, app, inst)
    conversation_fixture(tenant, app, inst)

    conversation = conversation_fixture(tenant, app, inst)
    message_fixture(tenant, conversation, %{idempotency_key: "m-1"})
    assert_raise Ash.Error.Invalid, fn -> message_fixture(tenant, conversation, %{idempotency_key: "m-1"}) end

    setting_fixture(tenant, app)
    assert_raise Ash.Error.Invalid, fn -> setting_fixture(tenant, app) end
    setting_fixture(tenant, nil)
    assert_raise Ash.Error.Invalid, fn -> setting_fixture(tenant, nil) end
  end

  test "defaults and check constraints" do
    tenant = TestTenants.a()
    app = app_fixture(tenant)
    inst = installation_fixture(tenant, app)

    conversation = conversation_fixture(tenant, app, inst)
    assert %{status: "open", hidden: false, rating: nil, close_message_on_resolve: false} = conversation
    assert %DateTime{} = conversation.last_message_at

    assert_raise Ash.Error.Invalid, fn -> conversation_fixture(tenant, app, inst, %{category: "rant"}) end
    assert_raise Ash.Error.Invalid, fn -> conversation_fixture(tenant, app, inst, %{status: "closed"}) end
    assert_raise Ash.Error.Invalid, fn -> conversation_fixture(tenant, app, inst, %{rating: "great"}) end
    assert conversation_fixture(tenant, app, inst, %{rating: "helpful", status: "resolved"})

    message = message_fixture(tenant, conversation)
    assert %{internal: false, hidden: false, diagnostics: %{}, app_state: %{}} = message
    assert_raise Ash.Error.Invalid, fn -> message_fixture(tenant, conversation, %{author_kind: "bot"}) end

    setting = setting_fixture(tenant, nil)

    assert %{retention_days: 365, shake_enabled: true, screenshot_enabled: true, crash_prompt_enabled: true} = setting

    assert_raise Ash.Error.Invalid, fn -> setting_fixture(tenant, app, %{retention_days: 3}) end

    away = %{"de" => "Urlaub", "en" => "Away"}
    assert %{away_text: ^away} = setting_fixture(tenant, app, %{away_text: away})
  end
end
