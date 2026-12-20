defmodule MetriOwlWeb.Public.HomeSummaryAPITest do
  @moduledoc """
  `GET /api/v1/home/summary` (`home_summary_get`, tasks 10.4 and 10.5 of `add-mobile-app-foundation`): every scenario
  of the requirement "Kompakte Übersicht" over REST, `ETag`/304, two tenants crosswise and an upper bound for the
  database queries with 20 apps and 5000 reviews. The support block comes from a stand-in for
  `MetriOwl.Public.Contracts.support_summary/0`.
  """
  use MetriOwlWeb.ConnCase, async: false

  import MetriOwl.PublicFixtures
  import MetriOwl.ReviewsFixtures, only: [draft_fixture: 3]

  alias MetriOwl.{Repo, SalesIntelFixtures, Tenancy}

  defmodule SupportStub do
    @moduledoc false
    def home_summary(_actor, _app_id) do
      Process.get(:support_result, %{open: 1, unread: 1, top: []})
    end
  end

  setup do
    previous = Application.get_env(:metriowl, :public_contracts)
    Application.put_env(:metriowl, :public_contracts, Map.merge(previous || %{}, %{support_summary: SupportStub}))

    on_exit(fn ->
      if previous,
        do: Application.put_env(:metriowl, :public_contracts, previous),
        else: Application.delete_env(:metriowl, :public_contracts)
    end)

    a = TestTenants.a()
    b = TestTenants.b()
    app = app_fixture(a, %{name: "Summary App A", apple_id: "6450099401"})
    %{a: a, b: b, app: app, admin: TestTenants.admin(a), b_admin: TestTenants.admin(b)}
  end

  defp summary(tenant, token, query \\ "", headers \\ []) do
    conn = build_conn() |> api_headers(tenant, token)
    conn = Enum.reduce(headers, conn, fn {k, v}, c -> put_req_header(c, k, v) end)
    get(conn, "/api/v1/home/summary" <> query)
  end

  defp data(conn), do: json_response(conn, 200)["data"]

  describe "Kompakte Übersicht" do
    test "Vollständige Übersicht: all blocks and the time of creation", ctx do
      %{a: a, app: app, admin: admin} = ctx
      review = review_fixture(a, app, %{status: "awaiting_approval"})
      draft_fixture(a, review, %{status: "awaiting_approval", approval_requested_at: DateTime.utc_now()})
      source = SalesIntelFixtures.source!(a, %{sales_synced_through: Date.add(Date.utc_today(), -3)})
      from = Date.add(Date.utc_today(), -20)
      SalesIntelFixtures.sales_series(a, source, app, from, Date.add(Date.utc_today(), -3), 2)

      Process.put(:support_result, %{
        open: 3,
        unread: 1,
        top: [%{id: "conv-1", app_id: app.id, preview: "Frage", at: DateTime.utc_now()}]
      })

      body = a |> summary(full_token(a, admin)) |> data()

      assert ~w(approvals generatedAt rating reviews sales support) -- Map.keys(body) == []
      assert {:ok, _, _} = DateTime.from_iso8601(body["generatedAt"])
      assert %{"open" => 1, "top" => [%{"kind" => "review", "appId" => app_id}]} = body["reviews"]
      assert app_id == app.id
      assert %{"pending" => 1, "top" => [%{"kind" => "approval", "reviewId" => review_id}]} = body["approvals"]
      assert review_id == review.id

      assert %{"open" => 3, "unread" => 1, "top" => [%{"id" => "conv-1", "appName" => "Summary App A"}]} =
               body["support"]

      assert %{"days" => 30, "trend" => trend} = body["rating"]
      assert length(trend) == 14
      assert %{"amountsWithheld" => false, "earnings" => %{"currency" => _, "trend" => money}} = body["sales"]
      assert length(money) == 14
    end

    test "Ohne Finanzzugriff: units but no amount, amountsWithheld, the other blocks are there", ctx do
      %{a: a, app: app} = ctx
      editor = user_fixture(a, role: "editor")
      source = SalesIntelFixtures.source!(a, %{sales_synced_through: Date.add(Date.utc_today(), -2)})

      SalesIntelFixtures.sales_series(
        a,
        source,
        app,
        Date.add(Date.utc_today(), -20),
        Date.add(Date.utc_today(), -2),
        2
      )

      token = api_token(a, editor, ["reviews:read", "support:read", "sales:read"])

      conn = summary(a, token)
      body = data(conn)
      assert ~w(rating reviews sales support) -- Map.keys(body) == []
      refute Map.has_key?(body, "approvals")

      sales = body["sales"]
      assert sales["amountsWithheld"] == true
      assert length(sales["trend"]) == 14 and Enum.all?(sales["trend"], &is_integer(&1["unitsSold"]))
      assert MetriOwl.SalesAPIFixtures.money_in(sales) == []
      refute conn.resp_body =~ "earnings" or conn.resp_body =~ "proceeds"
    end

    test "Token ohne Support-Berechtigung: no support block, still 200", ctx do
      %{a: a, admin: admin} = ctx
      token = api_token(a, admin, ["reviews:read", "sales:read"])
      body = a |> summary(token) |> data()
      refute Map.has_key?(body, "support")
      assert Map.has_key?(body, "reviews")

      # Without any block permission the answer is only the time of creation.
      body = a |> summary(api_token(a, admin, ["analytics:read"])) |> data()
      assert %{"generatedAt" => _} = body
      assert Map.keys(body) -- ["generatedAt", "appId"] == []
    end

    test "Dringendste Einträge: five assigned reviews, the first three in work-queue order", ctx do
      %{a: a, app: app} = ctx
      editor = user_fixture(a, role: "editor")

      reviews =
        for hours <- 1..5 do
          created = DateTime.add(DateTime.utc_now(), -hours * 3600, :second)

          review_fixture(a, app, %{
            assigned_user_id: editor.id,
            apple_created_at: created,
            rating: hours,
            body: "Text #{hours}"
          })
        end

      body = a |> summary(api_token(a, editor, ["reviews:read"])) |> data()
      assert %{"mine" => 5, "topScope" => "mine", "top" => top} = body["reviews"]
      assert Enum.map(top, & &1["id"]) == reviews |> Enum.take(3) |> Enum.map(& &1.id)

      assert [%{"appId" => app_id, "appName" => "Summary App A", "rating" => 1, "preview" => "Text 1", "at" => _} | _] =
               top

      assert app_id == app.id
    end

    test "Freigaben ohne Freigaberecht: no approvals block", ctx do
      %{a: a, app: app, admin: admin} = ctx
      review = review_fixture(a, app, %{status: "awaiting_approval"})
      draft_fixture(a, review, %{status: "awaiting_approval", approval_requested_at: DateTime.utc_now()})
      editor = user_fixture(a, role: "editor")

      refute a
             |> summary(api_token(a, editor, ["reviews:read", "reviews:publish"]))
             |> data()
             |> Map.has_key?("approvals")

      refute a |> summary(api_token(a, admin, ["reviews:read"])) |> data() |> Map.has_key?("approvals")

      assert %{"pending" => 1} =
               a |> summary(api_token(a, admin, ["reviews:publish"])) |> data() |> Map.get("approvals")
    end

    test "Unveränderter Stand: If-None-Match with the last ETag answers 304 without content", ctx do
      %{a: a, app: app, admin: admin} = ctx
      token = api_token(a, admin, ["reviews:read"])
      review_fixture(a, app)

      first = summary(a, token)
      assert first.status == 200
      [tag] = get_resp_header(first, "etag")
      assert get_resp_header(first, "cache-control") == ["no-store"]

      # Same state, later call: same tag although generatedAt moved on.
      second = summary(a, token)
      assert get_resp_header(second, "etag") == [tag]

      not_modified = summary(a, token, "", [{"if-none-match", tag}])
      assert not_modified.status == 304 and not_modified.resp_body == ""
      assert get_resp_header(not_modified, "etag") == [tag]
      assert summary(a, token, "", [{"if-none-match", "W/" <> tag <> ", \"other\""}]).status == 304

      review_fixture(a, app)
      changed = summary(a, token, "", [{"if-none-match", tag}])
      assert changed.status == 200
      refute get_resp_header(changed, "etag") == [tag]
      assert data(changed)["reviews"]["open"] == 2
    end

    test "app_id restricts the overview; an app without access is 404", ctx do
      %{a: a, app: app, admin: admin} = ctx
      other = app_fixture(a, %{name: "Other"})
      review_fixture(a, app)
      review_fixture(a, other)
      token = api_token(a, admin, ["reviews:read"])

      assert %{"appId" => app_id, "reviews" => %{"open" => 1}} = a |> summary(token, "?app_id=#{other.id}") |> data()
      assert app_id == other.id
      assert %{"error" => "not_found"} = a |> summary(token, "?app_id=unknown") |> json_response(404)
    end
  end

  describe "Einstellbare kompakte Übersicht" do
    test "Mehrere Apps and widget settings in the query string", ctx do
      %{a: a, app: app, admin: admin} = ctx
      other = app_fixture(a, %{name: "Other"})
      third = app_fixture(a, %{name: "Third"})
      for target <- [app, other, third], do: review_fixture(a, target)
      token = api_token(a, admin, ["reviews:read", "sales:read"])

      query =
        "?app_ids=#{app.id},#{other.id}&rating_days=90&top_scope=open&top_limit=5&figure_metric=downloads&figure_period=30d"

      body = a |> summary(token, query) |> data()

      assert %{"reviews" => %{"open" => 2, "topScope" => "open"}, "rating" => %{"days" => 90}} = body
      assert Enum.sort(body["appIds"]) == Enum.sort([app.id, other.id])
      assert %{"metric" => "downloads", "period" => "30d", "money" => false} = body["figure"]
      assert length(body["figure"]["trend"]) == 30
    end

    test "invalid settings are input errors; an app of app_ids without access is 404", ctx do
      %{a: a, app: app, admin: admin} = ctx
      token = api_token(a, admin, ["reviews:read", "sales:read"])

      for query <- ["?rating_days=45", "?top_limit=7", "?figure_metric=profit", "?figure_period=2d", "?top_scope=x"] do
        conn = summary(a, token, query)
        assert conn.status in [400, 422], query
      end

      assert %{"error" => "not_found"} = a |> summary(token, "?app_ids=#{app.id},unknown") |> json_response(404)
    end
  end

  test "MCP: the same overview as the tool home_summary_get", ctx do
    %{a: a, app: app, admin: admin} = ctx
    review_fixture(a, app)
    # The MCP endpoint itself needs analytics:read.
    token = api_token(a, admin, ["analytics:read", "reviews:read"])

    answer = MetriOwl.SalesAPIFixtures.mcp_call(a, token, "home_summary_get", %{app_id: app.id})
    assert %{"result" => %{"structuredContent" => %{"data" => %{"reviews" => %{"open" => 1}}}}} = answer
  end

  describe "two tenants" do
    test "a token of tenant B never sees data of tenant A", ctx do
      %{a: a, b: b, app: app, b_admin: b_admin} = ctx
      review = review_fixture(a, app, %{body: "Secret A text"})
      token = full_token(b, b_admin)

      conn = summary(b, token)
      assert conn.status == 200
      refute conn.resp_body =~ review.id or conn.resp_body =~ app.id or conn.resp_body =~ "Secret A text"
      assert data(conn)["reviews"]["open"] == 0

      assert summary(b, token, "?app_id=#{app.id}").status == 404
    end

    test "a user restricted to some apps never sees the others", ctx do
      %{a: a, app: app} = ctx
      hidden = app_fixture(a, %{name: "Hidden App"})
      review_fixture(a, hidden, %{body: "Hidden text"})
      review_fixture(a, app, %{body: "Visible text"})

      user = user_fixture(a, role: "editor", access_all_apps: false)
      MetriOwl.ReviewsFixtures.grant_app(a, user, app)

      Process.put(:support_result, %{
        open: 2,
        unread: 2,
        top: [%{id: "c-hidden", app_id: hidden.id, preview: "Hidden support", at: DateTime.utc_now()}]
      })

      conn = summary(a, api_token(a, user, ["reviews:read", "support:read"]))
      assert %{"reviews" => %{"open" => 1}, "support" => %{"top" => []}} = data(conn)
      refute conn.resp_body =~ "Hidden"
      assert summary(a, api_token(a, user, ["reviews:read"]), "?app_id=#{hidden.id}").status == 404
    end
  end

  describe "response time (10.5)" do
    @tag timeout: 120_000
    test "20 apps and 5000 reviews: a fixed upper bound of database queries", ctx do
      %{a: a, admin: admin} = ctx
      apps = for n <- 1..20, do: app_fixture(a, %{name: "Load #{n}"})
      now = NaiveDateTime.utc_now()

      rows =
        for {app, i} <- Enum.with_index(apps), n <- 1..250 do
          k = i * 250 + n

          %{
            id: Ecto.UUID.generate(),
            app_id: app.id,
            apple_review_id: "load-#{k}",
            rating: rem(k, 5) + 1,
            title: "Title #{k}",
            body: "Body #{k}",
            status: Enum.at(~w(new notified published no_reply), rem(k, 4)),
            source: "app_store",
            apple_created_at: NaiveDateTime.add(now, -rem(k, 60) * 86_400, :second),
            sla_due_at: NaiveDateTime.add(now, (rem(k, 7) - 3) * 3600, :second),
            created_at: now,
            updated_at: now
          }
        end

      rows |> Enum.chunk_every(1000) |> Enum.each(&Repo.insert_all("reviews", &1, prefix: Tenancy.prefix(a.id)))
      token = full_token(a, admin)

      counter = :counters.new(1, [])
      handler = "home-summary-queries-#{System.unique_integer([:positive])}"
      pid = self()

      :telemetry.attach(
        handler,
        [:metri_owl, :repo, :query],
        fn _event, _measurements, _meta, _config -> if self() == pid, do: :counters.add(counter, 1, 1) end,
        nil
      )

      started = System.monotonic_time(:millisecond)
      body = a |> summary(token) |> data()
      elapsed = System.monotonic_time(:millisecond) - started
      :telemetry.detach(handler)

      queries = :counters.get(counter, 1)
      assert body["reviews"]["open"] == 2500
      assert body["rating"]["count"] > 0

      # Every block reads in a fixed number of queries, independent of the number of apps and reviews (measured 55
      # including authentication, permission matrix and the transactions of the sales reads).
      assert queries <= 60, "#{queries} queries"
      assert elapsed < 10_000, "#{elapsed} ms"
    end
  end

  describe "support block with the real support area" do
    test "Inbox.home_summary/2 fills the block: unread of the user, nothing of blocked installations", ctx do
      %{a: a, b: b, app: app, admin: admin, b_admin: b_admin} = ctx
      Application.delete_env(:metriowl, :public_contracts)
      on_exit(fn -> File.rm_rf(MetriOwl.Support.Storage.root(a.id)) end)

      installation = MetriOwl.SupportFixtures.installation_fixture(a, app)
      conversation = MetriOwl.SupportFixtures.conversation_fixture(a, app, installation)
      MetriOwl.SupportFixtures.message_fixture(a, conversation, %{body: "Need help with the export"})

      blocked = MetriOwl.SupportFixtures.installation_fixture(a, app, %{blocked_at: DateTime.utc_now()})
      hidden = MetriOwl.SupportFixtures.conversation_fixture(a, app, blocked, %{hidden: true})
      MetriOwl.SupportFixtures.message_fixture(a, hidden, %{body: "secret spam", hidden: true})

      conn = summary(a, full_token(a, admin))
      body = data(conn)
      assert %{"open" => 1, "unread" => 1, "top" => [top]} = body["support"]
      assert top["id"] == conversation.id and top["appId"] == app.id
      assert top["preview"] =~ "Need help"
      refute conn.resp_body =~ "secret spam"

      # The other tenant sees none of it.
      assert %{"open" => 0, "unread" => 0, "top" => []} = data(summary(b, full_token(b, b_admin)))["support"]
    end
  end
end
