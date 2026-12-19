defmodule MetriOwl.Support.GithubSchemaTest do
  # Change add-github-issues-inbox, group 1: channel and issue columns, external ids of messages, the repositories
  # switched on for the inbox, the GitHub user connections and the new secrets of the GitHub App.
  use MetriOwl.DataCase, async: false

  import MetriOwl.SupportFixtures
  import MetriOwl.SettingsFixtures

  alias MetriOwl.Intelligence.FeedbackHub
  alias MetriOwl.Settings.{GithubAppConfig, GithubUserConnection}
  alias MetriOwl.Support.{Conversation, GithubRepo}
  alias MetriOwl.Tenancy

  defp system(tenant), do: Tenancy.system_opts(tenant.id)

  defp insert_raw(tenant, sql, params) do
    MetriOwl.Repo.query(String.replace(sql, "$schema", Tenancy.prefix(tenant.id)), params)
  end

  describe "support_conversations (1.1)" do
    test "existing in-app conversations get channel in_app, GitHub conversations need no installation" do
      tenant = TestTenants.a()
      app = app_fixture(tenant)
      inst = installation_fixture(tenant, app)

      assert %{channel: "in_app", github_labels: []} = conversation_fixture(tenant, app, inst)

      assert %{channel: "github", installation_ref: nil, github_state: "open"} =
               github_conversation_fixture(tenant, app, %{github_labels: ["bug"]})
    end

    test "the database rejects a GitHub conversation without issue columns and an in-app one without installation" do
      tenant = TestTenants.a()
      app = app_fixture(tenant)

      assert {:error, %Postgrex.Error{postgres: %{constraint: "support_conversations_channel_check"}}} =
               insert_raw(
                 tenant,
                 "INSERT INTO $schema.support_conversations (app_id, channel, category) VALUES ($1, 'github', 'bug')",
                 [app.id]
               )

      assert {:error, %Postgrex.Error{postgres: %{constraint: "support_conversations_channel_check"}}} =
               insert_raw(
                 tenant,
                 "INSERT INTO $schema.support_conversations (app_id, channel, category) VALUES ($1, 'in_app', 'bug')",
                 [app.id]
               )

      assert {:error, %Postgrex.Error{postgres: %{constraint: "support_conversations_channel_check"}}} =
               insert_raw(
                 tenant,
                 "INSERT INTO $schema.support_conversations (app_id, channel, category, github_repo, github_issue_id, " <>
                   "github_issue_number, github_state) VALUES ($1, 'github', 'bug', 'a/b', 1, 1, 'merged')",
                 [app.id]
               )
    end

    test "one conversation per GitHub issue, messages unique per external id" do
      tenant = TestTenants.a()
      app = app_fixture(tenant)
      conversation = github_conversation_fixture(tenant, app, %{github_issue_id: 424_242})

      assert_raise Ash.Error.Invalid, fn -> github_conversation_fixture(tenant, app, %{github_issue_id: 424_242}) end

      message_fixture(tenant, conversation, %{external_id: "comment:1", external_author: "octo"})

      assert_raise Ash.Error.Invalid, fn ->
        message_fixture(tenant, conversation, %{external_id: "comment:1", external_author: "octo"})
      end

      # messages without external id (in-app) stay unlimited
      message_fixture(tenant, conversation)
      message_fixture(tenant, conversation)
    end

    test "a user comment on a closed GitHub issue is unread even without a read state" do
      tenant = TestTenants.a()
      app = app_fixture(tenant)
      actor = member_actor(tenant, "editor")
      inst = installation_fixture(tenant, app)

      resolved_github = github_conversation_fixture(tenant, app, %{status: "resolved", github_state: "closed"})
      message_fixture(tenant, resolved_github, %{external_id: "comment:9"})
      resolved_in_app = conversation_fixture(tenant, app, inst, %{status: "resolved"})
      message_fixture(tenant, resolved_in_app)

      unread =
        Conversation
        |> Ash.Query.load(:unread)
        |> Ash.read!(Tenancy.opts(actor))
        |> Map.new(&{&1.id, &1.unread})

      assert unread[resolved_github.id] == true
      assert unread[resolved_in_app.id] == false
    end
  end

  describe "support_github_repos (1.2)" do
    test "a repository is switched on for at most one app" do
      tenant = TestTenants.a()
      app = app_fixture(tenant)
      other = app_fixture(tenant)

      github_repo_fixture(tenant, app, %{repo: "acme/shared"})
      assert_raise Ash.Error.Invalid, fn -> github_repo_fixture(tenant, other, %{repo: "acme/shared"}) end
    end

    test "members read, only admins write, other tenants see nothing" do
      a = TestTenants.a()
      b = TestTenants.b()
      app = app_fixture(a)
      row = github_repo_fixture(a, app)

      editor = member_actor(a, "editor")
      admin = admin_actor(a)
      assert [%{repo: "acme/app-public"}] = Ash.read!(GithubRepo, Tenancy.opts(editor))

      assert {:error, %Ash.Error.Forbidden{}} =
               row |> Ash.Changeset.for_update(:update, %{enabled: false}) |> Ash.update(Tenancy.opts(editor))

      assert {:ok, %{enabled: false}} =
               row |> Ash.Changeset.for_update(:update, %{enabled: false}) |> Ash.update(Tenancy.opts(admin))

      restricted = restricted_actor(a, "viewer", [app_fixture(a)])
      assert [] = Ash.read!(GithubRepo, Tenancy.opts(restricted))

      assert [] = Ash.read!(GithubRepo, Tenancy.opts(admin_actor(b)))
      assert [] = Ash.read!(GithubRepo, system(b))
    end

    test "rows go with the app" do
      tenant = TestTenants.a()
      app = app_fixture(tenant)
      github_repo_fixture(tenant, app)
      Ash.destroy!(app, system(tenant))
      assert [] = Ash.read!(GithubRepo, system(tenant))
    end
  end

  describe "github_user_connections (1.3)" do
    test "a member sees and removes only the own connection, tokens only for the system actor" do
      tenant = TestTenants.a()
      me = user_fixture(tenant, %{role: "editor"})
      other = user_fixture(tenant, %{role: "admin"})
      mine = github_connection_fixture(tenant, me, %{login: "me-gh", github_user_id: 1})
      github_connection_fixture(tenant, other, %{login: "other-gh", github_user_id: 2})

      assert [row] = Ash.read!(GithubUserConnection, as(tenant, me))
      assert row.github_login == "me-gh"
      assert %Ash.ForbiddenField{} = row.access_token_encrypted
      assert %Ash.ForbiddenField{} = row.refresh_token_encrypted

      # an admin does not see the connections of others either
      assert [%{github_login: "other-gh"}] = Ash.read!(GithubUserConnection, as(tenant, other))

      assert {:error, %Ash.Error.Forbidden{}} =
               GithubUserConnection
               |> Ash.Changeset.for_create(:create, %{
                 user_id: me.id,
                 github_user_id: 3,
                 github_login: "x",
                 access_token_encrypted: "x"
               })
               |> Ash.create(as(tenant, me))

      assert :ok = Ash.destroy(mine, as(tenant, me))
      assert [%{github_login: "other-gh"}] = Ash.read!(GithubUserConnection, system(tenant))

      assert {:ok, "ghu_access"} =
               MetriOwl.Crypto.decrypt_secret(
                 tenant.id,
                 hd(Ash.read!(GithubUserConnection, system(tenant))).access_token_encrypted
               )
    end

    test "one connection per member, tokens never in inspect, other tenants see nothing" do
      a = TestTenants.a()
      user = user_fixture(a)
      row = github_connection_fixture(a, user)
      assert_raise Ash.Error.Invalid, fn -> github_connection_fixture(a, user) end

      refute inspect(row) =~ "v2t."
      assert [] = Ash.read!(GithubUserConnection, system(TestTenants.b()))
    end
  end

  describe "github_app_config and feedback sources (1.4)" do
    test "client and webhook secrets are stored encrypted and hidden from non-admins" do
      tenant = TestTenants.a()
      github_app_fixture(tenant)

      [config] = Ash.read!(GithubAppConfig, system(tenant))
      assert {:ok, "webhook-secret-1"} = MetriOwl.Crypto.decrypt_secret(tenant.id, config.webhook_secret_encrypted)
      assert {:ok, "client-secret-1"} = MetriOwl.Crypto.decrypt_secret(tenant.id, config.client_secret_encrypted)

      editor = member_actor(tenant, "editor")
      assert {:ok, []} = Ash.read(GithubAppConfig, Tenancy.opts(editor))
    end

    test "the system source kind support_github exists once per app" do
      tenant = TestTenants.a()
      app = app_fixture(tenant)

      assert {:ok, id} = FeedbackHub.ensure_system_source(tenant.id, app.id, "support_github")
      assert {:ok, ^id} = FeedbackHub.ensure_system_source(tenant.id, app.id, "support_github")
      assert {:ok, other} = FeedbackHub.ensure_system_source(tenant.id, app.id, "in_app")
      refute other == id
    end
  end
end
