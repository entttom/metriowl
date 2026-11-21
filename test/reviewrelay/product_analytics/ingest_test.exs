defmodule ReviewRelay.ProductAnalytics.IngestTest do
  use ReviewRelay.DataCase, async: false

  import ReviewRelay.Fixtures
  import ReviewRelay.ProductAnalyticsFixtures

  alias ReviewRelay.Insights.SQL
  alias ReviewRelay.ProductAnalytics.{Config, Ingest, Keys}
  alias ReviewRelay.{Repo, TestTenants}

  setup do
    tenant = TestTenants.a()
    app = app_fixture(tenant)
    key = key_fixture(tenant, app)
    %{tenant: tenant, app: app, key: key}
  end

  defp rows(tenant, statement, params \\ []) do
    SQL.run(tenant.id, fn -> statement |> Repo.query!(params) |> SQL.rows() end)
  end

  describe "SDK payloads" do
    test "a Swift SDK batch is stored with system props, platform and props", %{tenant: t, app: app, key: key} do
      session = swift_session_id()
      install = installation_id()

      events = [
        swift_event("app_started", session_id: session, props: %{"installation_id" => install}),
        swift_event("screen_view", session_id: session, props: %{"screen" => "settings", "count" => 3, "dark" => true}),
        swift_event("ai_generation_completed", session_id: session, os: "iPadOS", props: %{"ms" => 812.5})
      ]

      assert %{accepted: 3, rejected: 0} = ingest!(key, events)

      stored = rows(t, "SELECT * FROM pa_events WHERE app_id = $1 ORDER BY id", [app.id])
      assert length(stored) == 3
      [first, second, third] = stored
      assert first["event_name"] == "app_started"
      assert first["platform"] == "ios"
      assert first["app_version"] == "2.4.0"
      assert first["app_build"] == "240"
      assert first["os_version"] == "26.1"
      assert first["device_model"] == "iPhone17,3"
      assert first["sdk_version"] == "aptabase-swift@0.4.0"
      assert first["session_id"] == session
      # the installation id is moved out of props and given to every event of the session
      assert first["props"] == %{}
      assert Enum.all?(stored, &(&1["installation_id"] == String.downcase(install)))
      assert second["props"] == %{"screen" => "settings", "count" => 3, "dark" => true}
      assert third["platform"] == "ipados"
      assert third["props"] == %{"ms" => 812.5}

      [session_row] = rows(t, "SELECT * FROM pa_sessions WHERE app_id = $1", [app.id])
      assert session_row["event_count"] == 3
      assert session_row["installation_id"] == String.downcase(install)

      [inst] = rows(t, "SELECT * FROM pa_installations WHERE app_id = $1", [app.id])
      assert inst["installation_id"] == String.downcase(install)
      assert inst["first_version"] == "2.4.0"
    end

    test "a Kotlin SDK single event (UUID session, Android) is stored", %{tenant: t, app: app, key: key} do
      event = kotlin_event("expense_created", props: %{"installation_id" => installation_id(), "amount" => 12})
      assert %{accepted: 1} = ingest!(key, [event])

      [row] = rows(t, "SELECT * FROM pa_events WHERE app_id = $1", [app.id])
      assert row["platform"] == "android"
      assert row["os_name"] == "Android"
      assert row["sdk_version"] == "aptabase-kotlin@0.1.0"
      assert row["session_id"] == event["sessionId"]
      assert row["props"] == %{"amount" => 12}
    end

    test "props sent as a JSON string (accepted by the Aptabase server) are decoded", %{tenant: t, key: key} do
      event = swift_event("x") |> Map.put("props", ~s({"a":"b"}))
      assert %{accepted: 1} = ingest!(key, [event])
      assert [%{"props" => %{"a" => "b"}}] = rows(t, "SELECT props FROM pa_events")
    end

    test "events of a later request inherit the session's installation id", %{tenant: t, app: app, key: key} do
      session = swift_session_id()
      ingest!(key, [swift_event("a", session_id: session)])
      install = installation_id()
      ingest!(key, [swift_event("b", session_id: session, props: %{"installation_id" => install})])
      ingest!(key, [swift_event("c", session_id: session)])

      ids = rows(t, "SELECT installation_id FROM pa_events WHERE app_id = $1", [app.id])
      assert length(ids) == 3
      assert Enum.all?(ids, &(&1["installation_id"] == String.downcase(install)))
    end
  end

  describe "validation" do
    test "invalid events of a batch are skipped and listed", %{key: key} do
      events = [
        swift_event("ok"),
        swift_event(""),
        swift_event("future", at: DateTime.add(DateTime.utc_now(), 3600)),
        swift_event("old", at: DateTime.add(DateTime.utc_now(), -8 * 86_400)),
        swift_event("nested", props: %{"a" => %{"b" => 1}}),
        swift_event("bad_install", props: %{"installation_id" => "me@example.com"}),
        Map.put(swift_event("bad_session"), "sessionId", "a b"),
        "not an object"
      ]

      assert {:ok, %{accepted: 1, rejected: 7, errors: errors}} = Ingest.ingest(key.key, events)

      assert Enum.map(errors, & &1.error) ==
               [:invalid_event_name, :timestamp_in_future, :timestamp_too_old, :invalid_props, :invalid_installation_id]
    end

    test "limits of props", %{key: key} do
      too_many = Map.new(1..51, &{"k#{&1}", &1})
      long_string = %{"text" => String.duplicate("x", 501)}
      long_key = %{String.duplicate("k", 51) => 1}

      for props <- [too_many, long_string, long_key] do
        assert {:error, :no_valid_events, %{errors: [%{error: :invalid_props}]}} =
                 Ingest.ingest(key.key, [swift_event("x", props: props)])
      end

      big = Map.new(1..50, &{"k#{&1}", String.duplicate("y", 200)})

      assert {:error, :no_valid_events, %{errors: [%{error: :props_too_large}]}} =
               Ingest.ingest(key.key, [swift_event("x", props: big)])

      # exactly at the limits is fine; null values are dropped
      ok = Map.new(1..50, &{"k#{&1}", &1}) |> Map.put("installation_id", installation_id())
      assert {:ok, %{accepted: 1}} = Ingest.ingest(key.key, [swift_event("x", props: ok)])
      assert {:ok, %{accepted: 1}} = Ingest.ingest(key.key, [swift_event("x", props: %{"a" => nil})])
    end

    test "e-mail addresses in prop values are redacted", %{tenant: t, key: key} do
      ingest!(key, [swift_event("x", props: %{"who" => "jane.doe@example.com"})])
      assert [%{"props" => %{"who" => "[redacted]"}}] = rows(t, "SELECT props FROM pa_events")
    end

    test "system props are truncated, unknown OS falls back to the key's platform", %{tenant: t, key: key} do
      event =
        swift_event("x", os: "Haiku", device: String.duplicate("d", 300))
        |> put_in(["systemProps", "isDebug"], "yes")

      ingest!(key, [event])
      [row] = rows(t, "SELECT platform, device_model, is_debug FROM pa_events")
      assert row["platform"] == "ios"
      assert String.length(row["device_model"]) == 100
      assert row["is_debug"] == false
    end

    test "more than 25 events per request", %{key: key} do
      assert {:error, :too_many_events} = Ingest.ingest(key.key, Enum.map(1..26, fn _ -> swift_event("x") end))
    end
  end

  describe "keys" do
    test "missing, unknown, malformed, disabled, revoked and expired keys", %{tenant: t, key: key} do
      admin = admin_actor(t)
      event = [swift_event("x")]

      assert {:error, :missing_key} = Ingest.ingest("", event)
      assert {:error, :invalid_key} = Ingest.ingest("A-SH-" <> String.duplicate("A", 24), event)
      assert {:error, :invalid_key} = Ingest.ingest("A-EU-1234567890", event)

      # header values are compared case-insensitively, like the Aptabase server
      assert {:ok, _} = Ingest.ingest(String.downcase(key.key), event)

      {:ok, _} = Keys.disable(admin, key.id)
      assert {:error, :key_disabled} = Ingest.ingest(key.key, event)
      {:ok, _} = Keys.enable(admin, key.id)
      assert {:ok, _} = Ingest.ingest(key.key, event)

      {:ok, new_key} = Keys.rotate(admin, key.id, 7)
      assert {:ok, _} = Ingest.ingest(key.key, event)
      assert {:ok, _} = Ingest.ingest(new_key.key, event)
      assert Keys.expire(t.id, DateTime.add(DateTime.utc_now(), 8 * 86_400)) == 1
      assert {:error, :invalid_key} = Ingest.ingest(key.key, event)

      {:ok, _} = Keys.revoke(admin, new_key.id)
      assert {:error, :invalid_key} = Ingest.ingest(new_key.key, event)
    end

    test "a key of a disabled tenant is invalid", %{tenant: t, key: key} do
      {:ok, _} =
        t |> Ash.Changeset.for_update(:update, %{enabled: false}) |> Ash.update(actor: ReviewRelay.Actor.system())

      assert {:error, :invalid_key} = Ingest.ingest(key.key, [swift_event("x")])
    end

    test "keys of another tenant's app go to that tenant only", %{tenant: a} do
      b = TestTenants.b()
      app_b = app_fixture(b)
      key_b = key_fixture(b, app_b)
      ingest!(key_b, [swift_event("from_b")])

      assert rows(a, "SELECT * FROM pa_events WHERE event_name = 'from_b'") == []
      assert [_] = rows(b, "SELECT * FROM pa_events WHERE event_name = 'from_b'")
    end
  end

  describe "settings and limits" do
    test "debug events are not stored when the setting is off", %{tenant: t, key: key} do
      {:ok, _} = Config.update(admin_actor(t), %{"store_debug_events" => "false"})
      assert {:ok, %{accepted: 2}} = Ingest.ingest(key.key, [swift_event("d", debug: true), swift_event("r")])
      assert [%{"event_name" => "r"}] = rows(t, "SELECT event_name FROM pa_events")
    end

    test "events past the per-session limit are dropped", %{tenant: t, key: key} do
      {:ok, _} = Config.update(admin_actor(t), %{"max_events_per_session" => "100"})
      session = swift_session_id()
      batches = for _ <- 1..5, do: Enum.map(1..25, fn _ -> swift_event("x", session_id: session) end)
      results = Enum.map(batches, &ingest!(key, &1))
      assert Enum.sum(Enum.map(results, & &1.accepted)) == 100
      assert Enum.sum(Enum.map(results, & &1.rejected)) == 25
      assert [%{"n" => 100}] = rows(t, "SELECT COUNT(*) AS n FROM pa_events")
    end

    test "the daily tenant quota answers quota_exceeded", %{tenant: t, key: key} do
      # The counter is per node and UTC day; other tests of this tenant may already have counted events.
      counter = "pa_quota:" <> t.id
      {:allow, used} = ReviewRelay.MachineRateLimit.hit(counter, 86_400_000, 1_000_000_000, 0)
      {:ok, _} = Config.update(admin_actor(t), %{"daily_event_limit" => Integer.to_string(used + 1000)})
      ReviewRelay.MachineRateLimit.hit(counter, 86_400_000, 1_000_000_000, 999)
      assert {:ok, _} = Ingest.ingest(key.key, [swift_event("x")])
      assert {:error, :quota_exceeded} = Ingest.ingest(key.key, [swift_event("x")])
    end
  end

  describe "installations and feature state" do
    test "first/last seen and version follow the client timestamps in any order", %{tenant: t, app: app, key: key} do
      id = installation_id()
      now = DateTime.utc_now()
      ingest!(key, [swift_event("x", at: now, version: "2.5.0", props: %{"installation_id" => id})])

      ingest!(key, [
        swift_event("x", at: DateTime.add(now, -86_400), version: "2.4.0", props: %{"installation_id" => id})
      ])

      [inst] = rows(t, "SELECT * FROM pa_installations WHERE app_id = $1", [app.id])
      assert inst["first_version"] == "2.4.0"
      assert inst["current_version"] == "2.5.0"
      assert NaiveDateTime.diff(inst["last_seen_at"], inst["first_seen_at"]) == 86_400
    end

    test "the newest feature_state replaces the stored state; older reports are ignored", %{tenant: t, key: key} do
      id = installation_id()
      now = DateTime.utc_now()

      state = fn at, props ->
        swift_event("feature_state", at: at, props: Map.put(props, "installation_id", id))
      end

      ingest!(key, [state.(now, %{"absences" => 1, "expenses" => 0, "ai" => "true", "notifications" => false})])
      ingest!(key, [state.(DateTime.add(now, -60), %{"absences" => 0})])

      [inst] = rows(t, "SELECT feature_state FROM pa_installations")
      assert inst["feature_state"] == %{"absences" => true, "expenses" => false, "ai" => true, "notifications" => false}

      ingest!(key, [state.(DateTime.add(now, 60), %{"absences" => 0, "label" => "x"})])
      [inst] = rows(t, "SELECT feature_state FROM pa_installations")
      # complete state: keys missing in the newest report are unknown, non-boolean values are ignored
      assert inst["feature_state"] == %{"absences" => false}
    end

    test "concurrent ingestion of the same session and installation", %{tenant: t, app: app, key: key} do
      id = installation_id()
      session = swift_session_id()

      tasks =
        for i <- 1..8 do
          Task.async(fn ->
            Ingest.ingest(key.key, [
              swift_event("tap", session_id: session, props: %{"installation_id" => id, "i" => i})
            ])
          end)
        end

      assert Enum.all?(Task.await_many(tasks, 15_000), &match?({:ok, %{accepted: 1}}, &1))
      assert [%{"n" => 8}] = rows(t, "SELECT COUNT(*) AS n FROM pa_events WHERE app_id = $1", [app.id])
      assert [%{"event_count" => 8}] = rows(t, "SELECT event_count FROM pa_sessions")
      assert [%{"n" => 1}] = rows(t, "SELECT COUNT(*) AS n FROM pa_installations")
    end
  end
end
