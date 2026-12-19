defmodule MetriOwl.Support.GithubScopeTest do
  # Change add-github-issues-inbox, task 2.1: everything that needs an installation leaves GitHub conversations alone.
  use MetriOwl.DataCase, async: false
  use Oban.Testing, repo: MetriOwl.Repo

  import MetriOwl.SupportFixtures

  alias MetriOwl.Support.{Inbox, Push, Retention, Team}
  alias MetriOwl.Tenancy

  setup do
    tenant = TestTenants.a()
    app = app_fixture(tenant)
    github = github_conversation_fixture(tenant, app, %{subject: "Login broken"})
    message_fixture(tenant, github, %{body: "Cannot log in", external_id: "issue:1", external_author: "octo"})
    %{tenant: tenant, app: app, github: github}
  end

  test "no push to app users for a reply in a GitHub conversation", %{tenant: tenant, github: github} do
    reply = message_fixture(tenant, github, %{author_kind: "team", external_id: "comment:2"})
    assert :ok = Push.enqueue_reply(tenant.id, github, reply)
    refute_enqueued(worker: MetriOwl.Workers.SupportPush)
  end

  test "the inbox lists GitHub conversations without installation and filters by channel", ctx do
    %{tenant: tenant, app: app, github: github} = ctx
    inst = installation_fixture(tenant, app)
    in_app = conversation_fixture(tenant, app, inst, %{subject: "In-app question"})
    message_fixture(tenant, in_app)
    actor = member_actor(tenant, "editor")

    ids = fn filters -> actor |> Inbox.list(filters) |> Enum.map(& &1.conversation.id) |> Enum.sort() end

    assert ids.(%{}) == Enum.sort([github.id, in_app.id])
    assert ids.(%{"channel" => "github"}) == [github.id]
    assert ids.(%{"channel" => "in_app"}) == [in_app.id]
    assert ids.(%{"channel" => "other"}) == Enum.sort([github.id, in_app.id])
    # the platform filter belongs to installations
    assert ids.(%{"platform" => "ios"}) == [in_app.id]

    assert [%{installation: nil, preview: "Cannot log in"}] = Inbox.list(actor, %{"channel" => "github"})
    assert %{open: 2} = Inbox.counts(actor, %{})
    assert %{open: 1} = Inbox.counts(actor, %{"channel" => "github"})
    assert {:ok, %{installation: nil, messages: [_]}} = Inbox.get(actor, github.id)
  end

  test "an app with a switched-on repository counts as support app", %{tenant: tenant} do
    app = app_fixture(tenant, %{name: "Only GitHub"})
    actor = member_actor(tenant, "viewer")
    refute Enum.any?(Inbox.support_apps(actor), &(&1.id == app.id))
    github_repo_fixture(tenant, app, %{repo: "acme/only-github"})
    assert Enum.any?(Inbox.support_apps(actor), &(&1.id == app.id))
  end

  test "blocking and erasing need an installation, ratings only count in-app", ctx do
    %{tenant: tenant, github: github} = ctx
    admin = member_actor(tenant, "admin")

    assert {:error, %MetriOwl.UserError{}} = Team.block(admin, github.installation_ref)
    assert {:error, %MetriOwl.UserError{}} = Team.erase_installation(admin, github.installation_ref)
    assert Inbox.ratings(admin) == %{}
  end

  test "retention deletes old GitHub conversations but keeps a feedback entry of a polled source", ctx do
    %{tenant: tenant, app: app} = ctx
    old = DateTime.add(DateTime.utc_now(), -400 * 86_400, :second)

    {:ok, source} =
      MetriOwl.Intelligence.FeedbackSource
      |> Ash.Changeset.for_create(:create, %{
        app_id: app.id,
        name: "GitHub",
        kind: "github_discussions",
        enabled: true,
        github_backfill_page: 1,
        github_backfill_complete: false
      })
      |> Ash.create(Tenancy.system_opts(tenant.id))

    {:ok, item} =
      MetriOwl.Intelligence.FeedbackItem
      |> Ash.Changeset.for_create(:create, %{
        source_id: source.id,
        app_id: app.id,
        external_id: "github:777",
        body: "x",
        status: "new"
      })
      |> Ash.create(Tenancy.system_opts(tenant.id))

    github_conversation_fixture(tenant, app, %{last_message_at: old, feedback_item_id: item.id})

    assert %{conversations: 1} = Retention.run(tenant.id)
    assert {:ok, %{}} = Ash.get(MetriOwl.Intelligence.FeedbackItem, item.id, Tenancy.system_opts(tenant.id))
  end
end
