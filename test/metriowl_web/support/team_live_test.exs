defmodule MetriOwlWeb.Support.TeamLiveTest do
  # Tasks 5.2-5.7: inbox, conversation view, blocked installations and settings page of the support area, in both
  # themes and both languages.
  use MetriOwlWeb.ConnCase, async: false

  import MetriOwl.Fixtures.AI, only: [configure_openai: 1, stub_openai: 1]
  import MetriOwl.IntelligenceFixtures, only: [known_issue_fixture: 3]
  import MetriOwl.SupportFixtures

  alias MetriOwl.Support.{Conversation, Events, Message, Storage, Team}
  alias MetriOwl.Tenancy

  setup %{conn: conn} do
    tenant = TestTenants.a()
    app = app_fixture(tenant, %{name: "Alpha App"})
    installation = installation_fixture(tenant, app, %{platform: "ios", locale: "en"})
    conversation = conversation_fixture(tenant, app, installation, %{subject: "Crash on start"})

    message_fixture(tenant, conversation, %{
      body: "The app crashes at launch",
      diagnostics: %{"platform" => "ios", "app_version" => "2.4.1", "os_name" => "iOS", "os_version" => "27.0"}
    })

    on_exit(fn -> File.rm_rf(Storage.root(tenant.id)) end)

    users = %{
      admin: user_fixture(tenant, %{role: "admin"}),
      editor: user_fixture(tenant, %{role: "editor"}),
      viewer: user_fixture(tenant, %{role: "viewer"})
    }

    %{conn: conn, tenant: tenant, app: app, installation: installation, conversation: conversation, users: users}
  end

  defp login(ctx, role, opts \\ []) do
    conn = log_in_user(ctx.conn, ctx.tenant, ctx.users[role])
    conn = put_req_cookie(conn, "metriowl_locale", Keyword.get(opts, :locale, "en"))
    put_req_cookie(conn, "metriowl_theme", Keyword.get(opts, :theme, "light"))
  end

  defp actor_of(ctx, role), do: actor(ctx.tenant, ctx.users[role])

  defp messages(tenant, conversation) do
    Message
    |> Ash.Query.for_read(:read, %{include_hidden: true}, Tenancy.system_opts(tenant.id))
    |> Ash.read!()
    |> Enum.filter(&(&1.conversation_id == conversation.id))
  end

  describe "every page in both themes and both languages" do
    for theme <- ["light", "dark"], locale <- ["de", "en"] do
      test "renders (#{theme}, #{locale})", ctx do
        theme = unquote(theme)
        locale = unquote(locale)
        id = ctx.conversation.id
        {:ok, _} = Team.block(actor_of(ctx, :admin), installation_fixture(ctx.tenant, ctx.app).id)

        pages = [
          {"/support", "Crash on start", {"Support", "Support"}},
          {"/support/#{id}", "The app crashes at launch", {"Reply to the user", "Antwort an den Nutzer"}},
          {"/support/blocked", nil, {"Blocked installations", "Gesperrte Installationen"}},
          {"/settings/in-app-support", nil, {"In-app support", "In-App-Support"}}
        ]

        for {path, content, {en, de}} <- pages do
          assert {:ok, _view, html} = live(login(ctx, :admin, theme: theme, locale: locale), path)
          assert html =~ ~s(data-theme="#{theme}")
          assert html =~ ~s(lang="#{locale}")
          assert html =~ if(locale == "en", do: en, else: de)
          if content, do: assert(html =~ content)
        end
      end
    end
  end

  describe "inbox" do
    test "lists conversations of apps the user can reach, with counts and a filter", ctx do
      %{tenant: tenant, installation: installation, app: app} = ctx
      conversation_fixture(tenant, app, installation, %{subject: "Resolved topic", status: "resolved"})
      other_app = app_fixture(tenant, %{name: "Hidden App"})
      conversation_fixture(tenant, other_app, installation_fixture(tenant, other_app), %{subject: "Not for you"})
      limited = restricted_user(tenant, [app.id])

      conn = log_in_user(ctx.conn, tenant, limited)
      {:ok, view, html} = live(conn, "/support")
      assert html =~ "Crash on start" and html =~ "Resolved topic"
      refute html =~ "Not for you"
      refute html =~ "Hidden App"

      html = view |> element("#support-filters") |> render_change(%{"status" => "resolved"})
      assert_patch(view)
      assert html =~ "Resolved topic"
      refute html =~ "Crash on start"
    end

    test "a new conversation appears live; hidden ones never", ctx do
      %{tenant: tenant, app: app, installation: installation} = ctx
      {:ok, view, html} = live(login(ctx, :editor), "/support")
      refute html =~ "Fresh news"

      fresh = conversation_fixture(tenant, app, installation, %{subject: "Fresh news"})
      Events.conversation_created(tenant.id, fresh, message_fixture(tenant, fresh, %{body: "hello team"}))
      assert render(view) =~ "Fresh news"

      secret = conversation_fixture(tenant, app, installation, %{subject: "Shadow", hidden: true})
      Events.conversation_created(tenant.id, secret, message_fixture(tenant, secret, %{hidden: true}))
      refute render(view) =~ "Shadow"
    end

    test "another tenant sees nothing", ctx do
      other = TestTenants.b()
      user = user_fixture(other, %{role: "admin"})
      {:ok, _view, html} = live(log_in_user(ctx.conn, other, user), "/support")
      refute html =~ "Crash on start"
    end

    test "the blocked view is for admins only", ctx do
      assert {:error, {:live_redirect, %{to: "/support"}}} = live(login(ctx, :editor), "/support/blocked")
      {:ok, _view, html} = live(login(ctx, :editor), "/support")
      refute html =~ ~s(href="/support/blocked")
      {:ok, _view, html} = live(login(ctx, :admin), "/support")
      assert html =~ ~s(href="/support/blocked")
    end
  end

  describe "conversation" do
    test "shows messages, diagnostics with usage analytics link", ctx do
      {:ok, _view, html} = live(login(ctx, :editor), "/support/#{ctx.conversation.id}")
      assert html =~ "Crash on start" and html =~ "The app crashes at launch"
      assert html =~ "2.4.1" and html =~ "iOS"
      assert html =~ "/usage?app=#{ctx.app.id}"
    end

    test "unknown, foreign and other-tenant conversations are not found", ctx do
      assert_raise MetriOwlWeb.ReviewsLive.NotFoundError, fn -> live(login(ctx, :editor), "/support/nope") end
      other_app = app_fixture(ctx.tenant)
      foreign = conversation_fixture(ctx.tenant, other_app, installation_fixture(ctx.tenant, other_app))
      limited = restricted_user(ctx.tenant, [ctx.app.id])

      assert_raise MetriOwlWeb.ReviewsLive.NotFoundError, fn ->
        live(log_in_user(ctx.conn, ctx.tenant, limited), "/support/#{foreign.id}")
      end
    end

    test "an editor replies; the status waits for the user", ctx do
      {:ok, view, _} = live(login(ctx, :editor), "/support/#{ctx.conversation.id}")
      html = view |> form("#support-composer", %{"body" => "Please update the app"}) |> render_submit()
      assert html =~ "Please update the app"
      assert html =~ "Reply sent"

      assert Enum.any?(
               messages(ctx.tenant, ctx.conversation),
               &(&1.author_kind == "team" and &1.body == "Please update the app")
             )

      assert Ash.get!(Conversation, ctx.conversation.id, Tenancy.system_opts(ctx.tenant.id)).status ==
               "waiting_for_user"
    end

    test "an internal note stays internal", ctx do
      {:ok, view, _} = live(login(ctx, :editor), "/support/#{ctx.conversation.id}")
      view |> form("#support-composer", %{"body" => "Check logs", "internal" => "true"}) |> render_submit()
      assert Enum.any?(messages(ctx.tenant, ctx.conversation), &(&1.internal and &1.body == "Check logs"))
      assert Ash.get!(Conversation, ctx.conversation.id, Tenancy.system_opts(ctx.tenant.id)).status == "open"
    end

    test "a reply with an image", ctx do
      {:ok, view, _} = live(login(ctx, :editor), "/support/#{ctx.conversation.id}")

      upload =
        file_input(view, "#support-composer", :images, [
          %{name: "shot.png", content: png_fixture(), type: "image/png"}
        ])

      assert render_upload(upload, "shot.png") =~ "shot.png"
      view |> form("#support-composer", %{"body" => "See"}) |> render_submit()
      [attachment] = Ash.read!(MetriOwl.Support.Attachment, Tenancy.system_opts(ctx.tenant.id))
      assert attachment.content_type == "image/png"

      # the team attachment controller serves it to signed-in members only
      conn = get(login(ctx, :viewer), "/api/support/attachments/#{attachment.id}")
      assert response(conn, 200) =~ "PNG"
      assert get_resp_header(conn, "x-content-type-options") == ["nosniff"]
      refute response(conn, 200) =~ "secret"
      assert get(ctx.conn, "/api/support/attachments/#{attachment.id}").status in [401, 302]
      limited = restricted_user(ctx.tenant, [app_fixture(ctx.tenant).id])
      assert get(log_in_user(ctx.conn, ctx.tenant, limited), "/api/support/attachments/#{attachment.id}").status == 404
    end

    test "a viewer reads but cannot write", ctx do
      {:ok, view, html} = live(login(ctx, :viewer), "/support/#{ctx.conversation.id}")
      assert html =~ "Replying needs the editor role"
      refute has_element?(view, "#support-composer")
      refute has_element?(view, "#status-form")
      refute html =~ "Block installation"
    end

    test "status and assignee", ctx do
      {:ok, view, _} = live(login(ctx, :editor), "/support/#{ctx.conversation.id}")
      view |> form("#status-form", %{"status" => "resolved"}) |> render_change()
      assert Ash.get!(Conversation, ctx.conversation.id, Tenancy.system_opts(ctx.tenant.id)).status == "resolved"
      editor_id = ctx.users.editor.id
      view |> form("#assign-form", %{"assignee" => editor_id}) |> render_change()

      assert %{assignee_id: ^editor_id} =
               Ash.get!(Conversation, ctx.conversation.id, Tenancy.system_opts(ctx.tenant.id))
    end

    test "known issue link with automatic reply", ctx do
      issue = known_issue_fixture(ctx.tenant, ctx.app, %{title: "Launch crash", public_text: "We know this one"})
      {:ok, view, html} = live(login(ctx, :editor), "/support/#{ctx.conversation.id}")
      assert html =~ "Launch crash"
      html = view |> form("#issue-form", %{"known_issue_id" => issue.id, "auto_reply" => "true"}) |> render_submit()
      assert html =~ "We know this one"
      assert Ash.get!(Conversation, ctx.conversation.id, Tenancy.system_opts(ctx.tenant.id)).known_issue_id == issue.id
      html = render_click(view, "unlink_issue")
      assert html =~ "Link removed"
    end

    test "a template can be inserted into the draft", ctx do
      MetriOwl.Fixtures.create!(ctx.tenant, MetriOwl.Reviews.ResponseTemplate, %{
        app_id: ctx.app.id,
        name: "Thanks",
        body: "Thanks for writing to {{app}}",
        enabled: true
      })

      {:ok, view, _} = live(login(ctx, :editor), "/support/#{ctx.conversation.id}")

      view
      |> form("#support-composer", %{
        "template_id" => hd(MetriOwl.Support.ReplyHelpers.templates(actor_of(ctx, :editor), ctx.app.id)).id
      })
      |> render_change()

      assert render_click(view, "insert_template") =~ "Thanks for writing to Alpha App"
    end

    test "AI draft and translation fill the composer; without AI the reason is shown", ctx do
      {:ok, _view, html} = live(login(ctx, :editor), "/support/#{ctx.conversation.id}")
      assert html =~ "AI is not set up"

      configure_openai(ctx.tenant)
      stub_openai("Draft from the AI")
      {:ok, view, _} = live(login(ctx, :editor), "/support/#{ctx.conversation.id}")
      render_click(view, "ai_draft")
      assert render_async(view) =~ "Draft from the AI"

      stub_openai("Entwurf auf Deutsch")
      render_click(view, "translate_draft")
      assert render_async(view) =~ "Entwurf auf Deutsch"
      assert view |> element("#support-body") |> render() =~ "Entwurf auf Deutsch"
    end

    test "only admins block an installation or delete a conversation", ctx do
      {:ok, view, html} = live(login(ctx, :admin), "/support/#{ctx.conversation.id}")
      assert html =~ "Block installation" and html =~ "Delete conversation"
      render_click(view, "block")
      assert_redirect(view, "/support/blocked")
      assert {:ok, _view, html} = live(login(ctx, :admin), "/support/blocked")
      assert html =~ "Blocked"

      # the editor's attempt to call the event directly fails in the domain code
      other = conversation_fixture(ctx.tenant, ctx.app, installation_fixture(ctx.tenant, ctx.app))
      {:ok, editor_view, _} = live(login(ctx, :editor), "/support/#{other.id}")
      render_click(editor_view, "block")

      refute Ash.get!(MetriOwl.Support.SupportInstallation, other.installation_ref, Tenancy.system_opts(ctx.tenant.id)).blocked_at

      assert Ash.get!(Conversation, other.id, Tenancy.system_opts(ctx.tenant.id))
      render_click(editor_view, "delete")
      assert Ash.get!(Conversation, other.id, Tenancy.system_opts(ctx.tenant.id))

      {:ok, admin_view, _} = live(login(ctx, :admin), "/support/#{other.id}")
      render_click(admin_view, "delete")
      assert_redirect(admin_view, "/support")
    end

    test "a change by another team member shows up live", ctx do
      {:ok, view, _} = live(login(ctx, :editor), "/support/#{ctx.conversation.id}")
      {:ok, _} = Team.reply(actor_of(ctx, :admin), ctx.conversation.id, %{"body" => "From the colleague"})
      assert render(view) =~ "From the colleague"
    end
  end

  test "the feedback hub entry of a new conversation links to it and goes away with the deletion", ctx do
    %{tenant: tenant, conversation: conversation} = ctx
    [first | _] = messages(tenant, conversation)
    Events.conversation_created(tenant.id, conversation, first)

    {:ok, _view, html} = live(login(ctx, :admin), "/feedback")
    assert html =~ "Crash on start"
    assert html =~ ~s(href="/support/#{conversation.id}")
    assert html =~ "Open conversation"

    assert :ok = Team.delete_conversation(actor_of(ctx, :admin), conversation.id)
    {:ok, _view, html} = live(login(ctx, :admin), "/feedback")
    refute html =~ "Crash on start"
  end

  describe "blocked installations" do
    test "admin unblocks", ctx do
      {:ok, _} = Team.block(actor_of(ctx, :admin), ctx.installation.id)
      {:ok, view, html} = live(login(ctx, :admin), "/support/blocked")
      assert html =~ "Blocked"
      html = render_click(view, "unblock", %{"id" => ctx.installation.id})
      assert html =~ "Installation unblocked. Its conversations are visible again."
      assert html =~ "No blocked installations"
    end
  end

  describe "settings" do
    test "admin saves; editors cannot open the page", ctx do
      {:ok, view, html} = live(login(ctx, :admin), "/settings/in-app-support?app=#{ctx.app.id}")
      assert html =~ "Alpha App"

      html =
        view
        |> form("#support-settings-form", %{
          "expected_response" => "one_day",
          "away_text_en" => "Out of office",
          "away_text_de" => "",
          "retention_days" => "60"
        })
        |> render_submit()

      assert html =~ "Settings saved"
      assert MetriOwl.Support.Settings.for_app(ctx.tenant.id, ctx.app.id).expected_response == "one_day"
      assert MetriOwl.Support.Settings.retention_days(ctx.tenant.id) == 60

      assert {:error, {kind, _}} = live(login(ctx, :editor), "/settings/in-app-support")
      assert kind in [:redirect, :live_redirect]
    end
  end

  test "navigation links to the inbox and settings", ctx do
    {:ok, _view, html} = live(login(ctx, :admin), "/support")
    assert html =~ ~s(href="/support")
    {:ok, _view, html} = live(login(ctx, :admin), "/settings/in-app-support")
    assert html =~ ~s(href="/settings/in-app-support")
  end

  defp restricted_user(tenant, app_ids) do
    user = user_fixture(tenant, %{role: "editor", access_all_apps: false})

    for app_id <- app_ids,
        do: MetriOwl.Fixtures.create!(tenant, MetriOwl.Accounts.UserAppAccess, %{user_id: user.id, app_id: app_id})

    user
  end
end
