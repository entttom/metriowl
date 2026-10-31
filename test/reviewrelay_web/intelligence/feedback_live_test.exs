defmodule ReviewRelayWeb.FeedbackLiveTest do
  # /feedback (src/app/feedback/page.tsx, FeedbackInbox.tsx, FeatureRequests.tsx) and the /api/feedback role rules.
  use ReviewRelayWeb.ConnCase, async: false

  import ReviewRelay.IntelligenceFixtures
  import Ecto.Query

  alias ReviewRelay.Intelligence.FeedbackHub

  setup do
    tenant = TestTenants.a()
    app_a = app_fixture(tenant, %{name: "Alpha App"})
    app_b = app_fixture(tenant, %{name: "Beta App"})
    %{tenant: tenant, admin: TestTenants.admin(tenant), app_a: app_a, app_b: app_b}
  end

  defp feedback(tenant, app, title) do
    {:ok, source_id} =
      FeedbackHub.save_feedback_source(
        tenant.id,
        %{name: "Support #{app.name}", kind: "support", app_id: app.id},
        "test"
      )

    {:ok, id} =
      FeedbackHub.add_manual_feedback(
        tenant.id,
        %{source_id: source_id, title: title, body: "Body of #{title}"},
        "test"
      )

    id
  end

  defp status(tenant, id),
    do: sql_one(tenant, from(f in "feedback_items", where: f.id == ^id, select: f.status))

  test "inbox and feature-request tab render for an admin", %{conn: conn, tenant: tenant, admin: admin, app_a: app} do
    feedback(tenant, app, "Dark mode please")

    create!(tenant, ReviewRelay.Intelligence.FeatureRequest, %{
      app_id: app.id,
      request_key: "dark-mode",
      title: "Dark mode",
      summary: "Feature-Wunsch",
      review_count: 4,
      demand_score: 72.0
    })

    {:ok, view, html} = conn |> log_in_user(tenant, admin) |> live("/feedback")
    assert html =~ "Dark mode please"
    assert html =~ "Support Alpha App"

    html = view |> element("a.tab", "Feature") |> render_click()
    assert html =~ "Dark mode"
    assert html =~ "fbSegmented"
  end

  test "admin adds a feedback source and manual feedback via the forms", %{
    conn: conn,
    tenant: tenant,
    admin: admin,
    app_a: app
  } do
    {:ok, view, _html} = conn |> log_in_user(tenant, admin) |> live("/feedback")

    html =
      view
      |> form("#sources form.ixFormGrid", %{
        "name" => "Website JSON",
        "appId" => app.id,
        "kind" => "other",
        "endpoint_url" => "https://feedback.example.com/items"
      })
      |> render_submit(%{"action" => "source_save"})

    assert html =~ "Website JSON"
    assert sql_one(tenant, from(s in "feedback_sources", where: s.name == "Website JSON", select: s.kind)) == "other"

    html =
      view
      |> form("#add-feedback form", %{
        "title" => "Login broken",
        "body" => "Cannot log in since update",
        "rating" => "2"
      })
      |> render_submit(%{"action" => "add"})

    assert html =~ "Login broken"
    assert sql_one(tenant, from(f in "feedback_items", where: f.title == "Login broken", select: f.rating)) == 2
  end

  test "status change and editor app restriction", %{conn: conn, tenant: tenant, app_a: app_a, app_b: app_b} do
    id_a = feedback(tenant, app_a, "Alpha feedback")
    feedback(tenant, app_b, "Beta feedback")
    editor = restricted_user(tenant, [app_a.id], %{role: "editor"})

    {:ok, view, html} = conn |> log_in_user(tenant, editor) |> live("/feedback")
    assert html =~ "Alpha feedback"
    refute html =~ "Beta feedback"

    render_submit(view, "intel", %{
      "endpoint" => "feedback",
      "action" => "status",
      "_id" => id_a,
      "status" => "resolved"
    })

    assert status(tenant, id_a) == "resolved"
  end

  test "editor cannot change feedback of an app outside their access", %{
    conn: conn,
    tenant: tenant,
    app_a: app_a,
    app_b: app_b
  } do
    id_b = feedback(tenant, app_b, "Beta feedback")
    editor = restricted_user(tenant, [app_a.id], %{role: "editor"})

    {:ok, view, _html} = conn |> log_in_user(tenant, editor) |> live("/feedback")

    html =
      render_submit(view, "intel", %{
        "endpoint" => "feedback",
        "action" => "status",
        "_id" => id_b,
        "status" => "ignored"
      })

    assert html =~ "You are not allowed to do this." or html =~ "Keine Berechtigung"
    assert status(tenant, id_b) == "new"
  end

  test "viewer gets the forbidden flash for a status change", %{conn: conn, tenant: tenant, app_a: app} do
    id = feedback(tenant, app, "Alpha feedback")
    viewer = user_fixture(tenant, %{role: "viewer"})

    {:ok, view, html} = conn |> log_in_user(tenant, viewer) |> live("/feedback")
    refute html =~ "Add feedback manually"

    html =
      render_submit(view, "intel", %{
        "endpoint" => "feedback",
        "action" => "status",
        "_id" => id,
        "status" => "resolved"
      })

    assert html =~ "Keine Berechtigung für diese Aktion." or html =~ "You are not allowed to do this."
    assert status(tenant, id) == "new"
  end

  test "status filter patches the URL", %{conn: conn, tenant: tenant, admin: admin, app_a: app} do
    feedback(tenant, app, "Alpha feedback")
    {:ok, view, _html} = conn |> log_in_user(tenant, admin) |> live("/feedback")

    view |> form("form.fbFilterPanel", %{"status" => "resolved"}) |> render_submit()
    assert_patch(view, "/feedback?status=resolved")
    refute render(view) =~ "Alpha feedback"
  end

  test "cross-tenant: tenant B admin does not see tenant A feedback", %{conn: conn, tenant: tenant, app_a: app} do
    feedback(tenant, app, "Secret tenant A feedback")
    tenant_b = TestTenants.b()

    {:ok, _view, html} = conn |> log_in_user(tenant_b, TestTenants.admin(tenant_b)) |> live("/feedback")
    refute html =~ "Secret tenant A feedback"
  end
end
