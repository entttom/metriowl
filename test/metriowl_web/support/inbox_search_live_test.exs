defmodule MetriOwlWeb.Support.InboxSearchLiveTest do
  # "Suche und gemerkte Ansicht" of `support/team-inbox`: free-text search, the whole row opens the conversation and
  # a bare /support reopens the view the browser tab used last (hook SupportListMemory).
  use MetriOwlWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import MetriOwl.SupportFixtures

  alias MetriOwl.Support.{Inbox, Storage}

  setup %{conn: conn} do
    tenant = TestTenants.a()
    app = app_fixture(tenant, %{name: "Alpha App"})
    installation = installation_fixture(tenant, app)
    crash = conversation_fixture(tenant, app, installation, %{subject: "Crash on start"})
    message_fixture(tenant, crash, %{body: "It closes right away"})
    sync = conversation_fixture(tenant, app, installation, %{subject: "Question"})
    message_fixture(tenant, sync, %{body: "Does iCloud sync work offline?"})
    note = conversation_fixture(tenant, app, installation, %{subject: "Other"})
    message_fixture(tenant, note, %{body: "Hello"})
    message_fixture(tenant, note, %{body: "Known widget glitch", author_kind: "team", internal: true})

    issue =
      github_conversation_fixture(tenant, app, %{
        subject: "Dark mode",
        github_issue_number: 4711,
        github_author: "octo-user"
      })

    on_exit(fn -> File.rm_rf(Storage.root(tenant.id)) end)

    %{
      conn: conn,
      tenant: tenant,
      user: user_fixture(tenant, %{role: "viewer"}),
      crash: crash,
      sync: sync,
      note: note,
      issue: issue
    }
  end

  defp login(ctx, locale \\ "en") do
    ctx.conn
    |> log_in_user(ctx.tenant, ctx.user)
    |> put_req_cookie("metriowl_locale", locale)
  end

  defp ids(ctx, term) do
    ctx.tenant
    |> actor(ctx.user)
    |> Inbox.list(%{"q" => term})
    |> Enum.map(& &1.conversation.id)
    |> MapSet.new()
  end

  test "search covers subject, messages, internal notes, GitHub author and issue number", ctx do
    assert ids(ctx, "crash") == MapSet.new([ctx.crash.id])
    assert ids(ctx, "ICLOUD") == MapSet.new([ctx.sync.id])
    assert ids(ctx, "widget glitch") == MapSet.new([ctx.note.id])
    assert ids(ctx, "octo") == MapSet.new([ctx.issue.id])
    assert ids(ctx, "#4711") == MapSet.new([ctx.issue.id])
    assert ids(ctx, "4711") == MapSet.new([ctx.issue.id])
    assert ids(ctx, "100%") == MapSet.new()
    # one character is ignored: every conversation
    assert MapSet.size(ids(ctx, "c")) == 4
  end

  test "typing in the search patches the address and filters the list", ctx do
    {:ok, view, _} = live(login(ctx), "/support?unread=true")

    view |> form("#support-filters", %{"q" => "crash"}) |> render_change()

    assert_patch(view, "/support?q=crash&unread=true")
    assert has_element?(view, "#conversation-#{ctx.crash.id}")
    refute has_element?(view, "#conversation-#{ctx.sync.id}")
    assert has_element?(view, "#support-list-memory[data-query='q=crash&unread=true']")

    # the tabs keep the search
    assert has_element?(view, ".tab[href='/support?q=crash&status=open']")
  end

  for {locale, text} <- [{"de", "Keine Konversation passt zu „nothing“."}, {"en", "No conversation matches “nothing”."}] do
    test "empty search result names the search (#{locale})", ctx do
      {:ok, _view, html} = live(login(ctx, unquote(locale)), "/support?q=nothing")
      assert html =~ unquote(text)
    end
  end

  test "the whole row is covered by the link to the conversation", ctx do
    {:ok, view, _} = live(login(ctx), "/support")
    assert has_element?(view, "#conversation-#{ctx.crash.id} a.spRowLink[href='/support/#{ctx.crash.id}']")
  end

  test "a bare /support reopens the remembered view", ctx do
    {:ok, view, _} = live(login(ctx), "/support")
    assert has_element?(view, "#support-list-memory[data-restorable='1']")

    render_hook(view, "restore_view", %{"query" => "unread=true&q=crash&bogus=1"})

    assert_patch(view, "/support?q=crash&unread=true")
    assert has_element?(view, "#conversation-#{ctx.crash.id}")
    refute has_element?(view, "#conversation-#{ctx.sync.id}")
  end

  test "an explicit view is not replaced by the remembered one", ctx do
    {:ok, view, _} = live(login(ctx), "/support?status=open")
    refute has_element?(view, "#support-list-memory[data-restorable]")

    render_hook(view, "restore_view", %{"query" => "unread=true"})

    assert has_element?(view, ".tab.active", "Open")
  end

  test "the back link of a conversation leads to the bare inbox", ctx do
    {:ok, view, _} = live(login(ctx), "/support/#{ctx.crash.id}")
    assert has_element?(view, "a.pageBack[href='/support']")
  end
end
