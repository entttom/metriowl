defmodule ReviewRelayWeb.Public.V1APITest do
  @moduledoc """
  REST API `/api/v1/*` (ports the public-API checks of `src/scripts/review-regression-test.ts`: v1 cursor pagination
  with app filter, viewer note 403) plus the response shapes and status codes of the Node.js routes.
  """
  use ReviewRelayWeb.ConnCase, async: false

  require Ash.Query
  import ReviewRelay.PublicFixtures

  alias ReviewRelay.Accounts.{AuditLog, UserAppAccess}
  alias ReviewRelay.Reviews.{ReviewDraft, ReviewNote}

  defmodule GatePass do
    def run(_tenant_id, _review, _draft, _opts), do: {:ok, %{id: nil, status: "pass", issues: []}}
  end

  defmodule GateWarning do
    def run(_tenant_id, _review, _draft, _opts), do: {:ok, %{id: nil, status: "warning", issues: [%{code: "tone"}]}}
  end

  defmodule GateBlock do
    def run(_tenant_id, _review, _draft, _opts), do: {:ok, %{id: nil, status: "block", issues: [%{code: "claim"}]}}
  end

  # Same result shape as `ReviewRelay.Reviews.Publishing.publish_draft/5` (`state` = review status,
  # `store_state` = store response state); it writes nothing, so it only checks the controller's response mapping.
  defmodule PublishOK do
    def publish_draft(_tenant_id, _actor, _review_id, _draft_id, opts) do
      send(self(), {:published, opts})
      {:ok, %{state: "published", store_state: "PUBLISHED", response_id: "resp-1"}}
    end
  end

  defmodule PublishFails do
    def publish_draft(_tenant_id, _actor, _review_id, _draft_id, _opts),
      do: {:error, ReviewRelay.UserError.new("Store lehnt ab", "Store rejected the response")}
  end

  setup do
    put_contracts(%{})
    tenant = TestTenants.a()
    app_a = app_fixture(tenant, name: "A app")
    app_b = app_fixture(tenant, name: "B app")

    reviews =
      for i <- 0..11 do
        app = if i < 3, do: app_a, else: app_b
        day = if i < 3, do: 1 + min(i, 1), else: 20 + i
        {:ok, at, _} = DateTime.from_iso8601("2026-01-#{String.pad_leading("#{min(day, 31)}", 2, "0")}T00:00:00Z")
        review_fixture(tenant, app, rating: 3, status: "new", body: "body #{i}", apple_created_at: at)
      end

    viewer = user_fixture(tenant, role: "viewer", access_all_apps: false)
    create!(tenant, UserAppAccess, %{user_id: viewer.id, app_id: app_a.id})
    token = api_token(tenant, viewer, ["reviews:read", "notes:write", "analytics:read"])

    %{tenant: tenant, app_a: app_a, app_b: app_b, reviews: reviews, viewer: viewer, token: token}
  end

  defp get_api(conn, tenant, token, path), do: conn |> api_headers(tenant, token) |> get(path)

  defp post_json(conn, tenant, token, path, body) do
    conn
    |> api_headers(tenant, token)
    |> put_req_header("content-type", "application/json")
    |> post(path, Jason.encode!(body))
  end

  describe "authentication" do
    test "missing or wrong token is a 401 with WWW-Authenticate and no-store", %{conn: conn, tenant: tenant} do
      conn = get(conn, "/api/v1/reviews")
      assert conn.status == 401
      assert get_resp_header(conn, "www-authenticate") == ["Bearer"]
      assert get_resp_header(conn, "cache-control") == ["no-store"]

      assert json_response(conn, 401) == %{
               "error" => "unauthorized",
               "detail" => "A valid bearer token with scope reviews:read and X-ReviewRelay-Tenant header is required."
             }

      conn = build_conn() |> api_headers(tenant, "rr_wrong") |> get("/api/v1/analytics")
      assert json_response(conn, 401)["detail"] =~ "scope analytics:read"
    end

    test "token without the scope is rejected", %{conn: conn, tenant: tenant, token: token} do
      assert conn |> get_api(tenant, token, "/api/v1/incidents") |> json_response(401)
    end

    test "cross-tenant: a token of tenant A with the tenant header of B is rejected", %{conn: conn, token: token} do
      assert conn |> get_api(TestTenants.b(), token, "/api/v1/reviews") |> json_response(401)
    end

    test "revoked and expired tokens are rejected", %{conn: conn, tenant: tenant, viewer: viewer} do
      revoked = api_token(tenant, viewer, ["reviews:read"], revoked_at: DateTime.utc_now())
      expired = api_token(tenant, viewer, ["reviews:read"], expires_at: DateTime.add(DateTime.utc_now(), -60))
      assert conn |> get_api(tenant, revoked, "/api/v1/reviews") |> json_response(401)
      assert build_conn() |> get_api(tenant, expired, "/api/v1/reviews") |> json_response(401)
    end
  end

  describe "GET /api/v1/reviews" do
    test "review-regression: v1 reviews pagination is neither truncated nor leaked for an app-restricted user",
         %{conn: conn, tenant: tenant, token: token, app_a: app_a} do
      page = conn |> get_api(tenant, token, "/api/v1/reviews?limit=2") |> json_response(200)
      assert length(page["data"]) == 2
      assert Enum.all?(page["data"], &(&1["appId"] == app_a.id))
      assert is_binary(page["nextBefore"])
    end

    test "review-regression: v1 cursor pagination neither skips nor duplicates rows with equal timestamps",
         %{tenant: tenant, token: token} do
      ids =
        Enum.reduce_while(1..10, {[], nil}, fn _, {ids, cursor} ->
          query = if cursor, do: "&before=#{URI.encode_www_form(cursor)}", else: ""
          page = build_conn() |> get_api(tenant, token, "/api/v1/reviews?limit=1" <> query) |> json_response(200)
          ids = ids ++ Enum.map(page["data"], & &1["id"])
          if page["nextBefore"], do: {:cont, {ids, page["nextBefore"]}}, else: {:halt, {ids, nil}}
        end)
        |> elem(0)

      assert length(ids) == 3
      assert length(Enum.uniq(ids)) == 3
    end

    test "response shape, appId filter and inaccessible app", %{conn: conn, tenant: tenant, app_a: app_a, app_b: app_b} do
      admin = TestTenants.admin(tenant)
      token = api_token(tenant, admin, ["reviews:read"])

      page = conn |> get_api(tenant, token, "/api/v1/reviews?appId=#{app_b.id}&limit=500") |> json_response(200)
      assert length(page["data"]) == 9
      assert page["nextBefore"] == nil
      first = hd(page["data"])

      assert Map.keys(first) |> Enum.sort() ==
               ~w(appId appVersion body createdAt detectedLanguage externalReviewId id platform publishedResponse rating reviewer source spamState status territory title)

      dates = Enum.map(page["data"], & &1["createdAt"])
      assert dates == Enum.sort(dates, :desc)

      # A restricted token asking for another app gets an empty page, not an error.
      viewer = user_fixture(tenant, role: "viewer", access_all_apps: false)
      create!(tenant, UserAppAccess, %{user_id: viewer.id, app_id: app_a.id})
      restricted = api_token(tenant, viewer, ["reviews:read"])

      assert build_conn() |> get_api(tenant, restricted, "/api/v1/reviews?appId=#{app_b.id}") |> json_response(200) ==
               %{"data" => [], "nextBefore" => nil}

      assert build_conn() |> get_api(tenant, token, "/api/v1/reviews?source=google_play") |> json_response(200) ==
               %{"data" => [], "nextBefore" => nil}
    end

    test "a bare timestamp cursor keeps strict older-than semantics", %{conn: conn, tenant: tenant, token: token} do
      page = conn |> get_api(tenant, token, "/api/v1/reviews?before=2026-01-02T00:00:00Z") |> json_response(200)
      assert length(page["data"]) == 1
    end
  end

  describe "GET /api/v1/analytics and /api/v1/incidents" do
    test "analytics aggregates accessible apps only", %{conn: conn, tenant: tenant, token: token, app_a: app_a} do
      assert [row] = conn |> get_api(tenant, token, "/api/v1/analytics") |> json_response(200) |> Map.fetch!("data")
      assert row["appId"] == app_a.id
      assert row["appName"] == "A app"
      assert row["reviewCount"] == 3
      assert row["averageRating"] == 3.0
      assert row["lowRatingCount"] == 0
      assert row["respondedCount"] == 0
      assert row["responseRate"] == 0
      assert row["lowRatingShare"] == 0
    end

    test "incidents are ordered open, monitoring, rest and filtered by app access",
         %{conn: conn, tenant: tenant, viewer: viewer, app_a: app_a, app_b: app_b} do
      for {status, app, key} <- [
            {"resolved", app_a, "r"},
            {"open", app_a, "o"},
            {"monitoring", app_a, "m"},
            {"open", app_b, "b"}
          ] do
        create!(tenant, ReviewRelay.Intelligence.Incident, %{
          app_id: app.id,
          incident_key: key,
          title: "Incident #{key}",
          status: status,
          severity: "warning"
        })
      end

      token = api_token(tenant, viewer, ["incidents:read"])
      data = conn |> get_api(tenant, token, "/api/v1/incidents") |> json_response(200) |> Map.fetch!("data")
      assert Enum.map(data, & &1["status"]) == ["open", "monitoring", "resolved"]
      assert Enum.all?(data, &(&1["appId"] == app_a.id))
      assert hd(data) |> Map.has_key?("githubIssueUrl")
    end
  end

  describe "POST /api/v1/reviews/:id/notes" do
    test "review-regression: a viewer API token cannot add a review note", %{
      conn: conn,
      tenant: tenant,
      token: token,
      reviews: [review | _]
    } do
      conn = post_json(conn, tenant, token, "/api/v1/reviews/#{review.id}/notes", %{body: "viewer note"})
      assert json_response(conn, 403) == %{"error" => "forbidden", "detail" => "Viewer accounts cannot add notes."}
    end

    test "editor adds a note: 201, row and audit event", %{conn: conn, tenant: tenant, reviews: [review | _]} do
      editor = user_fixture(tenant, role: "editor")
      token = api_token(tenant, editor, ["notes:write"])
      conn = post_json(conn, tenant, token, "/api/v1/reviews/#{review.id}/notes", %{body: "  internal  "})

      assert %{"data" => %{"id" => id, "reviewId" => review_id, "body" => "internal", "createdAt" => _}} =
               json_response(conn, 201)

      assert review_id == review.id
      assert get_resp_header(conn, "cache-control") == ["no-store"]

      assert [%{body: "internal", user_id: user_id}] =
               ReviewNote |> Ash.Query.filter(id == ^id) |> Ash.read!(ReviewRelay.Tenancy.system_opts(tenant.id))

      assert user_id == editor.id

      assert [audit] =
               AuditLog
               |> Ash.Query.filter(event == "review.note_added" and entity_id == ^review.id)
               |> Ash.read!(ReviewRelay.Tenancy.system_opts(tenant.id))

      assert audit.actor =~ ~r/^api:/
      assert Jason.decode!(audit.detail) == %{"noteId" => id}
    end

    test "NUL characters in the body are dropped instead of failing with a 500", %{
      conn: conn,
      tenant: tenant,
      reviews: [review | _]
    } do
      editor = user_fixture(tenant, role: "editor")
      token = api_token(tenant, editor, ["notes:write"])
      conn = post_json(conn, tenant, token, "/api/v1/reviews/#{review.id}/notes", %{body: "in\u0000ternal"})
      assert %{"data" => %{"body" => "internal"}} = json_response(conn, 201)

      assert ReviewRelayWeb.API.V1.NotesController.body_field(%{"body" => "\u0000"}) == ""
    end

    test "status codes of the Node.js route", %{tenant: tenant, reviews: reviews, app_b: app_b} do
      editor = user_fixture(tenant, role: "editor", access_all_apps: false)
      create!(tenant, UserAppAccess, %{user_id: editor.id, app_id: hd(reviews).app_id})
      token = api_token(tenant, editor, ["notes:write"])
      review = hd(reviews)
      other = Enum.find(reviews, &(&1.app_id == app_b.id))

      assert build_conn()
             |> post_json(tenant, token, "/api/v1/reviews/missing/notes", %{body: "x"})
             |> json_response(404) ==
               %{"error" => "not_found"}

      assert build_conn()
             |> post_json(tenant, token, "/api/v1/reviews/#{other.id}/notes", %{body: "x"})
             |> json_response(403) ==
               %{"error" => "forbidden"}

      conn =
        build_conn()
        |> api_headers(tenant, token)
        |> put_req_header("content-type", "text/plain")
        |> post("/api/v1/reviews/#{review.id}/notes", "body")

      assert json_response(conn, 415) == %{"error" => "content_type_required"}

      too_long = String.duplicate("a", 10_001)

      assert build_conn()
             |> post_json(tenant, token, "/api/v1/reviews/#{review.id}/notes", %{body: too_long})
             |> json_response(400) ==
               %{"error" => "body_too_long"}

      assert build_conn()
             |> post_json(tenant, token, "/api/v1/reviews/#{review.id}/notes", %{body: "   "})
             |> json_response(400) ==
               %{"error" => "body_required"}

      big = String.duplicate("a", 20_001)

      assert build_conn()
             |> post_json(tenant, token, "/api/v1/reviews/#{review.id}/notes", %{body: big})
             |> json_response(413) ==
               %{"error" => "payload_too_large"}
    end
  end

  describe "POST /api/v1/reviews/:id/responses" do
    setup %{tenant: tenant} do
      admin = TestTenants.admin(tenant)
      %{admin_token: api_token(tenant, admin, ["reviews:publish"]), admin: admin}
    end

    test "publish tokens must belong to an admin", %{conn: conn, tenant: tenant, reviews: [review | _]} do
      editor = user_fixture(tenant, role: "editor")
      token = api_token(tenant, editor, ["reviews:publish"])
      conn = post_json(conn, tenant, token, "/api/v1/reviews/#{review.id}/responses", %{body: "Thanks"})

      assert json_response(conn, 403) == %{
               "error" => "forbidden",
               "detail" => "Publish tokens must belong to an admin user."
             }
    end

    test "body limits", %{conn: conn, tenant: tenant, admin_token: token, reviews: [review | _]} do
      assert conn |> post_json(tenant, token, "/api/v1/reviews/#{review.id}/responses", %{}) |> json_response(400) ==
               %{"error" => "body_required"}

      long = String.duplicate("a", 5971)

      assert build_conn()
             |> post_json(tenant, token, "/api/v1/reviews/#{review.id}/responses", %{body: long})
             |> json_response(400) ==
               %{"error" => "body_too_long", "maxChars" => 5970}

      assert build_conn()
             |> post_json(tenant, token, "/api/v1/reviews/missing/responses", %{body: "x"})
             |> json_response(404) ==
               %{"error" => "not_found"}
    end

    test "quality gate warning and block answer 409 without creating a draft",
         %{tenant: tenant, admin_token: token, reviews: [review | _]} do
      put_contracts(%{quality_gate: GateWarning})
      conn = build_conn() |> post_json(tenant, token, "/api/v1/reviews/#{review.id}/responses", %{body: "Thanks"})
      assert %{"error" => "quality_gate_warning", "qualityGate" => %{"status" => "warning"}} = json_response(conn, 409)

      put_contracts(%{quality_gate: GateBlock})

      conn =
        build_conn()
        |> post_json(tenant, token, "/api/v1/reviews/#{review.id}/responses", %{
          body: "Thanks",
          overrideBlock: true,
          overrideReason: "short"
        })

      assert %{"error" => "quality_gate_blocked", "detail" => detail} = json_response(conn, 409)
      assert detail =~ "overrideReason of at least 8 characters"

      # an object instead of a string is no 500, just a missing reason
      conn =
        build_conn()
        |> post_json(tenant, token, "/api/v1/reviews/#{review.id}/responses", %{
          body: "Thanks",
          overrideBlock: true,
          overrideReason: %{text: "long enough reason"}
        })

      assert %{"error" => "quality_gate_blocked"} = json_response(conn, 409)

      alias ReviewRelayWeb.API.V1.ResponsesController
      assert ResponsesController.override_reason(%{"overrideReason" => " Grund\u0000 ok! "}) == "Grund ok!"
      assert ResponsesController.override_reason(%{"overrideReason" => ["x"]}) == ""

      assert [] =
               ReviewDraft
               |> Ash.Query.filter(review_id == ^review.id)
               |> Ash.read!(ReviewRelay.Tenancy.system_opts(tenant.id))
    end

    test "real quality gate without OpenAI warns (semantic_check_unavailable) like runQualityGate: 409, no draft",
         %{tenant: tenant, admin_token: token, reviews: [review | _]} do
      conn = build_conn() |> post_json(tenant, token, "/api/v1/reviews/#{review.id}/responses", %{body: "Thanks"})

      assert %{"error" => "quality_gate_warning", "qualityGate" => %{"status" => "warning", "issues" => issues}} =
               json_response(conn, 409)

      assert Enum.any?(issues, &(&1["code"] == "semantic_check_unavailable"))

      assert [] =
               ReviewDraft
               |> Ash.Query.filter(review_id == ^review.id)
               |> Ash.read!(ReviewRelay.Tenancy.system_opts(tenant.id))
    end

    test "publish contract result: 201 maps store_state (not the review status) and the approval decision",
         %{tenant: tenant, admin_token: token, reviews: [review | _]} do
      put_contracts(%{publishing: PublishOK, quality_gate: GatePass})

      conn =
        build_conn()
        |> post_json(tenant, token, "/api/v1/reviews/#{review.id}/responses", %{body: "Thanks for the feedback"})

      assert %{"data" => data} = json_response(conn, 201)

      assert %{
               "reviewId" => _,
               "draftId" => _,
               "versionNumber" => 1,
               "responseId" => "resp-1",
               "state" => "PUBLISHED"
             } = data

      assert data["qualityGate"] == %{"id" => nil, "status" => "pass"}

      assert data["approval"] == %{
               "requireAdmin" => false,
               "policyId" => nil,
               "policyName" => nil,
               "source" => "app_default"
             }

      assert_received {:published, opts}
      assert opts[:skip_quality_gate] == true
      assert opts[:source] == "api"
    end

    test "publishes through the real Publishing path (mocked App Store): store state, policy name, one audit",
         %{tenant: tenant, admin_token: token, admin: admin} do
      put_contracts(%{quality_gate: GatePass})
      ReviewRelay.ReviewsFixtures.stub_apple_publish("PENDING_PUBLISH")
      app = ReviewRelay.ReviewsFixtures.apple_app_fixture(tenant)
      review = review_fixture(tenant, app, rating: 2, status: "new")

      policy =
        create!(tenant, ReviewRelay.Notifications.ApprovalPolicy, %{
          name: "Low ratings",
          max_rating: 3,
          require_admin: false,
          priority_order: 1
        })

      conn =
        build_conn()
        |> post_json(tenant, token, "/api/v1/reviews/#{review.id}/responses", %{body: "Thanks for the feedback"})

      assert %{"data" => data} = json_response(conn, 201)
      assert %{"draftId" => draft_id, "responseId" => "apple-resp-1", "state" => "PENDING_PUBLISH"} = data

      assert data["approval"] == %{
               "requireAdmin" => false,
               "policyId" => policy.id,
               "policyName" => "Low ratings",
               "source" => "policy"
             }

      assert_received {:apple_publish, %{"data" => %{"attributes" => %{"responseBody" => "Thanks for the feedback"}}}}

      opts = ReviewRelay.Tenancy.system_opts(tenant.id)
      draft = Ash.get!(ReviewDraft, draft_id, opts)
      assert draft.source == "api"
      assert draft.human_instruction == "public-api"
      assert draft.status == "submitted"
      assert draft.approved_by_user_id == admin.id

      updated = Ash.get!(ReviewRelay.Reviews.Review, review.id, opts)
      assert updated.status == "pending_publish"
      assert updated.published_response_state == "PENDING_PUBLISH"
      assert updated.published_response_id == "apple-resp-1"
      assert updated.published_response_body == "Thanks for the feedback"

      assert [audit] = AuditLog |> Ash.Query.filter(event == "review.api_published") |> Ash.read!(opts)
      detail = Jason.decode!(audit.detail)
      assert Map.keys(detail) |> Enum.sort() == ~w(approval draftId qualityGateId responseId state versionNumber)
      assert detail["state"] == "PENDING_PUBLISH"
      assert detail["approval"]["policyName"] == "Low ratings"
      assert audit.user_id == admin.id
      assert AuditLog |> Ash.Query.filter(event == "review.web_published") |> Ash.read!(opts) == []
    end

    test "store failure answers 502 publish_failed", %{tenant: tenant, admin_token: token, reviews: [review | _]} do
      put_contracts(%{publishing: PublishFails, quality_gate: GatePass})
      conn = build_conn() |> post_json(tenant, token, "/api/v1/reviews/#{review.id}/responses", %{body: "Thanks"})

      assert %{
               "error" => "publish_failed",
               "detail" => "Store rejected the response",
               "draftId" => _,
               "versionNumber" => 1
             } =
               json_response(conn, 502)

      opts = ReviewRelay.Tenancy.system_opts(tenant.id)
      assert AuditLog |> Ash.Query.filter(event == "review.api_publish_failed") |> Ash.read!(opts) |> length() == 1
    end
  end
end
