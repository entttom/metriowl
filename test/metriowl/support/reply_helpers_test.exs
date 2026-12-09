defmodule MetriOwl.Support.ReplyHelpersTest do
  # Task 5.6: templates, AI draft and translation for the reply composer.
  use MetriOwl.DataCase, async: false

  import MetriOwl.Fixtures.AI
  import MetriOwl.SupportFixtures

  alias MetriOwl.AI.SupportDrafts
  alias MetriOwl.Support.ReplyHelpers
  alias MetriOwl.UserError

  setup do
    tenant = TestTenants.a()
    app = app_fixture(tenant)
    installation = installation_fixture(tenant, app)
    conversation = conversation_fixture(tenant, app, installation, %{subject: "Sync broken"})
    message_fixture(tenant, conversation, %{body: "My mail is max@example.com and sync fails"})
    message_fixture(tenant, conversation, %{author_kind: "team", body: "Which version?"})
    message_fixture(tenant, conversation, %{author_kind: "team", body: "INTERNAL ONLY", internal: true})
    message_fixture(tenant, conversation, %{body: "Version 1.2"})

    %{
      tenant: tenant,
      app: app,
      conversation: conversation,
      editor: member_actor(tenant, "editor"),
      viewer: member_actor(tenant, "viewer")
    }
  end

  test "AI is unavailable without settings", %{tenant: tenant} do
    assert {:unavailable, :not_configured} = ReplyHelpers.ai_status(tenant.id)
    configure_openai(tenant)
    assert :ok = ReplyHelpers.ai_status(tenant.id)
  end

  test "a draft uses the conversation without internal notes, redacts personal data and returns text", ctx do
    %{tenant: tenant, editor: editor, conversation: conversation} = ctx
    configure_openai(tenant)
    privacy(tenant)
    stub_openai("Hello, please update to 1.3.")

    assert {:ok, "Hello, please update to 1.3."} = ReplyHelpers.draft(editor, conversation.id, instruction: "be short")
    assert_received {:openai_request, request}
    input = inspect(request)
    assert input =~ "Sync fails" or input =~ "sync fails"
    assert input =~ "Version 1.2" and input =~ "be short"
    refute input =~ "INTERNAL ONLY"
    refute input =~ "max@example.com"
  end

  test "viewers, other tenants and missing settings are refused", ctx do
    %{tenant: tenant, editor: editor, viewer: viewer, conversation: conversation} = ctx
    assert {:error, %UserError{}} = ReplyHelpers.draft(editor, conversation.id)
    configure_openai(tenant)
    stub_openai("x")
    assert {:error, %UserError{}} = ReplyHelpers.draft(viewer, conversation.id)
    assert {:error, %UserError{}} = ReplyHelpers.draft(member_actor(TestTenants.b(), "editor"), conversation.id)
    refute_received {:openai_request, _}
  end

  test "an AI error becomes a user error without upstream details", ctx do
    configure_openai(ctx.tenant)
    stub_openai({500, %{"error" => %{"message" => "internal upstream secret"}}})
    assert {:error, %UserError{} = error} = ReplyHelpers.draft(ctx.editor, ctx.conversation.id)
    refute inspect(error) =~ "upstream secret"
  end

  test "translate returns the translation; empty text fails", ctx do
    configure_openai(ctx.tenant)
    stub_openai("Hallo Welt")
    assert {:ok, "Hallo Welt"} = ReplyHelpers.translate(ctx.editor, ctx.conversation.id, "Hello world", "de")
    assert_received {:openai_request, request}
    assert inspect(request) =~ "German"
    assert {:error, %UserError{}} = ReplyHelpers.translate(ctx.editor, ctx.conversation.id, "  ", "de")
    assert {:error, %UserError{}} = ReplyHelpers.translate(ctx.viewer, ctx.conversation.id, "Hi", "de")
  end

  test "templates of the app are rendered for the conversation", ctx do
    %{tenant: tenant, app: app, editor: editor} = ctx

    MetriOwl.Fixtures.create!(tenant, MetriOwl.Reviews.ResponseTemplate, %{
      app_id: app.id,
      name: "Thanks",
      body: "Thanks for writing to {{app}}",
      enabled: true
    })

    assert [%{name: "Thanks", body: body}] = ReplyHelpers.templates(editor, app.id)
    assert body == "Thanks for writing to #{app.name}"
    assert ReplyHelpers.templates(restricted_actor(tenant, "editor", [app_fixture(tenant)]), app.id) == []
  end

  test "SupportDrafts needs a latest user message", ctx do
    configure_openai(ctx.tenant)
    stub_openai("x")

    assert {:error, %UserError{}} =
             SupportDrafts.draft_reply(ctx.tenant.id, ctx.app.id, [%{author: "team", body: "hi"}])
  end
end
