defmodule MetriOwlWeb.Public.MCPReviewsTest do
  @moduledoc """
  Review tools of the MCP endpoint (`MetriOwl.Public.MCPReviews`): `reviews_list` with filters and paging,
  `review_get`, `apps_list` with GitHub repository and issue integrations, and `review_respond` with the role rules
  of the web workspace (admins publish, editors subject to approval policies, viewers refused), across apps the
  token cannot see.
  """
  use MetriOwlWeb.ConnCase, async: false

  import MetriOwl.PublicFixtures

  alias MetriOwl.Accounts.UserAppAccess
  alias MetriOwl.Reviews.{Review, ReviewDraft}

  @all ["analytics:read", "reviews:read", "responses:write"]

  defmodule PublishOK do
    @moduledoc false
    def publish_draft(tenant_id, _actor, _review_id, draft_id, _opts) do
      send(self(), {:published, Ash.get!(ReviewDraft, draft_id, MetriOwl.Tenancy.system_opts(tenant_id))})
      {:ok, %{state: "published", store_state: "PUBLISHED", response_id: "r-1", approval: %{}}}
    end
  end

  defmodule GateWarning do
    @moduledoc false
    def publish_draft(_tenant_id, _actor, _review_id, _draft_id, _opts), do: {:error, :quality_gate_warning}
  end

  setup do
    tenant = TestTenants.a()
    app = app_fixture(tenant, name: "Alpha", github_repo: "acme/alpha")
    other = app_fixture(tenant, name: "Beta")

    create!(tenant, MetriOwl.Settings.IssueIntegration, %{
      app_id: other.id,
      provider: "github",
      name: "Issues",
      repo: "acme/beta",
      token_encrypted: MetriOwl.Crypto.encrypt_secret(tenant.id, "ghp_test"),
      enabled: true
    })

    now = DateTime.utc_now()

    old =
      review_fixture(tenant, app,
        rating: 5,
        body: "Great app",
        status: "published",
        published_response_body: "Thanks!",
        apple_created_at: DateTime.add(now, -10, :day)
      )

    crash =
      review_fixture(tenant, app, rating: 1, body: "Crashes on start", apple_created_at: DateTime.add(now, -1, :day))

    beta = review_fixture(tenant, other, rating: 2, body: "Beta is slow", apple_created_at: now)

    admin = user_fixture(tenant, role: "admin")
    editor = user_fixture(tenant, role: "editor")
    viewer = user_fixture(tenant, role: "viewer", access_all_apps: false)
    create!(tenant, UserAppAccess, %{user_id: viewer.id, app_id: app.id})

    %{
      tenant: tenant,
      app: app,
      other: other,
      old: old,
      crash: crash,
      beta: beta,
      admin: admin,
      editor: editor,
      viewer: viewer
    }
  end

  defp call(tenant, token, name, args) do
    build_conn()
    |> api_headers(tenant, token)
    |> put_req_header("content-type", "application/json")
    |> post(
      "/api/mcp",
      Jason.encode!(%{jsonrpc: "2.0", id: 1, method: "tools/call", params: %{name: name, arguments: args}})
    )
    |> json_response(200)
  end

  defp ok(response) do
    refute response["result"]["isError"], inspect(response)
    response["result"]["structuredContent"]
  end

  defp tool_error(response) do
    assert %{"isError" => true, "content" => [%{"text" => text}]} = response["result"], inspect(response)
    text
  end

  defp ids(result), do: Enum.map(result["reviews"], & &1["id"])

  describe "reviews_list" do
    test "newest first, filters and paging", %{tenant: t, admin: admin, app: app, old: old, crash: crash, beta: beta} do
      token = api_token(t, admin, @all)

      assert ids(ok(call(t, token, "reviews_list", %{}))) |> Enum.take(3) == [beta.id, crash.id, old.id]
      assert ids(ok(call(t, token, "reviews_list", %{appId: app.id}))) == [crash.id, old.id]
      assert ids(ok(call(t, token, "reviews_list", %{ratingMax: 2, appId: app.id}))) == [crash.id]
      assert ids(ok(call(t, token, "reviews_list", %{unanswered: true, appId: app.id}))) == [crash.id]
      assert ids(ok(call(t, token, "reviews_list", %{status: ["published"]}))) == [old.id]
      assert ids(ok(call(t, token, "reviews_list", %{text: "CRASHES"}))) == [crash.id]

      since = Date.utc_today() |> Date.add(-3) |> Date.to_iso8601()
      assert ids(ok(call(t, token, "reviews_list", %{since: since, appId: app.id}))) == [crash.id]

      first = ok(call(t, token, "reviews_list", %{appId: app.id, limit: 1}))
      assert ids(first) == [crash.id]

      assert ids(ok(call(t, token, "reviews_list", %{appId: app.id, limit: 1, before: first["nextBefore"]}))) == [
               old.id
             ]

      [review | _] = ok(call(t, token, "reviews_list", %{appId: app.id}))["reviews"]
      assert review["appName"] == "Alpha"
      assert review["body"] == "Crashes on start"
    end

    test "bad filters are tool errors", %{tenant: t, admin: admin} do
      token = api_token(t, admin, @all)
      assert tool_error(call(t, token, "reviews_list", %{status: ["nope"]})) =~ "Unknown status nope"
      assert tool_error(call(t, token, "reviews_list", %{since: "yesterday"})) =~ "since must be a date"
      assert tool_error(call(t, token, "reviews_list", %{ratingMin: 4, ratingMax: 2})) =~ "ratingMin"
      assert tool_error(call(t, token, "reviews_list", %{source: "web"})) =~ "source must be one of"
    end

    test "only apps the user may see", %{tenant: t, viewer: viewer, other: other, crash: crash, old: old} do
      token = api_token(t, viewer, @all)
      assert ids(ok(call(t, token, "reviews_list", %{}))) == [crash.id, old.id]
      assert tool_error(call(t, token, "reviews_list", %{appId: other.id})) == "App not found or not authorized"
    end

    test "needs reviews:read", %{tenant: t, admin: admin} do
      token = api_token(t, admin, ["analytics:read"])
      assert call(t, token, "reviews_list", %{})["error"]["code"] == -32_001
    end
  end

  describe "review_get and apps_list" do
    test "review with drafts, response rules and what the user may do", %{tenant: t, editor: editor, crash: crash} do
      create!(t, ReviewDraft, %{
        review_id: crash.id,
        body: "Sorry!",
        status: "draft",
        version_number: 1,
        source: "manual_web"
      })

      result = ok(call(t, api_token(t, editor, @all), "review_get", %{reviewId: crash.id}))
      assert result["body"] == "Crashes on start"
      assert [%{"body" => "Sorry!", "version" => 1, "status" => "draft"}] = result["drafts"]
      assert result["responseRules"]["maxChars"] == 5970
      assert result["youCan"] == %{"respond" => true, "publishDirectly" => false}
    end

    test "inaccessible review is not found", %{tenant: t, viewer: viewer, beta: beta} do
      assert tool_error(call(t, api_token(t, viewer, @all), "review_get", %{reviewId: beta.id})) ==
               "Review not found or not authorized"
    end

    test "apps with GitHub repository and issue integrations", %{tenant: t, admin: admin, viewer: viewer, app: app} do
      %{"data" => apps} = ok(call(t, api_token(t, admin, ["analytics:read"]), "apps_list", %{}))
      alpha = Enum.find(apps, &(&1["name"] == "Alpha"))
      beta = Enum.find(apps, &(&1["name"] == "Beta"))
      assert alpha["githubRepository"] == "acme/alpha"
      assert alpha["githubConnected"] == true
      assert beta["githubRepository"] == "acme/beta"
      assert [%{"provider" => "github", "repository" => "acme/beta", "enabled" => true}] = beta["issueIntegrations"]
      refute Enum.any?(beta["issueIntegrations"], &Map.has_key?(&1, "token"))

      assert %{"data" => [%{"id" => id}]} = ok(call(t, api_token(t, viewer, ["analytics:read"]), "apps_list", %{}))
      assert id == app.id
    end
  end

  describe "review_respond" do
    test "viewers cannot respond; the scope is required", %{tenant: t, viewer: viewer, admin: admin, crash: crash} do
      # responses:write needs the editor role (permission matrix): a viewer's token never has it effectively.
      viewer_response = call(t, api_token(t, viewer, @all), "review_respond", %{reviewId: crash.id, body: "Hi"})
      assert viewer_response["error"]["code"] == -32_001
      assert viewer_response["error"]["data"]["missingScopes"] == ["responses:write"]

      response =
        call(t, api_token(t, admin, ["analytics:read", "reviews:read"]), "review_respond", %{reviewId: crash.id})

      assert response["error"]["code"] == -32_001
      assert response["error"]["data"]["missingScopes"] == ["responses:write"]
    end

    test "publish: false saves a draft only", %{tenant: t, editor: editor, crash: crash} do
      result =
        ok(
          call(t, api_token(t, editor, @all), "review_respond", %{
            reviewId: crash.id,
            body: "We fixed it.",
            publish: false
          })
        )

      assert result["published"] == false
      draft = Ash.get!(ReviewDraft, result["draftId"], MetriOwl.Tenancy.system_opts(t.id))
      assert draft.body == "We fixed it."
      assert draft.status == "draft"
      assert Ash.get!(Review, crash.id, MetriOwl.Tenancy.system_opts(t.id)).status == "draft_ready"
    end

    test "an admin publishes to the store at once", %{tenant: t, admin: admin} do
      MetriOwl.ReviewsFixtures.stub_apple_publish("PENDING_PUBLISH")
      app = MetriOwl.ReviewsFixtures.apple_app_fixture(t)
      review = review_fixture(t, app, rating: 2, status: "new")

      token = api_token(t, admin, @all)

      # Without OpenAI the semantic check of the quality gate is unavailable: a warning, the draft stays saved.
      warning = tool_error(call(t, token, "review_respond", %{reviewId: review.id, body: "Thanks, fixed in 2.1."}))
      assert warning =~ "Quality gate warning for draft "
      [_, draft_id] = Regex.run(~r/for draft ([0-9a-f-]{36})/, warning)
      refute_received {:apple_publish, _}

      result =
        ok(call(t, token, "review_respond", %{reviewId: review.id, draftId: draft_id, acknowledgeWarning: true}))

      assert result["draftId"] == draft_id
      assert result["state"] == "pending_publish"
      assert result["published"] == true
      assert_received {:apple_publish, %{"data" => %{"attributes" => %{"responseBody" => "Thanks, fixed in 2.1."}}}}

      updated = Ash.get!(Review, review.id, MetriOwl.Tenancy.system_opts(t.id))
      assert updated.published_response_body == "Thanks, fixed in 2.1."
    end

    test "an editor's response waits when an approval policy requires an admin", %{tenant: t, editor: editor} do
      MetriOwl.ReviewsFixtures.stub_apple_publish()
      app = MetriOwl.ReviewsFixtures.apple_app_fixture(t)
      review = review_fixture(t, app, rating: 1, status: "new")

      create!(t, MetriOwl.Notifications.ApprovalPolicy, %{
        name: "Low ratings need an admin",
        max_rating: 2,
        require_admin: true,
        priority_order: 1
      })

      result =
        ok(
          call(t, api_token(t, editor, @all), "review_respond", %{
            reviewId: review.id,
            body: "Sorry about that.",
            acknowledgeWarning: true
          })
        )

      assert result["state"] == "awaiting_approval"
      # Responding claimed the open review for the editor.
      assert Ash.get!(Review, review.id, MetriOwl.Tenancy.system_opts(t.id)).assigned_user_id == editor.id
      assert result["published"] == false
      refute_received {:apple_publish, _}
    end

    test "an existing draft is published by id; drafts of other reviews are refused",
         %{tenant: t, admin: admin, crash: crash, old: old} do
      put_contracts(%{publishing: __MODULE__.PublishOK})
      token = api_token(t, admin, @all)

      draft =
        create!(t, ReviewDraft, %{
          review_id: crash.id,
          body: "Draft text",
          status: "draft",
          version_number: 3,
          source: "manual_web"
        })

      result = ok(call(t, token, "review_respond", %{reviewId: crash.id, draftId: draft.id}))
      assert result["draftId"] == draft.id
      assert result["state"] == "published"
      draft_id = draft.id
      assert_received {:published, %ReviewDraft{id: ^draft_id, body: "Draft text"}}

      assert tool_error(call(t, token, "review_respond", %{reviewId: old.id, draftId: draft.id})) ==
               "Draft not found for this review"

      assert tool_error(call(t, token, "review_respond", %{reviewId: crash.id})) =~ "body is required"
    end

    test "quality gate results come back as readable tool errors", %{
      tenant: t,
      admin: admin,
      editor: editor,
      crash: crash
    } do
      put_contracts(%{publishing: __MODULE__.GateWarning})
      text = tool_error(call(t, api_token(t, admin, @all), "review_respond", %{reviewId: crash.id, body: "Hello"}))
      assert text =~ "Quality gate warning"
      assert text =~ "acknowledgeWarning"

      assert tool_error(
               call(t, api_token(t, editor, @all), "review_respond", %{
                 reviewId: crash.id,
                 body: "Hello",
                 overrideReason: "known false alarm"
               })
             ) == "Only admins can override a blocking quality gate"
    end

    test "a review assigned to a colleague stays refused for an editor", %{tenant: t, editor: editor, admin: admin} do
      put_contracts(%{publishing: __MODULE__.PublishOK})
      app = app_fixture(t)
      review = review_fixture(t, app, rating: 3, assigned_user_id: admin.id)

      assert tool_error(call(t, api_token(t, editor, @all), "review_respond", %{reviewId: review.id, body: "Hi"})) =~
               "not assigned to you"
    end

    test "inaccessible reviews are refused", %{tenant: t, viewer: viewer, beta: beta} do
      # An editor without app access and a viewer limited to Alpha: Beta's review is invisible to both.
      editor_like = user_fixture(t, role: "editor", access_all_apps: false)

      assert tool_error(call(t, api_token(t, editor_like, @all), "review_respond", %{reviewId: beta.id, body: "x"})) ==
               "Review not found or not authorized"

      assert tool_error(call(t, api_token(t, viewer, @all), "review_get", %{reviewId: beta.id})) ==
               "Review not found or not authorized"
    end
  end
end
