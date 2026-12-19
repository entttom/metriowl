defmodule MetriOwl.Support.GitHubPurgeTest do
  # Change add-github-issues-inbox, task 10.2: the maintenance before a code rollback deletes the GitHub
  # conversations of one tenant and nothing else.
  use MetriOwl.DataCase, async: false

  require Ash.Query
  import MetriOwl.SupportFixtures

  alias MetriOwl.Support.{Conversation, GitHubIssues, GithubRepo, Message}
  alias MetriOwl.Tenancy

  defp count(resource, tenant),
    do: resource |> Ash.read!(Tenancy.system_opts(tenant.id)) |> length()

  test "deletes GitHub conversations, messages, switches and the built-in source of one tenant only" do
    a = TestTenants.a()
    b = TestTenants.b()

    for tenant <- [a, b] do
      app = app_fixture(tenant, %{github_repo: "acme/app-public"})
      github_repo_fixture(tenant, app, %{repo: "acme/app-public"})
      gh = github_conversation_fixture(tenant, app, %{github_issue_id: 1, github_issue_number: 1})
      message_fixture(tenant, gh, %{external_id: "issue:1", body: "GitHub"})
      in_app = conversation_fixture(tenant, app, installation_fixture(tenant, app))
      message_fixture(tenant, in_app, %{body: "In-app"})

      {:ok, _} = MetriOwl.Intelligence.FeedbackHub.ensure_system_source(tenant.id, app.id, "support_github")
    end

    assert {:ok, %{conversations: 1, repos: 1, feedback_sources: 1}} = GitHubIssues.purge_tenant(a.id)

    assert [%{channel: "in_app"}] = Ash.read!(Conversation, Tenancy.system_opts(a.id))
    assert [%{body: "In-app"}] = Ash.read!(Message, Tenancy.system_opts(a.id))
    assert count(GithubRepo, a) == 0
    assert count(GithubRepo, b) == 1
    assert b |> then(&Ash.read!(Conversation, Tenancy.system_opts(&1.id))) |> length() == 2

    assert [%{detail: detail}] =
             MetriOwl.Accounts.AuditLog
             |> Ash.Query.filter(event == "support.github_conversations_purged")
             |> Ash.read!(Tenancy.system_opts(a.id))

    assert detail =~ "conversations"

    # A second run finds nothing more.
    assert {:ok, %{conversations: 0, repos: 0, feedback_sources: 0}} = GitHubIssues.purge_tenant(a.id)
  end
end
