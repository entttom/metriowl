defmodule MetriOwlWeb.Intelligence.AnomalyAcknowledgeAPITest do
  @moduledoc """
  `intelligence_anomaly_acknowledge` (spec `api/rest-v1`, „Auffälligkeiten zur Kenntnis nehmen“, task 2.8 of
  `add-mobile-apps`): editors acknowledge an open anomaly of their apps without a manage permission (Ash action
  `:acknowledge`), the web shows the same state, viewers get 403, other states stay `intelligence_anomaly_state_set`.
  """
  use MetriOwlWeb.ConnCase, async: false

  import MetriOwl.IntelligenceFixtures
  import MetriOwl.PublicFixtures
  import Phoenix.LiveViewTest

  require Ash.Query

  alias MetriOwl.Intelligence.AbuseSignal

  setup do
    a = TestTenants.a()
    app = app_fixture(a, name: "Anomaly App")
    other = app_fixture(a, name: "Other Anomaly App")
    editor = restricted_user(a, [app.id])
    %{a: a, b: TestTenants.b(), app: app, other: other, editor: editor}
  end

  defp signal(tenant, app, state \\ "open") do
    create!(tenant, AbuseSignal, %{
      app_id: app.id,
      window_start: "2026-12-01",
      window_end: "2026-12-02",
      signal_type: "burst",
      score: 80.0,
      severity: "warning",
      summary: "Viele 1-Sterne-Bewertungen",
      evidence_json: ~s({"count":12}),
      state: state
    })
  end

  defp acknowledge(tenant, token, id, headers \\ []) do
    conn =
      build_conn()
      |> api_headers(tenant, token)
      |> put_req_header("content-type", "application/json")

    conn
    |> then(&Enum.reduce(headers, &1, fn {k, v}, c -> put_req_header(c, k, v) end))
    |> post("/api/v1/intelligence/anomalies/#{id}/acknowledge", "{}")
  end

  defp state(tenant, id), do: Ash.get!(AbuseSignal, id, MetriOwl.Tenancy.system_opts(tenant.id)).state

  test "an editor acknowledges an open anomaly; the web shows it as acknowledged; audited", %{
    a: a,
    app: app,
    editor: editor
  } do
    s = signal(a, app)
    token = api_token(a, editor, ["intelligence:write"])

    assert %{"data" => %{"id" => id, "state" => "acknowledged", "evidence" => %{"count" => 12}}} =
             a |> acknowledge(token, s.id) |> json_response(200)

    assert id == s.id
    assert state(a, s.id) == "acknowledged"
    assert MetriOwl.ReviewsFixtures.audit_exists?(a, "intelligence.anomaly_acknowledged", s.id, user_id: editor.id)

    {:ok, view, _html} = live(log_in_user(build_conn(), a, TestTenants.admin(a)), "/intelligence?tab=status")
    assert has_element?(view, "option[value=acknowledged][selected]")

    # Again: stays acknowledged, no second audit entry.
    assert %{"data" => %{"state" => "acknowledged"}} = a |> acknowledge(token, s.id) |> json_response(200)

    entries =
      MetriOwl.Accounts.AuditLog
      |> Ash.Query.filter(event == "intelligence.anomaly_acknowledged" and entity_id == ^s.id)
      |> Ash.read!(MetriOwl.Tenancy.system_opts(a.id))

    assert length(entries) == 1
  end

  test "a dismissed anomaly is not reopened by acknowledging", %{a: a, app: app, editor: editor} do
    s = signal(a, app, "dismissed")
    token = api_token(a, editor, ["intelligence:write"])

    assert %{"error" => "unprocessable"} = a |> acknowledge(token, s.id) |> json_response(422)
    assert state(a, s.id) == "dismissed"
  end

  test "editors still cannot set other states (manage permission)", %{a: a, app: app, editor: editor} do
    s = signal(a, app)
    open_matrix!(a)
    token = api_token(a, editor, MetriOwl.Auth.Permissions.names())

    conn =
      build_conn()
      |> api_headers(a, token)
      |> put_req_header("content-type", "application/json")
      |> post("/api/v1/intelligence/anomalies/#{s.id}/state", Jason.encode!(%{state: "dismissed"}))

    assert conn.status == 403
    assert state(a, s.id) == "open"
  end

  test "the Ash policy: editors only acknowledge, admins keep the other actions", %{a: a, app: app, editor: editor} do
    s = signal(a, app)
    editor_opts = MetriOwl.Tenancy.opts(actor(a, editor))

    assert {:error, %Ash.Error.Forbidden{}} =
             s |> Ash.Changeset.for_update(:update, %{state: "dismissed"}, editor_opts) |> Ash.update(editor_opts)

    assert {:ok, %{state: "acknowledged"}} =
             s |> Ash.Changeset.for_update(:acknowledge, %{}, editor_opts) |> Ash.update(editor_opts)
  end

  test "viewer 403, an app without access 404, tenant B 404", %{a: a, b: b, app: app, other: other, editor: editor} do
    s = signal(a, app)
    foreign = signal(a, other)

    viewer = user_fixture(a, role: "viewer")
    open_matrix!(a)
    assert a |> acknowledge(api_token(a, viewer, MetriOwl.Auth.Permissions.names()), s.id) |> json_response(403)

    token = api_token(a, editor, ["intelligence:write"])
    assert a |> acknowledge(token, foreign.id) |> json_response(404)
    assert state(a, foreign.id) == "open"

    assert b |> acknowledge(full_token(b, TestTenants.admin(b)), s.id) |> json_response(404)
    assert state(a, s.id) == "open"
  end

  test "honours Idempotency-Key", %{a: a, app: app, editor: editor} do
    s = signal(a, app)
    token = api_token(a, editor, ["intelligence:write"])
    headers = [{"idempotency-key", "ack-#{System.unique_integer([:positive])}"}]

    first = a |> acknowledge(token, s.id, headers) |> json_response(200)
    assert a |> acknowledge(token, s.id, headers) |> json_response(200) == first
  end
end
