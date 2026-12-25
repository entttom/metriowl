defmodule MetriOwl.ProductAnalytics.MetricsTest do
  use MetriOwl.DataCase, async: false

  import MetriOwl.Fixtures
  import MetriOwl.ProductAnalyticsFixtures

  alias MetriOwl.ProductAnalytics.{
    Config,
    Events,
    Features,
    Filters,
    Maintenance,
    Metrics,
    RetentionAnalysis,
    Signals
  }

  alias MetriOwl.TestTenants

  defp today, do: Date.utc_today()

  setup do
    tenant = TestTenants.a()
    app = app_fixture(tenant)
    key = key_fixture(tenant, app)
    %{tenant: tenant, app: app, key: key, admin: admin_actor(tenant)}
  end

  defp at(days_ago, hour \\ 12), do: DateTime.new!(Date.add(today(), -days_ago), Time.new!(hour, 0, 0), "Etc/UTC")

  # Sends an event "days_ago" days back (validation uses that day as "now", like a device sending on time).
  defp track(key, name, days_ago, opts \\ []) do
    install = Keyword.get(opts, :install)
    props = Keyword.get(opts, :props, %{})
    props = if install, do: Map.put(props, "installation_id", install), else: props
    time = at(days_ago, Keyword.get(opts, :hour, 12))

    event =
      swift_event(name,
        at: time,
        session_id: Keyword.get_lazy(opts, :session, fn -> swift_session_id(time) end),
        version: Keyword.get(opts, :version, "2.4.0"),
        os: Keyword.get(opts, :os, "iOS"),
        props: props
      )

    ingest!(key, [event], now: DateTime.add(time, 60))
  end

  defp filters(app, params \\ %{}), do: Filters.parse(Map.merge(%{"app" => app.id}, params), today())

  describe "dashboard-wide filters" do
    test "debug only, event name and device filter the raw period", %{admin: admin, app: app, key: key} do
      t = at(1)
      ingest!(key, [swift_event("a", at: t, debug: true, session_id: "11")], now: DateTime.add(t, 60))
      ingest!(key, [swift_event("a", at: t, session_id: "12", device: "iPad16,1")], now: DateTime.add(t, 60))
      ingest!(key, [swift_event("b", at: t, session_id: "12", device: "iPad16,1")], now: DateTime.add(t, 60))
      ingest!(key, [swift_event("b", at: t, session_id: "13")], now: DateTime.add(t, 60))

      events = fn params -> Metrics.overview(admin, filters(app, Map.put(params, "range", "7d"))).current end

      assert events.(%{}).events == 3
      assert events.(%{"debug" => "1"}).events == 4
      assert events.(%{"debug" => "only"}).events == 1
      assert %{events: 2, sessions: 2} = events.(%{"event_name" => "b"})
      assert %{events: 2, sessions: 1} = events.(%{"device" => "iPad16,1"})
    end
  end

  describe "several apps" do
    test "by_app compares the apps, equal versions stay apart", %{tenant: tenant, admin: admin, app: app, key: key} do
      other = app_fixture(tenant)
      other_key = key_fixture(tenant, other)
      quiet = app_fixture(tenant)
      quiet_key = key_fixture(tenant, quiet)

      for {install, day} <- [{"install-a1", 1}, {"install-a2", 2}, {"install-a1", 9}],
          do: track(key, "x", day, install: install)

      track(other_key, "x", 1, install: "install-a1")
      track(quiet_key, "x", 9, install: "install-q1")
      all = Filters.parse(%{"range" => "7d"}, today())

      assert [first, second, third] = Metrics.by_app(admin, all)
      assert %{active_installations: 2, installations_change: 1.0, sessions: 2, sessions_change: 1.0, events: 2} = first
      assert first.app_id == app.id
      assert %{active_installations: 1, installations_change: nil, sessions: 1, events: 1} = second
      assert second.app_id == other.id

      assert %{active_installations: 0, installations_change: -1.0, sessions: 0, sessions_change: -1.0, events: 0} =
               third

      assert third.app_id == quiet.id

      # the sum is the figure of the overview
      assert Metrics.overview(admin, all).current.active_installations == 3

      apps = Metrics.apps(admin)
      assert Metrics.mixed?(all, apps)
      refute Metrics.mixed?(filters(app), apps)
      refute Metrics.mixed?(all, Enum.filter(apps, &(&1.app.id == app.id)))
    end

    test "installations are not available without ids, sessions are", %{admin: admin, key: key} do
      track(key, "x", 1)

      assert [%{active_installations: nil, installations_change: nil, sessions: 1}] =
               Metrics.by_app(admin, Filters.parse(%{"range" => "7d"}, today()))
    end

    test "only accessible apps", %{tenant: tenant, app: app, key: key} do
      other = app_fixture(tenant)
      track(key, "x", 1)
      track(key_fixture(tenant, other), "x", 1)
      viewer = %{admin_actor(tenant) | app_ids: [app.id]}
      assert [%{app_id: id}] = Metrics.by_app(viewer, Filters.parse(%{"range" => "7d"}, today()))
      assert id == app.id
      assert Metrics.by_app(admin_actor(TestTenants.b()), Filters.parse(%{"range" => "7d"}, today())) == []
    end
  end

  describe "granularity, users and session duration" do
    test "hours, months, the daily user hash and the median duration", %{admin: admin, app: app, key: key} do
      t = at(0, 9)
      client = %{ip: "203.0.113.9", user_agent: nil}
      e = &swift_event(&1, at: &2, session_id: "77")
      ingest!(key, [e.("a", t), e.("b", DateTime.add(t, 90))], now: DateTime.add(t, 120), client: client)
      ingest!(key, [swift_event("c", at: at(40), session_id: "78")], now: DateTime.add(at(40), 60), client: client)

      today = Filters.parse(%{"app" => app.id, "range" => "today"}, today(), NaiveDateTime.new!(today(), ~T[23:30:00]))
      assert today.granularity == :hour
      hours = Metrics.series(admin, today, now: NaiveDateTime.new!(today(), ~T[23:30:00]))
      assert length(hours) == 24
      assert %{events: 2, sessions: 1, users: 1} = Enum.find(hours, &(&1.date.hour == 9))

      ov = Metrics.overview(admin, today).current
      assert ov.users == 1.0
      assert ov.median_duration_s == 90.0

      months = Metrics.series(admin, filters(app, %{"range" => "90d", "g" => "month"}))
      assert months |> Enum.map(& &1.events) |> Enum.sum() == 3
      assert Enum.all?(months, &match?(%Date{day: 1}, &1.date))
    end

    test "the comparison chart counts several events per bucket", %{admin: admin, app: app, key: key} do
      track(key, "a", 1)
      track(key, "a", 1)
      track(key, "b", 2)

      %{series: [a, b]} = Events.compare(admin, filters(app, %{"range" => "7d"}), ["a", "b"])
      assert Enum.sum(a.values) == 2 and Enum.sum(b.values) == 1
    end
  end

  describe "review round 1" do
    test "debug builds are deleted after their own shorter period", %{tenant: t, app: app, key: key} do
      {:ok, _} = Config.update(admin_actor(t), %{"raw_retention_days" => "90", "debug_raw_retention_days" => "7"})
      time = at(20)
      ingest!(key, [swift_event("dbg", at: time, debug: true)], now: DateTime.add(time, 60))
      ingest!(key, [swift_event("rel", at: time)], now: DateTime.add(time, 60))

      Maintenance.run(t.id, today: today())
      names = Events.top(admin_actor(t), filters(app, %{"range" => "30d", "debug" => "1"})) |> Enum.map(& &1.name)
      assert "rel" in names
      refute "dbg" in names
    end
  end

  describe "overview" do
    test "distinct active installations are not the sum of daily actives", %{admin: admin, app: app, key: key} do
      # two installations active on each of the last 3 days, one more only today
      for days_ago <- 0..2,
          install <- ["install-aaaa", "install-bbbb"],
          do: track(key, "app_started", days_ago, install: install)

      track(key, "app_started", 0, install: "install-cccc")

      f = filters(app, %{"range" => "7d"})
      daily = Metrics.daily(admin, f)
      assert daily |> Enum.map(&(&1.active_installations || 0)) |> Enum.sum() == 7

      overview = Metrics.overview(admin, f)
      assert overview.current.active_installations == 3
      assert overview.windows.d1 == 3
      assert overview.windows.d7 == 3
      assert overview.current.events == 7
      assert overview.current.sessions == 7
      assert_in_delta overview.current.events_per_session, 1.0, 0.001
      assert overview.current.coverage == 1.0
    end

    test "new vs. returning and the comparison with the previous period", %{admin: admin, app: app, key: key} do
      track(key, "x", 10, install: "install-old1")
      track(key, "x", 2, install: "install-old1")
      track(key, "x", 1, install: "install-new1")

      overview = Metrics.overview(admin, filters(app, %{"range" => "7d"}))
      assert overview.current.active_installations == 2
      assert overview.current.new_installations == 1
      assert overview.current.returning_installations == 1
      assert overview.previous.active_installations == 1
      assert overview.change.active_installations == 1.0

      today = Enum.find(Metrics.daily(admin, filters(app, %{"range" => "7d"})), &(&1.date == Date.add(today(), -1)))
      assert today.new_installations == 1
      assert today.returning_installations == 0
    end

    test "without installation ids installation figures are not available", %{admin: admin, app: app, key: key} do
      track(key, "x", 0)
      track(key, "y", 0)

      overview = Metrics.overview(admin, filters(app))
      assert overview.current.events == 2
      assert overview.current.sessions == 2
      assert overview.current.active_installations == nil
      assert overview.current.new_installations == nil
      refute overview.has_installations
      assert Enum.all?(Metrics.daily(admin, filters(app)), &is_nil(&1.active_installations))
    end

    test "debug events are excluded unless requested; version filter", %{admin: admin, app: app, key: key} do
      track(key, "x", 0, install: "install-rel1", version: "2.4.0")
      track(key, "x", 0, install: "install-rel2", version: "2.5.0")

      ingest!(key, [swift_event("x", debug: true, props: %{"installation_id" => "install-dbg1"})])

      assert Metrics.overview(admin, filters(app)).current.active_installations == 2
      assert Metrics.overview(admin, filters(app, %{"debug" => "1"})).current.active_installations == 3
      assert Metrics.overview(admin, filters(app, %{"version" => "2.5.0"})).current.active_installations == 1

      rows = Metrics.breakdown(admin, filters(app), :app_version)
      assert Enum.map(rows, &{&1.value, &1.active_installations}) |> Enum.sort() == [{"2.4.0", 1}, {"2.5.0", 1}]
      assert Enum.all?(rows, &(&1.share == 0.5))
    end
  end

  describe "events" do
    test "top events, series and property filter", %{admin: admin, app: app, key: key} do
      track(key, "absence_created", 0, install: "install-aaaa", props: %{"kind" => "vacation"})
      track(key, "absence_created", 1, install: "install-aaaa", props: %{"kind" => "sick"})
      track(key, "absence_created", 1, install: "install-bbbb", props: %{"kind" => "vacation"})
      track(key, "expense_created", 0, install: "install-bbbb")

      [first, second] = Events.top(admin, filters(app, %{"range" => "7d"}))
      assert %{name: "absence_created", events: 3, installations: 2} = first
      assert %{name: "expense_created", events: 1} = second

      vacation =
        Events.top(admin, filters(app, %{"range" => "7d", "prop_key" => "kind", "prop_value" => "vacation"}))

      assert [%{name: "absence_created", events: 2}] = vacation

      series = Events.series(admin, filters(app, %{"range" => "7d", "event" => "absence_created"}))
      assert Enum.find(series, &(&1.date == Date.add(today(), -1))).events == 2
      assert length(series) == 7

      props = Events.properties(admin, filters(app, %{"range" => "7d", "event" => "absence_created"}))
      assert %{key: "kind", value: "vacation", events: 2} in props
    end
  end

  describe "feature adoption" do
    test "last known state per installation, stale states and active installations", %{admin: admin, app: app, key: key} do
      {:ok, _} =
        Features.save(admin, %{app_id: app.id, key: "absences", label: "Abwesenheiten", usage_events: "absence_created"})

      {:ok, _} = Features.save(admin, %{app_id: app.id, key: "ai", label: "KI-Generierung"})

      # a: absences on, ai off – then turns absences off (newest state wins)
      track(key, "feature_state", 3, install: "install-aaaa", props: %{"absences" => 1, "ai" => 0})
      track(key, "feature_state", 2, install: "install-aaaa", props: %{"absences" => 0, "ai" => 0})
      # b: both on
      track(key, "feature_state", 2, install: "install-bbbb", props: %{"absences" => 1, "ai" => 1, "custom" => 1})
      track(key, "absence_created", 1, install: "install-bbbb")
      track(key, "absence_created", 0, install: "install-bbbb")
      # c: active, but never reported a state
      track(key, "app_started", 0, install: "install-cccc")

      adoption = Features.adoption(admin, filters(app, %{"range" => "7d"}))
      absences = Enum.find(adoption.features, &(&1.key == "absences"))
      ai = Enum.find(adoption.features, &(&1.key == "ai"))

      assert absences.reporting == 2
      assert absences.enabled == 1
      assert absences.share_reporting == 0.5
      assert absences.usage_count == 2
      assert absences.usage_installations == 1
      assert ai.enabled == 1
      assert adoption.totals.active == 3
      assert adoption.totals.active_with_state == 2
      assert_in_delta adoption.totals.state_coverage, 2 / 3, 0.001
      assert_in_delta absences.share_active, 1 / 3, 0.001
      assert Enum.map(adoption.discovered, & &1.key) == ["custom"]

      [version] = Features.by_version(admin, filters(app))
      assert %{version: "2.4.0", installations: 2} = version
      assert %{reporting: 2, enabled: 1, share: 0.5} = version.features["absences"]

      # the states (two days old, so independent of the time of day) become stale with a shorter validity
      {:ok, _} = Config.update(admin, %{"feature_state_max_age_days" => "1"})
      stale = Features.adoption(admin, filters(app, %{"range" => "7d"}))
      absences = Enum.find(stale.features, &(&1.key == "absences"))
      assert absences.reporting == 0
      assert absences.stale == 2
    end

    test "feature definitions are not limited to fixed keys and are admin-only", %{tenant: t, admin: admin, app: app} do
      editor = actor(t, user_fixture(t, %{role: "editor"}))
      assert {:error, %MetriOwl.UserError{}} = Features.save(editor, %{key: "x", label: "X"})
      assert {:ok, global} = Features.save(admin, %{key: "notifications", label: "Mitteilungen"})
      assert {:ok, _} = Features.save(admin, %{app_id: app.id, key: "my.custom-feature_2", label: "Custom"})
      assert {:error, _} = Features.save(admin, %{key: "Bad Key", label: "X"})
      assert {:error, _} = Features.save(admin, %{key: "notifications", label: "again"})
      assert Enum.map(Features.list(admin, app.id), & &1.key) |> Enum.sort() == ["my.custom-feature_2", "notifications"]
      assert :ok = Features.delete(admin, global.id)
    end
  end

  describe "retention" do
    test "day-N retention over observable cohorts", %{admin: admin, app: app, key: key} do
      # cohort 10 days ago: a returns on day 1 and day 7, b never, c on day 1
      track(key, "x", 10, install: "install-aaaa")
      track(key, "x", 9, install: "install-aaaa")
      track(key, "x", 3, install: "install-aaaa")
      track(key, "x", 10, install: "install-bbbb")
      track(key, "x", 10, install: "install-cccc")
      track(key, "x", 9, install: "install-cccc")
      # cohort yesterday: day 1 is today, not observable yet
      track(key, "x", 1, install: "install-dddd")

      %{cohorts: cohorts, summary: summary} =
        RetentionAnalysis.cohorts(admin, filters(app, %{"range" => "30d"}), min_cohort: 1)

      old = Enum.find(cohorts, &(&1.day == Date.add(today(), -10)))
      assert %{size: 3, d1: 2, d7: 1, d30: nil, returned: 2} = old
      recent = Enum.find(cohorts, &(&1.day == Date.add(today(), -1)))
      assert recent.d1 == nil
      assert_in_delta summary.d1.rate, 2 / 3, 0.001
      assert summary.d1.cohort_size == 3
      assert summary.d30.rate == nil
    end
  end

  describe "maintenance" do
    test "aggregates survive the deletion of raw events", %{tenant: t, admin: admin, app: app, key: key} do
      {:ok, _} = Config.update(admin, %{"raw_retention_days" => "60"})

      track(key, "x", 70, install: "install-aaaa")
      track(key, "x", 70, install: "install-bbbb")
      track(key, "y", 70, install: "install-bbbb")
      track(key, "x", 1, install: "install-cccc")

      # first run aggregates every raw day; the raw events of day -70 are then deleted
      result = Maintenance.run(t.id, today: today())
      assert result.deleted.events == 3
      assert result.deleted.installations == 2

      day = Date.add(today(), -70)

      f =
        filters(app, %{
          "range" => "custom",
          "from" => Date.to_iso8601(Date.add(day, -1)),
          "to" => Date.to_iso8601(today())
        })

      row = Enum.find(Metrics.daily(admin, f), &(&1.date == day))
      assert %{events: 3, active_installations: 2, new_installations: 2, source: :aggregate} = row

      overview = Metrics.overview(admin, f)
      assert overview.current.events == 4
      assert overview.partial
      # distinct installations over a range reaching into aggregated days are not available
      assert overview.current.active_installations == nil

      assert [%{name: "x", events: 3}, %{name: "y", events: 1}] = Events.top(admin, f)

      # a second run changes nothing
      again = Maintenance.run(t.id, today: today())
      assert again.deleted.events == 0
      assert Enum.find(Metrics.daily(admin, f), &(&1.date == day)).events == 3
    end

    test "cohorts are stored once day 30 is over", %{tenant: t, admin: admin, app: app, key: key} do
      track(key, "x", 40, install: "install-aaaa")
      track(key, "x", 39, install: "install-aaaa")
      track(key, "x", 40, install: "install-bbbb")
      assert Maintenance.run(t.id, today: today()).cohorts == 2

      rows =
        MetriOwl.ProductAnalytics.RetentionCohort
        |> Ash.read!(MetriOwl.Tenancy.opts(admin))

      assert %{size: 2, d1: 1} = Enum.find(rows, &(&1.platform == "*"))
      _ = app
    end
  end

  describe "permissions" do
    test "an app the user may not access is not readable", %{tenant: t, app: app, key: key} do
      track(key, "x", 0, install: "install-aaaa")
      other = app_fixture(t)
      user = user_fixture(t, %{role: "viewer", access_all_apps: false})

      MetriOwl.Fixtures.create!(t, MetriOwl.Accounts.UserAppAccess, %{user_id: user.id, app_id: other.id})
      viewer = actor(t, user)

      assert Metrics.overview(viewer, filters(app)) == nil
      assert Metrics.daily(viewer, filters(app)) == []
      assert Events.top(viewer, filters(app)) == []
      assert Features.adoption(viewer, filters(app)) == nil
      assert RetentionAnalysis.cohorts(viewer, filters(app)) == nil
      assert Signals.app_summary(viewer, app.id) == nil
      # "all apps" for this viewer means only the apps they can access
      assert Metrics.overview(viewer, Filters.parse(%{}, today())).current.events == 0
    end

    test "tenant B never sees tenant A", %{app: app, key: key} do
      track(key, "x", 0, install: "install-aaaa")
      b = TestTenants.b()
      admin_b = admin_actor(b)

      assert Metrics.overview(admin_b, filters(app)).current.events == 0
      assert Metrics.overview(admin_b, Filters.parse(%{}, today())).current.events == 0
      assert Events.top(admin_b, Filters.parse(%{}, today())) == []
    end
  end
end
