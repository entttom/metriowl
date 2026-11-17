defmodule ReviewRelay.Auth.AccessAuditTest do
  # src/lib/access.ts (roles, app access, graph filtering) and src/lib/audit.ts (actor labels, Telegram resolution).
  use ReviewRelay.DataCase, async: false

  alias ReviewRelay.Auth.{Access, EventLabels}

  setup do
    %{a: TestTenants.a()}
  end

  test "access: roles and accessible apps", %{a: a} do
    app1 = app_fixture(a)
    app2 = app_fixture(a)
    viewer = user_fixture(a, %{role: "viewer", access_all_apps: false})
    create!(a, ReviewRelay.Accounts.UserAppAccess, %{user_id: viewer.id, app_id: app1.id})

    assert Access.normalize_role("owner") == "viewer"
    assert Access.accessible_app_ids(a.id, viewer) == [app1.id]
    assert Access.user_can_access_app?(a.id, viewer, app1.id)
    refute Access.user_can_access_app?(a.id, viewer, app2.id)
    assert Access.accessible_app_ids(a.id, TestTenants.admin(a)) == :all
    refute Access.user_can_access_app?(a.id, %{viewer | enabled: false}, app1.id)
    refute Access.can_manage_settings?(viewer)
    refute Access.can_edit_reviews?(viewer)
  end

  test "access: the knowledge graph drops nodes of inaccessible apps and their edges", %{a: a} do
    viewer = user_fixture(a, %{role: "viewer", access_all_apps: false})
    actor = %{actor(a, viewer) | app_ids: ["app-a"]}

    graph = %{
      root: %{id: "root"},
      nodes: [%{id: "root"}, %{id: "a", app_id: "app-a"}, %{id: "b", app_id: "app-b"}],
      edges: [%{from_node_id: "root", to_node_id: "a"}, %{from_node_id: "root", to_node_id: "b"}]
    }

    filtered = Access.filter_graph_for_actor(graph, actor)
    assert Enum.map(filtered.nodes, & &1.id) == ["root", "a"]
    assert filtered.edges == [%{from_node_id: "root", to_node_id: "a"}]
  end

  test "audit: actor labels and Telegram user resolution", %{a: a} do
    user = user_fixture(a, %{telegram_user_id: "4242"})
    {:ok, entry} = ReviewRelay.Audit.log(a.id, "review.snoozed", actor: "telegram:4242", detail: %{x: 1})
    assert entry.user_id == user.id
    assert entry.detail == ~s({"x":1})
    {:ok, web} = ReviewRelay.Audit.log(a.id, "user.updated", actor: actor(a, user))
    assert web.actor == "web:#{user.email}"
  end

  test "activity labels: known events, fallbacks and categories" do
    assert EventLabels.event_label("user.login", "de") == "Anmeldung"
    assert EventLabels.event_label("user.login", "en") == "Sign in"
    assert EventLabels.event_label("backup.something_new", "en") == "Backup · Something new"
    assert EventLabels.entity_label(nil, "de") == "—"
    assert EventLabels.category("api_token.created") == "account"
    assert EventLabels.category("incident.created") == "intelligence"
    assert EventLabels.category("review.snoozed") == "reviews"
    assert EventLabels.category("debug.run") == "system"
    assert EventLabels.category("smtp.saved") == "settings"
  end

  test "every audit event written in lib/ has its own label" do
    events =
      Path.wildcard("lib/**/*.ex")
      |> Enum.flat_map(fn file ->
        # direct `Audit.log(tenant, "event", …)` calls and the areas' `audit(…, "event", …)` wrappers (server events
        # of `ControlAudit` have their own log)
        ~r/(?:(?<!Control)Audit\.log|(?<![\w.])audit)\(\s*[^"()]*?"([a-z_]+\.[a-z_.]+)"/
        |> Regex.scan(File.read!(file), capture: :all_but_first)
        |> List.flatten()
      end)
      |> Enum.uniq()

    assert length(events) > 50
    assert Enum.reject(events, &EventLabels.known?/1) == []
  end
end
