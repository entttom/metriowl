defmodule MetriOwlWeb.Support.ReadStateLiveTest do
  # Task 9.5 of `add-mobile-app-foundation`: read state in the web inbox ("Lesestand je Teammitglied", "Ungelesene im
  # Posteingang" of `support/team-inbox`), rendered in both themes and both languages.
  use MetriOwlWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import MetriOwl.SupportFixtures

  alias MetriOwl.Support.{Events, Inbox, Storage}

  setup %{conn: conn} do
    tenant = TestTenants.a()
    app = app_fixture(tenant, %{name: "Alpha App"})
    installation = installation_fixture(tenant, app)
    conversation = conversation_fixture(tenant, app, installation, %{subject: "Crash on start"})
    message_fixture(tenant, conversation, %{body: "The app crashes at launch"})
    read = conversation_fixture(tenant, app, installation, %{subject: "Already read"})
    message_fixture(tenant, read, %{body: "Old question"})
    on_exit(fn -> File.rm_rf(Storage.root(tenant.id)) end)

    users = %{editor: user_fixture(tenant, %{role: "editor"}), viewer: user_fixture(tenant, %{role: "viewer"})}
    :ok = Inbox.mark_read(actor(tenant, users.viewer), read.id)

    %{conn: conn, tenant: tenant, app: app, conversation: conversation, read: read, users: users}
  end

  defp login(ctx, role, opts \\ []) do
    ctx.conn
    |> log_in_user(ctx.tenant, ctx.users[role])
    |> put_req_cookie("metriowl_locale", Keyword.get(opts, :locale, "en"))
    |> put_req_cookie("metriowl_theme", Keyword.get(opts, :theme, "light"))
  end

  defp unread?(ctx, role, id) do
    ctx.tenant |> actor(ctx.users[role]) |> Inbox.get(id) |> elem(1) |> Map.fetch!(:conversation) |> Map.get(:unread)
  end

  for theme <- ["light", "dark"], locale <- ["de", "en"] do
    test "unread rows are highlighted with count and filter (#{theme}, #{locale})", ctx do
      locale = unquote(locale)
      {:ok, view, html} = live(login(ctx, :viewer, locale: locale, theme: unquote(theme)), "/support")

      {unread, count, none} =
        if locale == "de",
          do: {"Ungelesen", "1 ungelesen", "Du hast alle Konversationen gelesen."},
          else: {"Unread", "1 unread", "You have read every conversation."}

      assert html =~ unread and html =~ count
      assert has_element?(view, "#conversation-#{ctx.conversation.id}.spUnread")
      refute has_element?(view, "#conversation-#{ctx.read.id}.spUnread")
      assert has_element?(view, "#conversation-#{ctx.read.id}")

      {:ok, filtered, _} = live(login(ctx, :viewer, locale: locale), "/support?unread=true")
      assert has_element?(filtered, "#conversation-#{ctx.conversation.id}")
      refute has_element?(filtered, "#conversation-#{ctx.read.id}")
      assert has_element?(filtered, ".tab.active", unread)

      :ok = Inbox.mark_read(actor(ctx.tenant, ctx.users.viewer), ctx.conversation.id)
      {:ok, _empty, html} = live(login(ctx, :viewer, locale: locale), "/support?unread=true")
      assert html =~ none
    end
  end

  test "opening a conversation marks it read for this member only, in web and API", ctx do
    assert unread?(ctx, :viewer, ctx.conversation.id)
    {:ok, _view, _html} = live(login(ctx, :viewer), "/support/#{ctx.conversation.id}")
    refute unread?(ctx, :viewer, ctx.conversation.id)
    assert unread?(ctx, :editor, ctx.conversation.id)

    {:ok, inbox, _} = live(login(ctx, :viewer), "/support")
    refute has_element?(inbox, "#conversation-#{ctx.conversation.id}.spUnread")
  end

  test "a reply marks it read for the author", ctx do
    {:ok, view, _} = live(login(ctx, :editor), "/support/#{ctx.read.id}")

    view
    |> form("#support-composer", %{"body" => "Please update"})
    |> render_submit()

    refute unread?(ctx, :editor, ctx.read.id)
  end

  test "a new user message highlights the row without reloading and the count rises", ctx do
    {:ok, view, _} = live(login(ctx, :viewer), "/support")
    refute has_element?(view, "#conversation-#{ctx.read.id}.spUnread")
    assert render(view) =~ "1 unread"

    message_fixture(ctx.tenant, ctx.read, %{body: "One more thing"})
    Events.broadcast(ctx.tenant.id, ctx.app.id, :message, ctx.read.id)

    assert has_element?(view, "#conversation-#{ctx.read.id}.spUnread")
    assert render(view) =~ "2 unread"
  end

  test "an update while the conversation is open keeps it read", ctx do
    {:ok, view, _} = live(login(ctx, :viewer), "/support/#{ctx.read.id}")
    message_fixture(ctx.tenant, ctx.read, %{body: "Live message"})
    Events.broadcast(ctx.tenant.id, ctx.app.id, :message, ctx.read.id)
    assert render(view) =~ "Live message"
    refute unread?(ctx, :viewer, ctx.read.id)
  end
end
