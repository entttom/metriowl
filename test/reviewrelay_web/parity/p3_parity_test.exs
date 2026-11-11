defmodule ReviewRelayWeb.Parity.P3ParityTest do
  # P3 findings of docs/reviews/parity-review.md (phase 4): small behaviour differences to the TS routes.
  use ReviewRelayWeb.ConnCase, async: false

  require Ash.Query
  import ReviewRelay.PublicFixtures

  alias ReviewRelay.Reviews.Workspace
  alias ReviewRelay.Telegram.Admin

  setup do
    tenant = TestTenants.a()
    admin = TestTenants.admin(tenant)
    %{tenant: tenant, admin: admin, conn: log_in_user(build_conn(), tenant, admin)}
  end

  test "mention count uses the notifyMentions pattern (an email address is no @mention)", %{tenant: tenant} do
    app = app_fixture(tenant)
    review = review_fixture(tenant, app)
    max = user_fixture(tenant, %{username: "max"})

    assert Workspace.mentioned_users(tenant.id, review, "mail@max please", "someone") == []
    assert [%{id: id}] = Workspace.mentioned_users(tenant.id, review, "bitte @Max prüfen", "someone")
    assert id == max.id
  end

  test "offline sync expectedVersion follows Number(): numeric strings count, other values are invalid" do
    assert Workspace.js_integer(3) == 3
    assert Workspace.js_integer("3") == 3
    assert Workspace.js_integer(" 4 ") == 4
    assert Workspace.js_integer("5.0") == 5
    assert Workspace.js_integer(2.0) == 2
    assert Workspace.js_integer(nil) == 0
    assert Workspace.js_integer("") == 0
    assert Workspace.js_integer("3.5") == nil
    assert Workspace.js_integer("abc") == nil
    assert Workspace.js_integer(%{}) == nil
  end

  describe "REST v1" do
    test "createdAt has milliseconds like the stored TS strings; an unparsable before compares as text", %{
      tenant: tenant,
      admin: admin
    } do
      app = app_fixture(tenant)

      for i <- 1..3,
          do:
            review_fixture(tenant, app, %{
              apple_created_at: DateTime.add(~U[2026-01-01 10:00:00.123456Z], i * 60, :second)
            })

      token = api_token(tenant, admin, ["reviews:read"])
      get_page = fn query -> build_conn() |> api_headers(tenant, token) |> get("/api/v1/reviews" <> query) end

      %{"data" => data} = json_response(get_page.(""), 200)
      assert length(data) == 3
      assert Enum.all?(data, &(&1["createdAt"] =~ ~r/^2026-01-01T10:0\d:00\.123Z$/))

      # TS: COALESCE(...) < 'garbage' as text → every ISO timestamp is smaller, all rows are returned
      assert %{"data" => all} = json_response(get_page.("?before=garbage"), 200)
      assert length(all) == 3
      assert %{"data" => []} = json_response(get_page.("?before=1999"), 200)

      # paging with the emitted cursor never skips rows that differ only in microseconds
      %{"data" => [_, _], "nextBefore" => cursor} = json_response(get_page.("?limit=2"), 200)
      assert %{"data" => [_last]} = json_response(get_page.("?limit=2&before=" <> URI.encode_www_form(cursor)), 200)
    end

    test "machine endpoints answer without content negotiation (no 406 for other Accept headers)" do
      conn = build_conn() |> put_req_header("accept", "text/html") |> get("/api/health")
      assert conn.status == 200
      assert %{"ok" => true} = Jason.decode!(conn.resp_body)
    end
  end

  test "a blank label description is stored as NULL (TS: trim() || null)", %{tenant: tenant, admin: admin} do
    actor = ReviewRelay.Fixtures.actor(tenant, admin)

    assert {:ok, label, _} =
             ReviewRelay.AI.Labels.create(actor, %{"name" => "Sync", "slug" => "sync-x", "description" => "  "})

    assert label.description == nil
  end

  test "activity log: a review without title links with its rating (JS `title || rating★`)", %{
    conn: conn,
    tenant: tenant,
    admin: admin
  } do
    app = app_fixture(tenant, %{name: "Linked App"})
    review = review_fixture(tenant, app, %{title: "", rating: 4})

    ReviewRelay.Audit.log(tenant.id, "review.note_added",
      entity_type: "review",
      entity_id: review.id,
      user_id: admin.id,
      actor: "web:admin"
    )

    {:ok, _view, html} = live(conn, "/activity")
    assert html =~ "Linked App · 4★"
  end

  test "tenant toggle audits the slug (TS detail: {slug})" do
    tenant = TestTenants.b()
    {:ok, _} = ReviewRelay.Tenants.set_enabled(tenant, false)

    [entry] =
      ReviewRelay.Control.ControlAuditLog
      |> Ash.Query.filter(action == "tenant.disabled" and tenant_id == ^tenant.id)
      |> Ash.read!(actor: ReviewRelay.Actor.system())

    assert Jason.decode!(entry.detail) == %{"slug" => "tenant-b"}
  end

  test "Telegram target update: a blank chat id is invalid and a blank bot is not found (TS update route)", %{
    tenant: tenant,
    admin: admin
  } do
    import ReviewRelay.Fixtures.NotificationsTelegram

    bot = bot_fixture(tenant)
    target = target_fixture(tenant, bot)
    actor = ReviewRelay.Fixtures.actor(tenant, admin)
    base = %{"targetId" => target.id, "botId" => bot.id, "name" => "Team", "chatId" => "-100", "enabled" => "1"}

    assert {:error, %{de: "Die Telegram-Chat-ID ist ungültig."}, _} =
             Admin.update_target(actor, Map.put(base, "chatId", ""))

    assert {:error, %{de: "Der ausgewählte Telegram-Bot wurde nicht gefunden."}, _} =
             Admin.update_target(actor, Map.put(base, "botId", ""))

    assert {:ok, _, _} = Admin.update_target(actor, base)
  end

  # A patch never clears typed input, so a successful create tells the browser which form to empty
  # (`ReviewRelayWeb.FormReset`, assets/js/form_reset.js); a rejected one keeps the input.
  describe "create forms are emptied after a success" do
    test "templates and labels", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/templates")

      view |> form("#template-create-form", %{name: "", kind: "text", body: ""}) |> render_submit()
      refute_push_event(view, "form-reset", %{})

      view
      |> form("#template-create-form", %{name: "Dank", kind: "text", body: "Danke {{reviewer}}"})
      |> render_submit()

      assert_push_event(view, "form-reset", %{id: "template-create-form"})
      view |> form("#label-create-form", %{name: "Sync", slug: "sync-reset"}) |> render_submit()
      assert_push_event(view, "form-reset", %{id: "label-create-form"})
    end

    test "escalation form of the review tools", %{conn: conn, tenant: tenant} do
      review = review_fixture(tenant, app_fixture(tenant))
      {:ok, view, _html} = live(conn, "/reviews/#{review.id}/tools")
      view |> form("#escalate-form", %{kind: "support", note: "Bitte prüfen"}) |> render_submit()
      assert_push_event(view, "form-reset", %{id: "escalate-form"})
    end
  end
end
