defmodule MetriOwlWeb.Reviews.APINoteReopenTest do
  @moduledoc """
  `reviews_review_note_add` and `reviews_review_reopen` (spec `api/rest-v1`, „Interne Notizen und Wiedereröffnen von
  Reviews“, task 2.6 of `add-mobile-apps`): the note shows in the web and in the detail, „done“ is undone with the
  status before, the same rules as in the web (app access, assignee, audit), viewers 403, tenant B never reaches A.
  """
  use MetriOwlWeb.ConnCase, async: false

  import MetriOwl.PublicFixtures
  import MetriOwl.ReviewsFixtures
  import Phoenix.LiveViewTest

  require Ash.Query

  alias MetriOwl.Reviews.Records

  @scopes ["analytics:read", "reviews:read", "reviews:write", "notes:write"]

  setup do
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

    MetriOwl.ReviewsFakes.install()
    t = TestTenants.a()
    editor = user_fixture(t, role: "editor")
    app = app_fixture(t, name: "Notes App")
    review = review_fixture(t, app, status: "notified")
    %{t: t, b: TestTenants.b(), editor: editor, app: app, review: review}
  end

  defp call(method, path, tenant, token, body, headers \\ []) do
    conn =
      build_conn()
      |> api_headers(tenant, token)
      |> put_req_header("content-type", "application/json")

    conn = Enum.reduce(headers, conn, fn {k, v}, c -> put_req_header(c, k, v) end)
    dispatch(conn, MetriOwlWeb.Endpoint, method, "/api" <> path, Jason.encode!(body))
  end

  defp fresh(t, review), do: Records.get_review(t.id, review.id)

  describe "reviews_review_note_add" do
    test "a note of an editor shows in the web and in the review detail, audited", %{
      t: t,
      editor: editor,
      review: review
    } do
      token = api_token(t, editor, @scopes)
      before = fresh(t, review).edit_version

      assert %{"data" => %{"noteId" => note_id, "reviewId" => review_id}} =
               call(:post, "/v1/reviews/#{review.id}/internal-notes", t, token, %{body: "  Kunde anrufen  "})
               |> json_response(201)

      assert review_id == review.id
      assert fresh(t, review).edit_version == before + 1
      assert audit_exists?(t, "review.note_added", review.id, user_id: editor.id)

      assert %{"data" => %{"notes" => [%{"id" => ^note_id, "body" => "Kunde anrufen"}]}} =
               build_conn()
               |> api_headers(t, token)
               |> get("/api/v1/reviews/#{review.id}")
               |> json_response(200)

      {:ok, _view, html} = build_conn() |> log_in_user(t, editor) |> live(~p"/reviews/#{review.id}")
      assert html =~ "Kunde anrufen"
    end

    test "the web limits apply: empty and too long notes are refused", %{t: t, editor: editor, review: review} do
      token = api_token(t, editor, @scopes)

      assert %{"error" => "validation_failed"} =
               call(:post, "/v1/reviews/#{review.id}/internal-notes", t, token, %{body: ""}) |> json_response(422)

      assert %{"error" => "validation_failed"} =
               call(:post, "/v1/reviews/#{review.id}/internal-notes", t, token, %{body: String.duplicate("x", 4001)})
               |> json_response(422)

      assert %{"error" => "unprocessable"} =
               call(:post, "/v1/reviews/#{review.id}/internal-notes", t, token, %{body: "   "}) |> json_response(422)
    end

    test "honours Idempotency-Key: the same request adds one note", %{t: t, editor: editor, review: review} do
      token = api_token(t, editor, @scopes)
      headers = [{"idempotency-key", "note-#{System.unique_integer([:positive])}"}]
      path = "/v1/reviews/#{review.id}/internal-notes"

      first = call(:post, path, t, token, %{body: "Einmal"}, headers) |> json_response(201)
      assert call(:post, path, t, token, %{body: "Einmal"}, headers) |> json_response(201) == first

      notes =
        MetriOwl.Reviews.ReviewNote
        |> Ash.Query.filter(review_id == ^review.id)
        |> Ash.read!(MetriOwl.Tenancy.system_opts(t.id))

      assert length(notes) == 1
    end

    test "viewer 403, without notes:write 403, app without access 403, tenant B 404", %{
      t: t,
      b: b,
      editor: editor,
      review: review
    } do
      viewer = user_fixture(t, role: "viewer")
      open_matrix!(t)
      viewer_token = api_token(t, viewer, MetriOwl.Auth.Permissions.names())
      path = "/v1/reviews/#{review.id}/internal-notes"

      assert call(:post, path, t, viewer_token, %{body: "x"}).status == 403

      no_notes = api_token(t, editor, ["reviews:read", "reviews:write"])

      assert %{"error" => "missing_permission"} =
               call(:post, path, t, no_notes, %{body: "x"}) |> json_response(403)

      restricted = user_fixture(t, role: "editor", access_all_apps: false)
      assert call(:post, path, t, api_token(t, restricted, @scopes), %{body: "x"}).status == 403

      b_token = full_token(b, TestTenants.admin(b))
      assert call(:post, path, b, b_token, %{body: "x"}) |> json_response(404)
    end
  end

  describe "reviews_review_reopen" do
    test "done and reopened at once: back in the queue with the status before, audited", %{
      t: t,
      editor: editor,
      app: app,
      review: review
    } do
      token = api_token(t, editor, @scopes)

      assert %{"data" => %{"status" => "no_reply"}} =
               call(:post, "/v1/reviews/#{review.id}/status", t, token, %{status: "no_reply"}) |> json_response(200)

      assert %{"data" => %{"status" => "notified", "id" => id}} =
               call(:post, "/v1/reviews/#{review.id}/reopen", t, token, %{}) |> json_response(200)

      assert id == review.id
      assert fresh(t, review).status == "notified"
      assert audit_exists?(t, "review.reopened", review.id, user_id: editor.id)

      %{"data" => open} =
        build_conn()
        |> api_headers(t, token)
        |> get("/api/v1/reviews/queue?appId=#{app.id}")
        |> json_response(200)

      assert review.id in Enum.map(open, & &1["id"])
    end

    test "ignored with a draft: back to draft_ready", %{t: t, editor: editor, app: app} do
      review = review_fixture(t, app, status: "draft_ready")
      token = api_token(t, editor, @scopes)
      call(:post, "/v1/reviews/#{review.id}/status", t, token, %{status: "ignored"}) |> json_response(200)

      assert %{"data" => %{"status" => "draft_ready"}} =
               call(:post, "/v1/reviews/#{review.id}/reopen", t, token, %{}) |> json_response(200)
    end

    test "without an audit entry the status is derived (new without delivery)", %{t: t, editor: editor, app: app} do
      review = review_fixture(t, app, status: "no_reply")
      token = api_token(t, editor, @scopes)

      assert %{"data" => %{"status" => "new"}} =
               call(:post, "/v1/reviews/#{review.id}/reopen", t, token, %{}) |> json_response(200)
    end

    test "an open review cannot be reopened", %{t: t, editor: editor, review: review} do
      token = api_token(t, editor, @scopes)

      assert %{"error" => "unprocessable", "detail" => detail} =
               call(:post, "/v1/reviews/#{review.id}/reopen", t, token, %{}) |> json_response(422)

      assert detail =~ "not marked done"
    end

    test "same rules as marking: a colleague's review 403, viewer 403, tenant B 404", %{
      t: t,
      b: b,
      editor: editor,
      app: app
    } do
      review = review_fixture(t, app, status: "no_reply")
      colleague = user_fixture(t, role: "editor")

      {:ok, _} =
        Records.claim_version(t.id, review.id, review.edit_version, %{
          assigned_user_id: colleague.id,
          assigned_at: Records.now()
        })

      path = "/v1/reviews/#{review.id}/reopen"

      assert %{"error" => "forbidden"} =
               call(:post, path, t, api_token(t, editor, @scopes), %{}) |> json_response(403)

      viewer = user_fixture(t, role: "viewer")
      open_matrix!(t)
      assert call(:post, path, t, api_token(t, viewer, MetriOwl.Auth.Permissions.names()), %{}).status == 403

      assert call(:post, path, b, full_token(b, TestTenants.admin(b)), %{}) |> json_response(404)
      assert fresh(t, review).status == "no_reply"

      assert %{"data" => %{"status" => "new"}} =
               call(:post, path, t, api_token(t, colleague, @scopes), %{}) |> json_response(200)
    end
  end
end
