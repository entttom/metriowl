defmodule MetriOwlWeb.Support.GithubLiveTest do
  # Change add-github-issues-inbox: GitHub conversations in the inbox (task 2.2) and the conversation view (7.5).
  use MetriOwlWeb.ConnCase, async: false

  require Ash.Query
  import MetriOwl.SupportFixtures

  alias MetriOwl.Support.GitHubIssues

  setup %{conn: conn} do
    tenant = TestTenants.a()
    app = app_fixture(tenant, %{name: "Alpha App", github_repo: "acme/app-public"})
    installation = installation_fixture(tenant, app, %{platform: "ios"})
    in_app = conversation_fixture(tenant, app, installation, %{subject: "Crash on start"})
    message_fixture(tenant, in_app, %{body: "The app crashes"})

    github =
      github_conversation_fixture(tenant, app, %{
        subject: "Login broken",
        github_issue_number: 42,
        github_author: "octo-user",
        github_labels: ["bug"]
      })

    message_fixture(tenant, github, %{body: "Cannot log in", external_id: "issue:1", external_author: "octo-user"})

    users = %{
      admin: user_fixture(tenant, %{role: "admin"}),
      editor: user_fixture(tenant, %{role: "editor"}),
      viewer: user_fixture(tenant, %{role: "viewer"})
    }

    %{conn: conn, tenant: tenant, app: app, in_app: in_app, github: github, users: users}
  end

  defp login(ctx, role, opts \\ []) do
    conn = log_in_user(ctx.conn, ctx.tenant, ctx.users[role])
    conn = put_req_cookie(conn, "metriowl_locale", Keyword.get(opts, :locale, "en"))
    put_req_cookie(conn, "metriowl_theme", Keyword.get(opts, :theme, "light"))
  end

  describe "inbox" do
    test "shows the GitHub mark and the issue reference, and filters by channel", ctx do
      {:ok, view, html} = live(login(ctx, :editor), "/support")
      assert html =~ "Login broken"
      assert html =~ "acme/app-public#42"
      assert html =~ "@octo-user"
      assert html =~ "Crash on start"
      assert has_element?(view, "#conversation-#{ctx.github.id} .spChannel")
      refute has_element?(view, "#conversation-#{ctx.in_app.id} .spChannel")

      html = view |> element("#support-filters") |> render_change(%{"channel" => "github"})
      assert_patch(view, "/support?channel=github")
      assert html =~ "Login broken"
      refute html =~ "Crash on start"

      {:ok, _view, html} = live(login(ctx, :editor), "/support?channel=in_app")
      refute html =~ "Login broken"
      assert html =~ "Crash on start"
    end

    for theme <- ["light", "dark"], locale <- ["de", "en"] do
      test "renders the channel filter (#{theme}, #{locale})", ctx do
        locale = unquote(locale)
        {:ok, _view, html} = live(login(ctx, :viewer, theme: unquote(theme), locale: locale), "/support")
        assert html =~ if(locale == "de", do: "Kanal", else: "Channel")
        assert html =~ "GitHub"
        assert html =~ "acme/app-public#42"
      end
    end

    test "another tenant does not see the GitHub conversation", ctx do
      other = TestTenants.b()
      user = user_fixture(other, %{role: "admin"})
      conn = log_in_user(ctx.conn, other, user)
      {:ok, _view, html} = live(conn, "/support")
      refute html =~ "Login broken"
    end
  end

  describe "conversation view" do
    defp stub_comment do
      Req.Test.stub(MetriOwl.ExternalHTTP, fn conn ->
        {:ok, body, conn} = Plug.Conn.read_body(conn)

        Req.Test.json(conn, %{
          "id" => 8080,
          "body" => Jason.decode!(body)["body"],
          "user" => %{"login" => "tom-gh", "id" => 4242},
          "created_at" => DateTime.to_iso8601(DateTime.utc_now())
        })
      end)
    end

    for theme <- ["light", "dark"], locale <- ["de", "en"] do
      test "head, public composer without images, no diagnostics, no blocking (#{theme}, #{locale})", ctx do
        locale = unquote(locale)
        MetriOwl.SettingsFixtures.github_app_fixture(ctx.tenant)
        github_repo_fixture(ctx.tenant, ctx.app, %{repo: "acme/app-public"})
        MetriOwl.SettingsFixtures.github_connection_fixture(ctx.tenant, ctx.users.admin, github_user_id: 4242)

        {:ok, view, html} =
          live(login(ctx, :admin, theme: unquote(theme), locale: locale), "/support/#{ctx.github.id}")

        assert has_element?(view, ~s|#github-issue-head a[href="https://github.com/acme/app-public/issues/42"]|)
        assert html =~ "@octo-user"
        assert has_element?(view, "#github-issue-head .spLabel", "bug")
        assert has_element?(view, "#github-public")
        assert html =~ if(locale == "de", do: "Öffentlich auf GitHub", else: "Public on GitHub")
        refute has_element?(view, "#support-composer input[type=file]")
        refute has_element?(view, "button[phx-click=block]")
        refute has_element?(view, "#github-lock")
        assert has_element?(view, "#status-form")
      end
    end

    test "an editor with a connected account replies on GitHub", ctx do
      MetriOwl.SettingsFixtures.github_app_fixture(ctx.tenant)
      github_repo_fixture(ctx.tenant, ctx.app, %{repo: "acme/app-public"})
      MetriOwl.SettingsFixtures.github_connection_fixture(ctx.tenant, ctx.users.editor, github_user_id: 4242)
      stub_comment()

      {:ok, view, _html} = live(login(ctx, :editor), "/support/#{ctx.github.id}")
      html = view |> form("#support-composer", %{body: "On it"}) |> render_submit()
      assert html =~ "Reply posted on GitHub."
      assert html =~ "On it"
      assert html =~ "Team (@tom-gh)"
    end

    test "without a connection the reply is locked and offers to connect; notes still work", ctx do
      MetriOwl.SettingsFixtures.github_app_fixture(ctx.tenant)
      github_repo_fixture(ctx.tenant, ctx.app, %{repo: "acme/app-public"})

      {:ok, view, _html} = live(login(ctx, :editor), "/support/#{ctx.github.id}")
      assert has_element?(view, "#github-lock a[href*=\"/api/github-app/oauth/start\"]")
      assert has_element?(view, "#support-send[disabled]")

      view |> form("#support-composer", %{internal: "true"}) |> render_change()
      refute has_element?(view, "#support-send[disabled]")
      html = view |> form("#support-composer", %{body: "note", internal: "true"}) |> render_submit()
      assert html =~ "Note saved."
    end

    test "a switched-off repository makes the conversation read-only", ctx do
      MetriOwl.SettingsFixtures.github_app_fixture(ctx.tenant)
      MetriOwl.SettingsFixtures.github_connection_fixture(ctx.tenant, ctx.users.editor, github_user_id: 4242)

      {:ok, view, html} = live(login(ctx, :editor), "/support/#{ctx.github.id}")
      assert html =~ "no longer connected to the inbox"
      refute has_element?(view, "#status-form")
      assert has_element?(view, "#support-send[disabled]")
    end

    test "the in-app conversation keeps diagnostics and blocking", ctx do
      {:ok, view, _html} = live(login(ctx, :admin), "/support/#{ctx.in_app.id}")
      assert has_element?(view, "button[phx-click=block]")
      refute has_element?(view, "#github-issue-head")
      refute has_element?(view, "#github-public")
    end
  end

  describe "settings section GitHub issues" do
    defp stub_install do
      Req.Test.stub(MetriOwl.ExternalHTTP, fn conn ->
        case conn.request_path do
          "/repos/acme/app-public/installation" ->
            Req.Test.json(conn, %{"id" => 1})

          "/app/installations/1/access_tokens" ->
            Req.Test.json(conn, %{"token" => "ghs", "expires_at" => "2099-01-01T00:00:00Z"})

          _ ->
            Req.Test.json(conn, [])
        end
      end)
    end

    defp page(ctx), do: "/settings/in-app-support?app=#{ctx.app.id}"

    for theme <- ["light", "dark"], locale <- ["de", "en"] do
      test "admin switches a repository on and off (#{theme}, #{locale})", ctx do
        locale = unquote(locale)
        MetriOwl.SettingsFixtures.github_app_fixture(ctx.tenant)
        stub_install()

        {:ok, view, html} = live(login(ctx, :admin, theme: unquote(theme), locale: locale), page(ctx))
        assert html =~ if(locale == "de", do: "GitHub-Issues", else: "GitHub issues")
        assert html =~ "acme/app-public"

        view |> element("#github-repo-acme-app-public button") |> render_click()
        assert [%{enabled: true}] = GitHubIssues.repos(actor(ctx.tenant, ctx.users.admin), ctx.app.id)

        assert [_] =
                 MetriOwl.Accounts.AuditLog
                 |> Ash.Query.filter(event == "support.github_repo_enabled")
                 |> Ash.read!(MetriOwl.Tenancy.system_opts(ctx.tenant.id))

        view |> element("#github-repo-acme-app-public button") |> render_click()
        assert [%{enabled: false}] = GitHubIssues.repos(actor(ctx.tenant, ctx.users.admin), ctx.app.id)
      end
    end

    test "without a GitHub App the switch is locked with a link to the setup", ctx do
      {:ok, view, _html} = live(login(ctx, :admin), page(ctx))
      assert has_element?(view, ~s|#github-needs-app a[href="/github"]|)
      assert has_element?(view, "#github-repo-acme-app-public button[disabled]")

      # switching off needs no GitHub App
      github_repo_fixture(ctx.tenant, ctx.app, %{repo: "acme/app-public", enabled: true})
      {:ok, view, _html} = live(login(ctx, :admin), page(ctx))
      refute has_element?(view, "#github-repo-acme-app-public button[disabled]")
      view |> element("#github-repo-acme-app-public button") |> render_click()
      assert [%{enabled: false}] = GitHubIssues.repos(actor(ctx.tenant, ctx.users.admin), ctx.app.id)
    end

    test "a repository switched on at another app is refused and names it", ctx do
      MetriOwl.SettingsFixtures.github_app_fixture(ctx.tenant)
      stub_install()
      other = app_fixture(ctx.tenant, %{name: "Beta App", github_repo: "acme/app-public"})
      admin = actor(ctx.tenant, ctx.users.admin)
      {:ok, _} = GitHubIssues.set_repo(admin, other.id, "acme/app-public", true)

      assert {:error, %MetriOwl.UserError{en: en}} =
               GitHubIssues.set_repo(admin, ctx.app.id, "acme/app-public", true)

      assert en =~ "Beta App"

      {:ok, view, html} = live(login(ctx, :admin), page(ctx))
      assert html =~ "Beta App"
      assert has_element?(view, "#github-repo-acme-app-public button[disabled]")
    end

    test "the app has no access: switching on is refused", ctx do
      MetriOwl.SettingsFixtures.github_app_fixture(ctx.tenant)
      Req.Test.stub(MetriOwl.ExternalHTTP, fn conn -> Plug.Conn.send_resp(conn, 404, "") end)
      {:ok, view, _html} = live(login(ctx, :admin), page(ctx))
      html = view |> element("#github-repo-acme-app-public button") |> render_click()
      assert html =~ "not installed"
      assert [%{enabled: false}] = GitHubIssues.repos(actor(ctx.tenant, ctx.users.admin), ctx.app.id)
    end

    test "editors cannot open the page or switch", ctx do
      assert {:error, {:redirect, _}} = live(login(ctx, :editor), page(ctx))

      assert {:error, %MetriOwl.UserError{}} =
               GitHubIssues.set_repo(
                 actor(ctx.tenant, ctx.users.editor),
                 ctx.app.id,
                 "acme/app-public",
                 true
               )
    end
  end
end
