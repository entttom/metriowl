defmodule MetriOwlWeb.Settings.GithubHooksLiveTest do
  # Change add-github-issues-inbox, tasks 3.3, 4.3 and 4.4: setup checklist on /github, the OAuth routes of the user
  # authorization and the GitHub account on /security, in both themes and both languages.
  use MetriOwlWeb.ConnCase, async: false

  import MetriOwl.SettingsFixtures

  alias MetriOwl.Settings.{GithubUserAuth, GithubWebhookSetup}

  setup do
    tenant = TestTenants.a()
    admin = user_fixture(tenant, %{role: "admin"})
    editor = user_fixture(tenant, %{role: "editor"})
    %{tenant: tenant, admin: admin, editor: editor}
  end

  defp login(ctx, user, opts \\ []) do
    conn = log_in_user(build_conn(), ctx.tenant, user)
    conn = put_req_cookie(conn, "metriowl_locale", Keyword.get(opts, :locale, "en"))
    put_req_cookie(conn, "metriowl_theme", Keyword.get(opts, :theme, "light"))
  end

  defp stub_github(tenant, events \\ ["issues", "issue_comment"]) do
    url = GithubWebhookSetup.webhook_url(tenant.id, GithubWebhookSetup.origin())

    Req.Test.stub(MetriOwl.ExternalHTTP, fn conn ->
      case {conn.method, conn.request_path} do
        {"GET", "/app"} -> Req.Test.json(conn, %{"events" => events})
        {"GET", "/app/hook/config"} -> Req.Test.json(conn, %{"url" => "https://old.example.com/hook"})
        {"PATCH", "/app/hook/config"} -> Req.Test.json(conn, %{"url" => url})
        _ -> Req.Test.json(conn, %{"repositories" => []})
      end
    end)
  end

  describe "/github checklist" do
    for theme <- ["light", "dark"], locale <- ["de", "en"] do
      test "renders (#{theme}, #{locale})", ctx do
        locale = unquote(locale)
        github_app_fixture(ctx.tenant, client_secret: nil)
        stub_github(ctx.tenant, ["issues"])

        {:ok, view, _html} = live(login(ctx, ctx.admin, theme: unquote(theme), locale: locale), "/github")
        html = render_async(view)
        assert html =~ if(locale == "de", do: "Webhook und Konten", else: "Webhook and accounts")
        assert html =~ "/api/github-app/webhook/#{ctx.tenant.id}"
        assert html =~ "/api/github-app/oauth/callback"
        assert has_element?(view, "#check-events:not(.ghDone)")
        assert has_element?(view, "#github-client-secret")
        assert html =~ if(locale == "de", do: "Webhook einrichten", else: "Set up webhook")
      end
    end

    test "an admin sets up the webhook and saves the client secret", ctx do
      github_app_fixture(ctx.tenant, client_secret: nil)
      stub_github(ctx.tenant)
      {:ok, view, _html} = live(login(ctx, ctx.admin), "/github")
      render_async(view)

      html = view |> element("#check-webhook button") |> render_click()
      assert html =~ "Webhook set up at GitHub"
      assert GithubWebhookSetup.webhook_secret(ctx.tenant.id) != "webhook-secret-1"

      html = view |> form("#github-client-secret", %{client_secret: String.duplicate("b2", 20)}) |> render_submit()
      assert html =~ "Client secret saved"
      assert {:ok, _} = GithubWebhookSetup.client_credentials(ctx.tenant.id)
      render_async(view)
      assert has_element?(view, "#check-client-secret.ghDone")
      assert has_element?(view, "#check-events.ghDone")
    end

    test "editors cannot open the page", ctx do
      github_app_fixture(ctx.tenant)
      assert {:error, {:redirect, _}} = live(login(ctx, ctx.editor), "/github")
    end
  end

  describe "OAuth routes" do
    test "start redirects to GitHub with a state for the member", ctx do
      github_app_fixture(ctx.tenant)
      conn = get(login(ctx, ctx.editor), "/api/github-app/oauth/start?return_to=/support")
      location = redirected_to(conn, 302)
      assert location =~ "https://github.com/login/oauth/authorize?"
      state = location |> URI.parse() |> Map.get(:query) |> URI.decode_query() |> Map.fetch!("state")
      assert {:ok, "/support"} = GithubUserAuth.consume_state(state, ctx.tenant.id, ctx.editor.id)
    end

    test "start without client secret returns to the page with an error; foreign return paths are dropped", ctx do
      github_app_fixture(ctx.tenant, client_secret: nil)
      conn = get(login(ctx, ctx.editor), "/api/github-app/oauth/start?return_to=//evil.example.com")
      assert redirected_to(conn, 303) == "/security"
    end

    test "start needs a login", _ctx do
      conn = get(build_conn(), "/api/github-app/oauth/start")
      assert conn.status in [302, 401, 403]
    end

    test "callback connects the account and returns to the page", ctx do
      github_app_fixture(ctx.tenant)

      Req.Test.stub(MetriOwl.ExternalHTTP, fn conn ->
        case conn.request_path do
          "/login/oauth/access_token" -> Req.Test.json(conn, %{"access_token" => "ghu_x", "expires_in" => 28_800})
          "/user" -> Req.Test.json(conn, %{"id" => 55, "login" => "edi"})
        end
      end)

      state = GithubUserAuth.create_state(ctx.tenant.id, ctx.editor.id, "/support")
      conn = get(login(ctx, ctx.editor), "/api/github-app/oauth/callback?code=c1&state=#{URI.encode_www_form(state)}")
      assert redirected_to(conn, 303) == "/support"
      assert Phoenix.Flash.get(conn.assigns.flash, :info) =~ "@edi"
      assert %{github_login: "edi"} = GithubUserAuth.connection(ctx.tenant.id, ctx.editor.id)
    end

    test "callback with the state of another member or a denied consent connects nothing", ctx do
      github_app_fixture(ctx.tenant)
      state = GithubUserAuth.create_state(ctx.tenant.id, ctx.admin.id, "/support")
      conn = get(login(ctx, ctx.editor), "/api/github-app/oauth/callback?code=c1&state=#{URI.encode_www_form(state)}")
      assert redirected_to(conn, 303) == "/security"
      assert is_nil(GithubUserAuth.connection(ctx.tenant.id, ctx.editor.id))

      state = GithubUserAuth.create_state(ctx.tenant.id, ctx.editor.id, "/support")

      conn =
        get(
          login(ctx, ctx.editor),
          "/api/github-app/oauth/callback?error=access_denied&state=#{URI.encode_www_form(state)}"
        )

      assert redirected_to(conn, 303) == "/support"
      assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "consent"
      assert is_nil(GithubUserAuth.connection(ctx.tenant.id, ctx.editor.id))
    end
  end

  describe "/security GitHub account" do
    test "hidden without a GitHub App", ctx do
      {:ok, view, _html} = live(login(ctx, ctx.editor), "/security")
      refute has_element?(view, "#github-account-section")
    end

    for theme <- ["light", "dark"], locale <- ["de", "en"] do
      test "connect link and disconnect (#{theme}, #{locale})", ctx do
        locale = unquote(locale)
        github_app_fixture(ctx.tenant)
        {:ok, view, html} = live(login(ctx, ctx.editor, theme: unquote(theme), locale: locale), "/security")
        assert html =~ if(locale == "de", do: "GitHub verbinden", else: "Connect GitHub")
        assert has_element?(view, ~s|a[href="/api/github-app/oauth/start?return_to=%2Fsecurity"]|)

        github_connection_fixture(ctx.tenant, ctx.editor, login: "edi-gh")
        {:ok, view, html} = live(login(ctx, ctx.editor, locale: locale), "/security")
        assert html =~ "@edi-gh"
        view |> element("#github-account-section button") |> render_click()
        assert is_nil(GithubUserAuth.connection(ctx.tenant.id, ctx.editor.id))
        refute render(view) =~ "@edi-gh"
      end
    end
  end
end
