defmodule MetriOwlWeb.Reviews.APIOperationsTest do
  @moduledoc """
  REST and MCP operations of the review workflow (`MetriOwl.Reviews.APIOperations`): reading with the work-queue
  filters and app access, assignment rules (claim, takeover with `reviews:manage`), status, snooze, labels, priority,
  bulk results per id, Inbox Zero, drafts (manual, AI with exhausted budget, template), publishing under the approval
  rules and quality gate, approvals, tools, saved views, templates, labels and the file downloads.
  """
  use MetriOwlWeb.ConnCase, async: false

  import MetriOwl.PublicFixtures
  import MetriOwl.ReviewsFixtures

  alias MetriOwl.Reviews.{Records, ReviewDraft}
  alias MetriOwl.Tenancy

  defmodule BudgetExhausted do
    @moduledoc false
    def generate(_tenant_id, _review, _opts),
      do: {:error, MetriOwl.UserError.new("Das KI-Budget ist aufgebraucht.", "The AI budget is used up.")}

    def store_draft_explanation(_tenant_id, _draft), do: :ok
  end

  defmodule FakeIntegrations do
    @moduledoc false
    def create_support_ticket(_tenant_id, _actor, _review, "sup-1"), do: {:ok, %{external_id: "T-42"}}

    def create_support_ticket(_tenant_id, _actor, _review, _id),
      do: {:error, MetriOwl.UserError.new("Integration nicht gefunden.", "Integration not found.")}

    def create_issue(_tenant_id, _actor, _review, "iss-1"), do: {:ok, %{external_id: "99", key: "#99"}}

    def create_issue(_tenant_id, _actor, _review, _id),
      do: {:error, MetriOwl.UserError.new("Integration nicht gefunden.", "Integration not found.")}
  end

  setup do
    # Other suites change the machine rate limits and may drop the test config on exit; these tests send many writes.
    previous = Application.get_env(:metriowl, MetriOwlWeb.Plugs.MachineRateLimit)

    Application.put_env(:metriowl, MetriOwlWeb.Plugs.MachineRateLimit,
      ip: 1_000_000,
      credential: 1_000_000,
      slack: 1_000_000,
      write_credential: 1_000_000
    )

    on_exit(fn ->
      if previous,
        do: Application.put_env(:metriowl, MetriOwlWeb.Plugs.MachineRateLimit, previous),
        else: Application.delete_env(:metriowl, MetriOwlWeb.Plugs.MachineRateLimit)
    end)

    MetriOwl.ReviewsFakes.install(integrations: FakeIntegrations)
    t = TestTenants.a()
    admin = TestTenants.admin(t)
    editor = user_fixture(t, role: "editor")
    editor2 = user_fixture(t, role: "editor")
    viewer = user_fixture(t, role: "viewer")
    app = app_fixture(t, name: "Reviews API App")
    review = review_fixture(t, app, rating: 1, body: "Die App stürzt beim Start ab")

    %{t: t, admin: admin, editor: editor, editor2: editor2, viewer: viewer, app: app, review: review}
  end

  @editor_scopes ["analytics:read", "reviews:read", "reviews:write", "responses:write", "notes:write"]

  defp editor_token(t, user), do: api_token(t, user, @editor_scopes)

  defp call(method, path, tenant, token, body \\ nil, headers \\ []) do
    conn = build_conn() |> api_headers(tenant, token) |> put_req_header("accept", "application/json")
    conn = Enum.reduce(headers, conn, fn {k, v}, c -> put_req_header(c, k, v) end)

    case body do
      nil ->
        dispatch(conn, MetriOwlWeb.Endpoint, method, "/api" <> path)

      body ->
        conn
        |> put_req_header("content-type", "application/json")
        |> dispatch(MetriOwlWeb.Endpoint, method, "/api" <> path, Jason.encode!(body))
    end
  end

  defp json(conn, status), do: json_response(conn, status)

  defp mcp(tenant, token, name, args) do
    build_conn()
    |> api_headers(tenant, token)
    |> put_req_header("content-type", "application/json")
    |> post(
      "/api/mcp",
      Jason.encode!(%{jsonrpc: "2.0", id: 1, method: "tools/call", params: %{name: name, arguments: args}})
    )
    |> json_response(200)
  end

  defp assign!(t, review, user) do
    current = Records.get_review(t.id, review.id)

    {:ok, updated} =
      Records.claim_version(t.id, review.id, current.edit_version, %{
        assigned_user_id: user.id,
        assigned_at: Records.now()
      })

    updated
  end

  defp fresh(t, review), do: Records.get_review(t.id, review.id)

  defp restricted_user(t, app, role \\ "editor") do
    user = user_fixture(t, role: role, access_all_apps: false)
    grant_app(t, user, app)
    user
  end

  # ------------------------------------------------------------------------------------------------ reads

  describe "reading" do
    test "work queue with filters, paging and app access", %{t: t, app: app, review: review, editor: e} do
      second = review_fixture(t, app, rating: 5)
      third = review_fixture(t, app, rating: 4, status: "published")
      other_app = app_fixture(t)
      hidden = review_fixture(t, other_app)
      token = api_token(t, e, ["reviews:read"])

      %{"data" => rows} = call(:get, "/v1/reviews/queue", t, token) |> json(200)
      ids = Enum.map(rows, & &1["id"])
      assert review.id in ids and second.id in ids and hidden.id in ids
      refute third.id in ids, "published reviews are not open"

      %{"data" => [only]} = call(:get, "/v1/reviews/queue?rating=1&appId=#{app.id}", t, token) |> json(200)
      assert only["id"] == review.id and only["appName"] == "Reviews API App" and only["editVersion"]

      %{"data" => all} = call(:get, "/v1/reviews/queue?scope=all&appId=#{app.id}", t, token) |> json(200)
      assert length(all) == 3

      first = call(:get, "/v1/reviews/queue?scope=all&appId=#{app.id}&limit=2", t, token) |> json(200)
      assert length(first["data"]) == 2 and first["nextCursor"]

      next =
        call(:get, "/v1/reviews/queue?scope=all&appId=#{app.id}&limit=2&cursor=#{first["nextCursor"]}", t, token)
        |> json(200)

      assert [last] = next["data"]
      assert is_nil(next["nextCursor"])
      refute last["id"] in Enum.map(first["data"], & &1["id"])

      restricted = restricted_user(t, app, "viewer")
      rtoken = api_token(t, restricted, ["reviews:read"])
      %{"data" => visible} = call(:get, "/v1/reviews/queue?scope=all", t, rtoken) |> json(200)
      refute hidden.id in Enum.map(visible, & &1["id"])
      assert %{"error" => "not_found"} = call(:get, "/v1/reviews/#{hidden.id}", t, rtoken) |> json(404)

      assert %{"data" => %{"headline" => %{"open" => _}, "scopeCounts" => %{"all" => _}, "statuses" => _}} =
               call(:get, "/v1/reviews/summary", t, token) |> json(200)
    end

    test "language filter matches the primary subtag; summary lists languages; detail has the device", %{
      t: t,
      app: app,
      editor: e
    } do
      german = review_fixture(t, app, detected_language: "de", device: "Google Pixel 8 · Android 14")
      austrian = review_fixture(t, app, detected_language: "de-AT")
      google = review_fixture(t, app, detected_language: "de_DE")
      english = review_fixture(t, app, detected_language: "en")
      token = api_token(t, e, ["reviews:read"])

      %{"data" => rows} = call(:get, "/v1/reviews/queue?scope=all&appId=#{app.id}&language=DE", t, token) |> json(200)
      ids = rows |> Enum.map(& &1["id"]) |> MapSet.new()
      assert ids == MapSet.new([german.id, austrian.id, google.id])
      refute english.id in ids

      %{"data" => summary} =
        call(:get, "/v1/reviews/summary?scope=all&appId=#{app.id}&language=de", t, token) |> json(200)

      assert summary["matchedCount"] == 3
      assert "de" in summary["languages"] and "en" in summary["languages"]
      refute "de-at" in summary["languages"]

      %{"data" => detail} = call(:get, "/v1/reviews/#{german.id}", t, token) |> json(200)
      assert detail["device"] == "Google Pixel 8 · Android 14" and detail["language"] == "de"

      # Tenant B sees neither the reviews nor their languages.
      b = TestTenants.b()
      btoken = api_token(b, user_fixture(b, role: "editor"), ["reviews:read"])
      %{"data" => brows} = call(:get, "/v1/reviews/queue?scope=all&language=de", b, btoken) |> json(200)
      refute Enum.any?(brows, &(&1["id"] in [german.id, austrian.id, google.id]))
      assert %{"error" => "not_found"} = call(:get, "/v1/reviews/#{german.id}", b, btoken) |> json(404)
    end

    test "detail with drafts, gates, notes and history; context tabs", %{t: t, review: review, editor: e} do
      draft = draft_fixture(t, review)
      {:ok, _} = MetriOwl.Reviews.QualityGate.run(t.id, review, draft, draft_id: draft.id)
      {:ok, _} = MetriOwl.Reviews.Workspace.add_note(actor(t, TestTenants.admin(t)), review.id, "Intern wichtig")
      token = api_token(t, e, ["reviews:read"])

      %{"data" => data} = call(:get, "/v1/reviews/#{review.id}", t, token) |> json(200)
      assert [%{"id" => draft_id, "qualityGate" => %{"status" => "pass"}}] = data["drafts"]
      assert draft_id == draft.id
      assert [%{"body" => "Intern wichtig"}] = data["notes"]
      assert Enum.any?(data["history"], &(&1["event"] == "review.note_added"))
      assert data["youCan"]["work"] == false and data["responseRules"]["maxChars"] == 5970

      assert %{"data" => %{"qualityGate" => %{"status" => "pass"}}} =
               call(:get, "/v1/reviews/#{review.id}/drafts/#{draft.id}/quality-gate", t, token) |> json(200)

      assert %{"data" => %{"escalations" => [], "handoffs" => [], "translations" => [], "githubAvailable" => false}} =
               call(:get, "/v1/reviews/#{review.id}/context", t, token) |> json(200)

      assert %{"data" => %{"similarReviews" => _, "publishedExamples" => _}} =
               call(:get, "/v1/reviews/#{review.id}/similar", t, token) |> json(200)

      assert %{"data" => %{"assignableUsers" => users}} =
               call(:get, "/v1/reviews/#{review.id}/assignees", t, token) |> json(200)

      assert e.id in Enum.map(users, & &1["id"])
      assert %{"data" => []} = call(:get, "/v1/reviews/#{review.id}/templates", t, token) |> json(200)
      assert %{"data" => %{"reviews" => _}} = call(:get, "/v1/reviews/#{review.id}/journey", t, token) |> json(200)

      assert %{"data" => %{"queue" => queue, "stats" => %{"open" => _}, "doneToday" => 0}} =
               call(:get, "/v1/inbox-zero", t, token) |> json(200)

      assert review.id in Enum.map(queue, & &1["id"])
      assert %{"data" => []} = call(:get, "/v1/views", t, token) |> json(200)
    end

    test "tenant B never reads reviews of tenant A", %{review: review} do
      b = TestTenants.b()
      token = full_token(b, TestTenants.admin(b))
      assert %{"error" => "not_found"} = call(:get, "/v1/reviews/#{review.id}", b, token) |> json(404)

      assert %{"error" => "not_found"} =
               call(:post, "/v1/reviews/#{review.id}/claim", b, token, %{}) |> json(404)
    end

    test "missing permission answers 403", %{t: t, review: review, editor: e} do
      token = api_token(t, e, ["analytics:read"])

      assert %{"error" => "missing_permission", "requiredPermissions" => ["reviews:read"]} =
               call(:get, "/v1/reviews/#{review.id}", t, token) |> json(403)
    end
  end

  # ------------------------------------------------------------------------------------------------ assignment

  describe "assignment" do
    test "claim, release, colleague's reviews and takeover with reviews:manage", %{
      t: t,
      review: review,
      editor: e,
      editor2: e2,
      admin: admin
    } do
      token = editor_token(t, e)

      assert %{"data" => %{"assignedUserId" => id, "changed" => true}} =
               call(:post, "/v1/reviews/#{review.id}/claim", t, token, %{}) |> json(200)

      assert id == e.id and fresh(t, review).assigned_user_id == e.id

      # A colleague cannot take it over; the reason is in detail.
      other = editor_token(t, e2)

      assert %{"error" => "forbidden", "detail" => detail} =
               call(:post, "/v1/reviews/#{review.id}/claim", t, other, %{}) |> json(403)

      assert detail =~ "already assigned"

      assert %{"error" => "forbidden"} = call(:post, "/v1/reviews/#{review.id}/release", t, other, %{}) |> json(403)

      # An admin without reviews:manage may not take over; with it the takeover works.
      basic_admin = api_token(t, admin, @editor_scopes)

      assert %{"error" => "missing_permission", "missingPermissions" => ["reviews:manage"]} =
               call(:post, "/v1/reviews/#{review.id}/claim", t, basic_admin, %{}) |> json(403)

      full = full_token(t, admin)

      assert %{"data" => %{"assignedUserId" => taken_by}} =
               call(:post, "/v1/reviews/#{review.id}/claim", t, full, %{}) |> json(200)

      assert taken_by == admin.id
      assert fresh(t, review).assigned_user_id == admin.id

      assert %{"data" => %{"assignedUserId" => nil}} =
               call(:post, "/v1/reviews/#{review.id}/release", t, full, %{}) |> json(200)
    end

    test "a stale editVersion is a conflict", %{t: t, review: review, editor: e} do
      assert %{"error" => "conflict"} =
               call(:post, "/v1/reviews/#{review.id}/claim", t, editor_token(t, e), %{editVersion: 999}) |> json(409)
    end

    test "assigning others needs reviews:manage and the admin role", %{
      t: t,
      review: review,
      editor: e,
      admin: admin
    } do
      assert %{"error" => "missing_permission"} =
               call(:post, "/v1/reviews/#{review.id}/assign", t, editor_token(t, e), %{assignedUserId: e.id})
               |> json(403)

      assert %{"error" => "missing_permission"} =
               call(:post, "/v1/reviews/#{review.id}/assign", t, api_token(t, admin, @editor_scopes), %{
                 assignedUserId: e.id
               })
               |> json(403)

      full = full_token(t, admin)

      assert %{"data" => %{"assignedUserId" => assigned}} =
               call(:post, "/v1/reviews/#{review.id}/assign", t, full, %{assignedUserId: e.id}) |> json(200)

      assert assigned == e.id

      viewer = user_fixture(t, role: "viewer")

      assert %{"error" => "validation_failed", "fields" => %{"assignedUserId" => _}} =
               call(:post, "/v1/reviews/#{review.id}/assign", t, full, %{assignedUserId: viewer.id}) |> json(422)
    end

    test "a review of an app without access is forbidden for writes", %{t: t, app: app} do
      other = app_fixture(t)
      foreign = review_fixture(t, other)
      user = restricted_user(t, app)

      assert %{"error" => "forbidden"} =
               call(:post, "/v1/reviews/#{foreign.id}/claim", t, editor_token(t, user), %{}) |> json(403)
    end

    test "viewers never reach write operations", %{t: t, review: review, viewer: v} do
      token = api_token(t, v, @editor_scopes)

      assert %{"error" => "missing_permission"} =
               call(:post, "/v1/reviews/#{review.id}/claim", t, token, %{}) |> json(403)
    end
  end

  # ------------------------------------------------------------------------------------------------ status, labels

  describe "status, snooze, labels, priority" do
    test "status and snooze like the web; snoozed reviews leave the open queue", %{
      t: t,
      app: app,
      editor: e,
      editor2: e2
    } do
      review = review_fixture(t, app)
      token = editor_token(t, e)
      until = DateTime.utc_now() |> DateTime.add(3 * 86_400, :second) |> DateTime.truncate(:second)

      assert %{"data" => %{"snoozedUntil" => snoozed}} =
               call(:post, "/v1/reviews/#{review.id}/snooze", t, token, %{until: DateTime.to_iso8601(until)})
               |> json(200)

      {:ok, snoozed, _} = DateTime.from_iso8601(snoozed)
      assert abs(DateTime.diff(snoozed, until)) < 2

      %{"data" => open} = call(:get, "/v1/reviews/queue?appId=#{app.id}", t, token) |> json(200)
      refute review.id in Enum.map(open, & &1["id"])

      assert %{"error" => "validation_failed", "fields" => %{"until" => _}} =
               call(:post, "/v1/reviews/#{review.id}/snooze", t, token, %{until: "2020-01-01T00:00:00Z"}) |> json(422)

      assert %{"data" => %{"snoozedUntil" => nil}} =
               call(:post, "/v1/reviews/#{review.id}/unsnooze", t, token, %{}) |> json(200)

      assert %{"data" => %{"status" => "no_reply"}} =
               call(:post, "/v1/reviews/#{review.id}/status", t, token, %{status: "no_reply"}) |> json(200)

      assert fresh(t, review).status == "no_reply"

      # Assigned to a colleague: no decision.
      taken = review_fixture(t, app)
      assign!(t, taken, e2)

      assert %{"error" => "forbidden", "detail" => detail} =
               call(:post, "/v1/reviews/#{taken.id}/status", t, token, %{status: "ignored"}) |> json(403)

      assert detail =~ "assigned to another editor"
    end

    test "labels and priority need the assignment", %{t: t, review: review, editor: e} do
      label = label_fixture(t, name: "Absturz")
      token = editor_token(t, e)

      assert %{"error" => "forbidden", "detail" => detail} =
               call(:post, "/v1/reviews/#{review.id}/labels", t, token, %{labelId: label.id}) |> json(403)

      assert detail =~ "Claim it first"

      assign!(t, review, e)

      assert %{"data" => %{"message" => "Label \"Absturz\" added."}} =
               call(:post, "/v1/reviews/#{review.id}/labels", t, token, %{labelId: label.id}) |> json(200)

      assert %{"data" => %{"labels" => [%{"name" => "Absturz"}]}} =
               call(:get, "/v1/reviews/#{review.id}", t, token) |> json(200)

      assert %{"data" => %{"changed" => true, "priority" => "urgent"}} =
               call(:post, "/v1/reviews/#{review.id}/priority", t, token, %{priority: "urgent"}) |> json(200)

      assert %{"error" => "validation_failed"} =
               call(:post, "/v1/reviews/#{review.id}/priority", t, token, %{priority: "whenever"}) |> json(422)

      disabled = label_fixture(t, enabled: false)

      assert %{"error" => "unprocessable"} =
               call(:post, "/v1/reviews/#{review.id}/labels", t, token, %{labelId: disabled.id}) |> json(422)
    end
  end

  # ------------------------------------------------------------------------------------------------ bulk, inbox

  describe "bulk and Inbox Zero" do
    test "bulk reports a result per id", %{t: t, app: app, editor: e, editor2: e2} do
      label = label_fixture(t)
      mine = review_fixture(t, app)
      assign!(t, mine, e)
      colleague = review_fixture(t, app)
      assign!(t, colleague, e2)
      foreign_app = app_fixture(t)
      foreign = review_fixture(t, foreign_app)
      user = restricted_user(t, app)
      assign!(t, foreign, user)
      assign!(t, mine, user)
      token = editor_token(t, user)

      result =
        call(:post, "/v1/reviews/bulk", t, token, %{
          ids: [mine.id, colleague.id, foreign.id, "missing"],
          action: "label_add",
          value: label.id
        })
        |> json(200)

      assert %{"data" => %{"requested" => 4, "updated" => 1, "results" => results}} = result
      by_id = Map.new(results, &{&1["id"], &1})
      assert by_id[mine.id]["outcome"] == "updated"
      assert by_id[colleague.id] == %{"id" => colleague.id, "outcome" => "skipped", "reason" => "forbidden"}
      assert by_id[foreign.id]["reason"] == "no_access"
      assert by_id["missing"]["reason"] == "no_access"

      assert %{"error" => "missing_permission"} =
               call(:post, "/v1/reviews/bulk", t, editor_token(t, e), %{ids: [mine.id], action: "assign", value: e.id})
               |> json(403)

      assert %{"error" => "validation_failed"} =
               call(:post, "/v1/reviews/bulk", t, token, %{ids: [mine.id], action: "status", value: "later"})
               |> json(422)

      too_many = Enum.map(1..501, &"id-#{&1}")

      assert %{"error" => "validation_failed"} =
               call(:post, "/v1/reviews/bulk", t, token, %{ids: too_many, action: "claim"}) |> json(422)
    end

    test "bulk claim with selectAll and filters", %{t: t, app: app, editor: e} do
      a = review_fixture(t, app, rating: 3)
      b = review_fixture(t, app, rating: 3)
      token = editor_token(t, e)

      assert %{"data" => %{"updated" => 2}} =
               call(:post, "/v1/reviews/bulk", t, token, %{
                 selectAll: true,
                 filters: %{appId: app.id, rating: 3},
                 action: "claim"
               })
               |> json(200)

      assert fresh(t, a).assigned_user_id == e.id and fresh(t, b).assigned_user_id == e.id
    end

    test "Inbox Zero decisions", %{t: t, review: review, editor: e} do
      token = editor_token(t, e)

      assert %{"data" => %{"assignedUserId" => id}} =
               call(:post, "/v1/inbox-zero/decisions", t, token, %{reviewId: review.id, action: "claim"}) |> json(200)

      assert id == e.id

      assert %{"data" => %{"snoozedUntil" => until}} =
               call(:post, "/v1/inbox-zero/decisions", t, token, %{
                 reviewId: review.id,
                 action: "snooze",
                 snoozeHours: 2
               })
               |> json(200)

      assert until
    end
  end

  # ------------------------------------------------------------------------------------------------ drafts, publish

  describe "drafts and publishing" do
    defp google_app(t) do
      gp = google_connection_fixture(t)

      app_fixture(t, %{
        google_play_connection_id: gp.id,
        google_package_name: "com.example.api#{unique()}",
        google_play_enabled: true
      })
    end

    defp stub_google_reply do
      Req.Test.stub(MetriOwl.ExternalHTTP, fn conn ->
        cond do
          conn.host == "oauth2.googleapis.com" -> Req.Test.json(conn, %{access_token: "tok", expires_in: 3600})
          String.ends_with?(conn.request_path, ":reply") -> Req.Test.json(conn, %{result: %{replyText: "ok"}})
          true -> Plug.Conn.send_resp(conn, 404, "")
        end
      end)
    end

    defp google_review(t, app),
      do: review_fixture(t, app, %{source: "google_play", external_review_id: "g-#{unique()}"})

    test "manual draft needs the assignment and is saved", %{t: t, review: review, editor: e} do
      token = editor_token(t, e)

      assert %{"error" => "forbidden"} =
               call(:post, "/v1/reviews/#{review.id}/drafts", t, token, %{body: "Danke!"}) |> json(403)

      assign!(t, review, e)

      assert %{"data" => %{"draftId" => draft_id, "versionNumber" => 1}} =
               call(:post, "/v1/reviews/#{review.id}/drafts", t, token, %{body: "Danke für dein Feedback!"})
               |> json(201)

      assert %ReviewDraft{body: "Danke für dein Feedback!", source: "manual_web"} =
               Ash.get!(ReviewDraft, draft_id, Tenancy.system_opts(t.id))

      # without responses:write
      write_only = api_token(t, e, ["reviews:read", "reviews:write"])

      assert %{"error" => "missing_permission"} =
               call(:post, "/v1/reviews/#{review.id}/drafts", t, write_only, %{body: "x"}) |> json(403)
    end

    test "AI draft, exhausted budget and template draft; deleting an AI draft", %{t: t, app: app, editor: e} do
      review = review_fixture(t, app)
      assign!(t, review, e)
      token = editor_token(t, e)

      assert %{"data" => %{"draftId" => draft_id}} =
               call(:post, "/v1/reviews/#{review.id}/drafts/ai", t, token, %{instruction: "kurz"}) |> json(201)

      assert Ash.get!(ReviewDraft, draft_id, Tenancy.system_opts(t.id)).body == "KI-Antwort: kurz"

      current = fresh(t, review)

      assert %{"data" => %{"draftId" => ^draft_id}} =
               call(:delete, "/v1/reviews/#{review.id}/drafts/#{draft_id}", t, token, %{
                 editVersion: current.edit_version
               })
               |> json(200)

      MetriOwl.ReviewsFakes.install(ai_drafts: BudgetExhausted, integrations: FakeIntegrations)

      assert %{"error" => "unprocessable", "detail" => "The AI budget is used up."} =
               call(:post, "/v1/reviews/#{review.id}/drafts/ai", t, token, %{}) |> json(422)

      assert %{"detail" => "Das KI-Budget ist aufgebraucht."} =
               call(:post, "/v1/reviews/#{review.id}/drafts/ai", t, token, %{}, [{"accept-language", "de"}])
               |> json(422)

      template =
        create!(t, MetriOwl.Reviews.ResponseTemplate, %{name: "Dank", kind: "text", body: "Danke, {{reviewer}}!"})

      assert %{"data" => %{"draftId" => tpl_draft}} =
               call(:post, "/v1/reviews/#{review.id}/drafts/template", t, token, %{templateId: template.id})
               |> json(201)

      assert Ash.get!(ReviewDraft, tpl_draft, Tenancy.system_opts(t.id)).body == "Danke, #{review.reviewer_nickname}!"
    end

    test "editors with an approval rule submit for approval; an admin approves", %{t: t, editor: e, admin: admin} do
      MetriOwl.ReviewsFakes.install(
        approval_policies: MetriOwl.ReviewsFakes.ApprovalRequired,
        integrations: FakeIntegrations
      )

      stub_google_reply()
      app = google_app(t)
      review = google_review(t, app)
      assign!(t, review, e)
      draft = draft_fixture(t, review, %{body: "Danke für dein Feedback!", source: "manual_web"})
      token = editor_token(t, e)

      assert %{"data" => %{"state" => "awaiting_approval"}} =
               call(:post, "/v1/reviews/#{review.id}/drafts/#{draft.id}/publish", t, token, %{}) |> json(200)

      assert %{"error" => "missing_permission"} = call(:get, "/v1/approvals", t, token) |> json(403)

      admin_token = api_token(t, admin, ["reviews:read", "reviews:publish"])
      assert %{"data" => [item]} = call(:get, "/v1/approvals", t, admin_token) |> json(200)
      assert item["id"] == draft.id and item["review"]["id"] == review.id

      assert %{"data" => %{"state" => "published"}} =
               call(:post, "/v1/approvals/#{draft.id}/approve", t, admin_token, %{}) |> json(200)

      assert fresh(t, review).status == "published"

      assert %{"error" => "conflict"} =
               call(:post, "/v1/approvals/#{draft.id}/approve", t, admin_token, %{}) |> json(409)
    end

    test "quality gate warning needs acknowledgeWarning; admins need reviews:publish", %{t: t, admin: admin} do
      stub_google_reply()

      Process.put(
        :fake_gate_json,
        ~s({"status":"warning","issues":[{"severity":"warning","code":"tone","message":"Ton prüfen"}]})
      )

      app = google_app(t)
      review = google_review(t, app)
      draft = draft_fixture(t, review)

      basic = api_token(t, admin, @editor_scopes)

      assert %{"error" => "missing_permission", "missingPermissions" => ["reviews:publish"]} =
               call(:post, "/v1/reviews/#{review.id}/drafts/#{draft.id}/publish", t, basic, %{}) |> json(403)

      token = api_token(t, admin, @editor_scopes ++ ["reviews:publish"])

      assert %{"error" => "quality_gate_warning", "qualityGate" => %{"status" => "warning", "issues" => [issue]}} =
               call(:post, "/v1/reviews/#{review.id}/drafts/#{draft.id}/publish", t, token, %{}) |> json(422)

      assert issue["code"] == "tone"

      assert %{"data" => %{"state" => "published"}} =
               call(:post, "/v1/reviews/#{review.id}/drafts/#{draft.id}/publish", t, token, %{acknowledgeWarning: true})
               |> json(200)
    end

    test "an editor cannot override a blocking gate", %{t: t, editor: e} do
      app = google_app(t)
      review = google_review(t, app)
      assign!(t, review, e)
      draft = draft_fixture(t, review)

      assert %{"error" => "missing_permission"} =
               call(:post, "/v1/reviews/#{review.id}/drafts/#{draft.id}/publish", t, editor_token(t, e), %{
                 overrideReason: "Geprüft und freigegeben"
               })
               |> json(403)
    end
  end

  # ------------------------------------------------------------------------------------------------ tools

  describe "tools" do
    test "classify, translate, spam, escalate and resolve, ticket, issue, detail request, handoff", %{
      t: t,
      review: review,
      editor: e
    } do
      label = label_fixture(t, slug: "crash-#{unique()}")
      Process.put(:fake_classify, [label.slug])
      assign!(t, review, e)
      token = editor_token(t, e)
      path = "/v1/reviews/#{review.id}"

      assert %{"data" => %{"message" => "AI classification complete: " <> _}} =
               call(:post, path <> "/classify", t, token, %{}) |> json(200)

      assert %{"data" => %{"message" => "Review translation created."}} =
               call(:post, path <> "/translate", t, token, %{targetLanguage: "English"}) |> json(200)

      assert %{"data" => _} = call(:post, path <> "/spam", t, token, %{state: "spam"}) |> json(200)
      assert fresh(t, review).spam_state == "spam"

      assert %{"data" => %{"message" => "Support escalation was created." <> _}} =
               call(:post, path <> "/escalations", t, token, %{kind: "support", note: "Bitte prüfen"}) |> json(201)

      [escalation] = MetriOwl.Reviews.Context.escalations(t.id, review.id)

      assert %{"data" => %{"message" => "Escalation was marked as resolved."}} =
               call(:post, path <> "/escalations/#{escalation.id}/resolve", t, token, %{}) |> json(200)

      assert %{"data" => %{"message" => "Support ticket T-42 created."}} =
               call(:post, path <> "/tickets", t, token, %{integrationId: "sup-1"}) |> json(201)

      assert %{"error" => "unprocessable", "detail" => "Integration not found."} =
               call(:post, path <> "/tickets", t, token, %{integrationId: "nope"}) |> json(422)

      assert %{"data" => %{"message" => "External issue #99 was created."}} =
               call(:post, path <> "/issues", t, token, %{integrationId: "iss-1"}) |> json(201)

      assert %{"data" => %{"draftId" => draft_id, "question" => question}} =
               call(:post, path <> "/detail-requests", t, token, %{}) |> json(201)

      assert is_binary(draft_id) and question != ""

      assert %{"data" => %{"url" => url, "displayCode" => code}} =
               call(:post, path <> "/handoffs", t, token, %{ttlDays: 7}) |> json(201)

      assert url =~ "/help/" and code

      %{"data" => context} = call(:get, path <> "/context", t, token) |> json(200)
      assert [%{"displayCode" => ^code} = handoff] = context["handoffs"]
      refute Map.has_key?(handoff, "publicTokenHash")
      assert [%{"status" => "resolved"}] = context["escalations"]
    end

    test "tools on a colleague's review are forbidden", %{t: t, review: review, editor: e, editor2: e2} do
      assign!(t, review, e2)

      assert %{"error" => "forbidden"} =
               call(:post, "/v1/reviews/#{review.id}/classify", t, editor_token(t, e), %{}) |> json(403)
    end
  end

  # ------------------------------------------------------------------------------------------------ views

  describe "saved views" do
    test "create, list and delete own views", %{t: t, editor: e, editor2: e2} do
      token = editor_token(t, e)

      assert %{"data" => %{"id" => id, "query" => query}} =
               call(:post, "/v1/views", t, token, %{name: "Kritisch", filters: %{rating: 1, scope: "all"}}) |> json(201)

      assert query =~ "rating=1" and query =~ "scope=all"
      assert %{"data" => [%{"id" => ^id}]} = call(:get, "/v1/views", t, token) |> json(200)

      other = editor_token(t, e2)
      assert %{"data" => []} = call(:get, "/v1/views", t, other) |> json(200)
      assert %{"error" => "not_found"} = call(:delete, "/v1/views/#{id}", t, other) |> json(404)
      assert %{"data" => %{"deleted" => true}} = call(:delete, "/v1/views/#{id}", t, token) |> json(200)

      assert %{"error" => "validation_failed"} =
               call(:post, "/v1/views", t, token, %{name: String.duplicate("x", 81)}) |> json(422)
    end
  end

  # ------------------------------------------------------------------------------------------------ manage

  describe "templates and labels (reviews:manage)" do
    test "admins manage templates; they are visible in the web and the API", %{
      t: t,
      admin: admin,
      editor: e,
      review: review
    } do
      assert %{"error" => "missing_permission"} =
               call(:post, "/v1/templates", t, editor_token(t, e), %{name: "x", body: "y"}) |> json(403)

      token = full_token(t, admin)

      assert %{"data" => %{"id" => id, "enabled" => true}} =
               call(:post, "/v1/templates", t, token, %{name: "Danke", body: "Danke {{reviewer}} für {{app}}!"})
               |> json(201)

      assert %{"data" => [%{"id" => ^id}]} = call(:get, "/v1/templates", t, token) |> json(200)
      assert [%{id: ^id}] = MetriOwl.Reviews.Templates.list(actor(t, admin))

      assert %{"data" => %{"enabled" => false, "name" => "Danke"}} =
               call(:patch, "/v1/templates/#{id}", t, token, %{enabled: false}) |> json(200)

      assert %{"data" => []} =
               call(:get, "/v1/reviews/#{review.id}/templates", t, editor_token(t, e)) |> json(200)

      assert %{"error" => "unprocessable"} =
               call(:post, "/v1/templates", t, token, %{name: " ", body: "y"}) |> json(422)

      assert %{"error" => "not_found"} =
               call(:patch, "/v1/templates/#{Ash.UUID.generate()}", t, token, %{}) |> json(404)
    end

    test "admins manage labels", %{t: t, admin: admin, editor: e} do
      token = full_token(t, admin)

      assert %{"data" => %{"id" => id, "slug" => "billing"}} =
               call(:post, "/v1/labels", t, token, %{name: "Abrechnung", slug: "billing"}) |> json(201)

      assert %{"error" => "unprocessable"} =
               call(:post, "/v1/labels", t, token, %{name: "Doppelt", slug: "billing"}) |> json(422)

      assert %{"data" => %{"enabled" => false}} =
               call(:patch, "/v1/labels/#{id}", t, token, %{enabled: false}) |> json(200)

      assert %{"data" => labels} = call(:get, "/v1/labels", t, editor_token(t, e)) |> json(200)
      refute id in Enum.map(labels, & &1["id"])
      assert %{"data" => all} = call(:get, "/v1/labels/all", t, token) |> json(200)
      assert id in Enum.map(all, & &1["id"])

      assert %{"error" => "missing_permission"} = call(:get, "/v1/labels/all", t, editor_token(t, e)) |> json(403)
    end
  end

  # ------------------------------------------------------------------------------------------------ files

  describe "files" do
    test "CSV export with content type, app access and permission", %{t: t, app: app, review: review, editor: e} do
      other = app_fixture(t, name: "Hidden App")
      hidden = review_fixture(t, other, body: "geheim")
      user = restricted_user(t, app, "viewer")
      token = api_token(t, user, ["reviews:read"])

      conn = call(:get, "/v1/reviews/export", t, token)
      assert conn.status == 200
      assert [type] = get_resp_header(conn, "content-type")
      assert type =~ "text/csv"
      assert [disposition] = get_resp_header(conn, "content-disposition")
      assert disposition =~ "attachment" and disposition =~ ".csv"
      assert conn.resp_body =~ review.body
      refute conn.resp_body =~ hidden.body

      json = call(:get, "/v1/reviews/export?format=json&rating=1", t, api_token(t, e, ["reviews:read"]))
      assert %{"count" => 1, "reviews" => [_]} = Jason.decode!(json.resp_body)

      assert %{"error" => "missing_permission"} =
               call(:get, "/v1/reviews/export", t, api_token(t, user, ["analytics:read"])) |> json(403)
    end

    test "hand-off attachments", %{t: t, app: app, review: review, editor: e} do
      handoff =
        create!(t, MetriOwl.Public.SupportHandoff, %{
          review_id: review.id,
          public_token_hash: "hash#{unique()}",
          display_code: "MO-#{unique()}",
          expires_at: DateTime.add(DateTime.utc_now(), 86_400, :second),
          state: "submitted"
        })

      dir = Path.join(MetriOwl.Env.tenant_files_dir(t.id), "handoff")
      File.mkdir_p!(dir)
      file = Path.join(dir, "api-test-#{unique()}.pdf")
      File.write!(file, "%PDF-1.4 test")
      on_exit(fn -> File.rm(file) end)

      submission =
        create!(t, MetriOwl.Public.SupportHandoffSubmission, %{
          handoff_id: handoff.id,
          details: "Screenshot",
          attachment_path: file,
          attachment_name: "bericht.pdf",
          attachment_content_type: "application/pdf",
          submitted_at: DateTime.utc_now()
        })

      token = api_token(t, e, ["reviews:read"])
      conn = call(:get, "/v1/reviews/#{review.id}/handoff-attachments/#{submission.id}", t, token)
      assert conn.status == 200
      assert [type] = get_resp_header(conn, "content-type")
      assert type =~ "application/pdf"
      assert conn.resp_body == "%PDF-1.4 test"

      other_review = review_fixture(t, app)

      assert %{"error" => "not_found"} =
               call(:get, "/v1/reviews/#{other_review.id}/handoff-attachments/#{submission.id}", t, token) |> json(404)

      restricted = restricted_user(t, app_fixture(t), "viewer")

      assert %{"error" => "not_found"} =
               call(
                 :get,
                 "/v1/reviews/#{review.id}/handoff-attachments/#{submission.id}",
                 t,
                 api_token(t, restricted, ["reviews:read"])
               )
               |> json(404)

      assert %{"error" => "missing_permission"} =
               call(
                 :get,
                 "/v1/reviews/#{review.id}/handoff-attachments/#{submission.id}",
                 t,
                 api_token(t, e, ["analytics:read"])
               )
               |> json(403)
    end
  end

  # ------------------------------------------------------------------------------------------------ MCP

  describe "MCP" do
    test "the operations are tools with the same rules", %{t: t, review: review, editor: e, editor2: e2} do
      token = editor_token(t, e)

      list = mcp(t, token, "reviews_queue_list", %{rating: 1, limit: 5})
      assert %{"data" => rows} = list["result"]["structuredContent"]
      assert review.id in Enum.map(rows, & &1["id"])

      claim = mcp(t, token, "reviews_review_claim", %{id: review.id})
      assert claim["result"]["structuredContent"]["data"]["assignedUserId"] == e.id

      refused = mcp(t, editor_token(t, e2), "reviews_review_claim", %{id: review.id})
      assert refused["result"]["isError"] == true
      assert hd(refused["result"]["content"])["text"] =~ "already assigned"

      export = mcp(t, token, "reviews_export_download", %{})
      assert export["result"]["isError"] == true or export["error"]
    end
  end
end
