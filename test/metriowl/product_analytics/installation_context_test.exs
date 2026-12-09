defmodule MetriOwl.ProductAnalytics.InstallationContextTest do
  # Task 2.1: `Signals.installation_context/4` for the support area.
  use MetriOwl.DataCase, async: false

  import MetriOwl.ProductAnalyticsFixtures

  alias MetriOwl.ProductAnalytics.{ErrorReports, Keys, Signals}

  setup do
    tenant = TestTenants.a()
    app = app_fixture(tenant)
    key = key_fixture(tenant, app)
    {:ok, resolved} = Keys.resolve(key.key)
    %{tenant: tenant, app: app, key: key, resolved: resolved}
  end

  defp report_error(resolved, session, message, extra \\ %{}) do
    {:ok, _} =
      ErrorReports.ingest(
        resolved,
        Map.merge(
          %{
            "errorMessage" => message,
            "errorType" => "DecodingError",
            "stackTrace" => "0 MyApp 0x0001 main + 12",
            "sessionId" => session,
            "severity" => "error",
            "appVersion" => "2.4.0"
          },
          extra
        )
      )
  end

  test "version, device, feature state, the last event names of the session and the last errors", ctx do
    id = "install-context-1"
    session = swift_session_id()
    now = DateTime.utc_now()

    ingest!(ctx.key, [
      swift_event("feature_state",
        at: DateTime.add(now, -300),
        session_id: session,
        props: %{"installation_id" => id, "absences" => 1, "export" => 0}
      ),
      swift_event("app_started",
        at: DateTime.add(now, -200),
        session_id: session,
        version: "2.5.0",
        build: "250",
        props: %{"installation_id" => id}
      ),
      swift_event("paywall_shown",
        at: DateTime.add(now, -100),
        session_id: session,
        props: %{"installation_id" => id, "plan" => "pro", "email" => "max@example.com"}
      ),
      swift_event("purchase_failed",
        at: DateTime.add(now, -50),
        session_id: session,
        version: "2.5.0",
        build: "250",
        props: %{"installation_id" => id}
      )
    ])

    for i <- 1..7, do: report_error(ctx.resolved, session, "Decoding failed #{i}")

    context = Signals.installation_context(ctx.tenant.id, ctx.app.id, id, session)

    assert %{
             platform: "ios",
             app_version: "2.5.0",
             app_build: "250",
             os_name: "iOS",
             os_version: "26.1",
             device_model: "iPhone17,3",
             is_debug: false
           } = context

    assert context.feature_state == %{"absences" => true, "export" => false}
    assert %DateTime{} = context.feature_state_at
    assert %DateTime{} = context.last_seen_at

    # newest first, names and times only, no properties anywhere
    assert Enum.map(context.recent_events, & &1.name) == [
             "purchase_failed",
             "paywall_shown",
             "app_started",
             "feature_state"
           ]

    assert Enum.all?(context.recent_events, &(Map.keys(&1) |> Enum.sort() == [:at, :name]))
    refute inspect(context) =~ "max@example.com"
    refute inspect(context) =~ "pro"

    assert length(context.recent_errors) == 5

    assert [%{error_type: "DecodingError", message: "Decoding failed 7", severity: "error", app_version: "2.4.0"} | _] =
             context.recent_errors

    assert Enum.all?(context.recent_errors, &is_binary(&1.id))
  end

  test "limits for events and errors, and long error messages are cut", ctx do
    id = "install-context-2"
    session = swift_session_id()

    for n <- 1..6,
        do: ingest!(ctx.key, [swift_event("event_#{n}", session_id: session, props: %{"installation_id" => id})])

    report_error(ctx.resolved, session, String.duplicate("x", 3000))

    context = Signals.installation_context(ctx.tenant.id, ctx.app.id, id, session, events: 3, errors: 1)
    assert length(context.recent_events) == 3
    assert [%{message: message}] = context.recent_errors
    assert String.length(message) <= 500

    assert %{recent_events: [], recent_errors: []} =
             Signals.installation_context(ctx.tenant.id, ctx.app.id, id, session, events: 0, errors: 0)
  end

  test "an unknown or malformed installation gives nil, a missing session only no events", ctx do
    id = "install-context-3"
    session = swift_session_id()
    ingest!(ctx.key, [swift_event("app_started", session_id: session, props: %{"installation_id" => id})])
    report_error(ctx.resolved, session, "Boom")

    assert Signals.installation_context(ctx.tenant.id, ctx.app.id, "install-unknown", session) == nil
    assert Signals.installation_context(ctx.tenant.id, ctx.app.id, "no", session) == nil
    assert Signals.installation_context(ctx.tenant.id, ctx.app.id, "a b c d e f g h", session) == nil

    # the id is matched like the ingestion does: case-insensitive
    assert %{platform: "ios"} = Signals.installation_context(ctx.tenant.id, ctx.app.id, "  INSTALL-CONTEXT-3 ", session)

    for missing <- [nil, "", "no-such-session"] do
      assert %{recent_events: [], device_model: "", app_version: "2.4.0", recent_errors: [%{message: "Boom"}]} =
               Signals.installation_context(ctx.tenant.id, ctx.app.id, id, missing)
    end
  end

  test "another installation's session shows none of its events, another app's installation is unknown", ctx do
    mine = "install-mine-0001"
    theirs = "install-theirs-01"
    my_session = swift_session_id()
    their_session = swift_session_id()

    ingest!(ctx.key, [swift_event("my_event", session_id: my_session, props: %{"installation_id" => mine})])

    ingest!(ctx.key, [
      swift_event("secret_event", session_id: their_session, props: %{"installation_id" => theirs})
    ])

    report_error(ctx.resolved, their_session, "Their crash")

    context = Signals.installation_context(ctx.tenant.id, ctx.app.id, mine, their_session)
    assert context.recent_events == []
    assert context.recent_errors == []
    assert context.device_model == ""

    # own events and errors still work with the own session
    assert [%{name: "my_event"}] =
             Signals.installation_context(ctx.tenant.id, ctx.app.id, mine, my_session).recent_events

    # the same installation id under another app of the tenant is unknown
    other_app = app_fixture(ctx.tenant)
    assert Signals.installation_context(ctx.tenant.id, other_app.id, mine, my_session) == nil
  end

  test "another tenant never answers for this tenant's installation", ctx do
    id = "install-tenant-01"
    session = swift_session_id()
    ingest!(ctx.key, [swift_event("app_started", session_id: session, props: %{"installation_id" => id})])
    assert %{platform: "ios"} = Signals.installation_context(ctx.tenant.id, ctx.app.id, id, session)

    b = TestTenants.b()
    assert Signals.installation_context(b.id, ctx.app.id, id, session) == nil
  end
end
