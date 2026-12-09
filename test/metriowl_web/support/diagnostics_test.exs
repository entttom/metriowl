defmodule MetriOwlWeb.Support.DiagnosticsTest do
  # Task 4.3: diagnostic snapshot after consent, only platform and version without, own app state with limit and masking.
  use MetriOwlWeb.ConnCase, async: false

  import MetriOwl.ProductAnalyticsFixtures, only: [key_fixture: 2, swift_event: 2, swift_session_id: 0, ingest!: 2]
  import MetriOwl.SupportAPI

  alias MetriOwl.Support.{Diagnostics, Message, Storage}
  alias MetriOwl.Tenancy

  @base "/api/v0/support/conversations"
  @installation "diag-install-0001"

  setup do
    tenant = TestTenants.a()
    app = app_fixture(tenant)
    key = key_fixture(tenant, app)
    on_exit(fn -> File.rm_rf(Storage.root(tenant.id)) end)
    %{tenant: tenant, app: app, key: key, creds: register(key.key, @installation), session: swift_session_id()}
  end

  defp messages(tenant), do: Ash.read!(Message, Tenancy.system_opts(tenant.id))

  defp track(key, session) do
    now = DateTime.utc_now()

    ingest!(key, [
      swift_event("app_started",
        at: DateTime.add(now, -120),
        session_id: session,
        version: "2.5.0",
        build: "250",
        props: %{"installation_id" => @installation}
      ),
      swift_event("paywall_shown",
        at: DateTime.add(now, -60),
        session_id: session,
        version: "2.5.0",
        build: "250",
        props: %{"installation_id" => @installation, "email" => "max@example.com"}
      )
    ])
  end

  describe "diagnostic context" do
    test "with consent: version, device, OS and the last event names of the session", %{
      creds: creds,
      key: key,
      session: session,
      tenant: t
    } do
      track(key, session)

      conn =
        call(:post, @base, creds, %{
          category: "bug",
          body: "Paywall broken",
          diagnostics_consent: true,
          session_id: session
        })

      assert %{"id" => _} = json_response(conn, 201)
      assert [%Message{diagnostics: diagnostics}] = messages(t)

      assert %{
               "platform" => "ios",
               "app_version" => "2.5.0",
               "app_build" => "250",
               "os_name" => "iOS",
               "os_version" => "26.1",
               "device_model" => "iPhone17,3",
               "recent_events" => events,
               "recent_errors" => []
             } = diagnostics

      assert Enum.map(events, & &1["name"]) == ["paywall_shown", "app_started"]
      # event names only, never properties (the e-mail address of the event does not appear anywhere)
      refute Jason.encode!(diagnostics) =~ "max@example.com"
      # the response does not reveal the diagnostics either
      refute conn.resp_body =~ "iPhone17"
    end

    test "a session id of another installation shows no events", %{creds: creds, key: key, session: session, tenant: t} do
      track(key, session)
      other = register(key.key, "diag-other-0001")

      call(:post, @base, other, %{category: "bug", body: "x", diagnostics_consent: true, session_id: session})
      assert [%Message{diagnostics: diagnostics}] = messages(t)
      assert diagnostics["recent_events"] in [nil, []]
      refute Jason.encode!(diagnostics) =~ "paywall_shown"
      _ = creds
    end

    test "without consent only platform and app version are stored", %{
      creds: creds,
      key: key,
      session: session,
      tenant: t
    } do
      track(key, session)

      call(:post, @base, creds, %{
        category: "bug",
        body: "No diagnostics",
        diagnostics_consent: false,
        session_id: session
      })

      assert [%Message{diagnostics: diagnostics, app_state: state}] = messages(t)
      assert diagnostics == %{"platform" => "ios", "app_version" => "2.5.0"}
      assert state == %{}
    end

    test "the default is no consent", %{creds: creds, key: key, session: session, tenant: t} do
      track(key, session)

      call(:post, @base, creds, %{
        category: "bug",
        body: "Default",
        session_id: session,
        app_state: %{"screen" => "home"}
      })

      assert [%Message{diagnostics: %{"platform" => "ios"} = diagnostics, app_state: state}] = messages(t)
      assert Map.keys(diagnostics) |> Enum.sort() == ["app_version", "platform"]
      assert state == %{}
    end

    test "without usage data the version the app sent is used", %{creds: creds, tenant: t} do
      call(:post, @base, creds, %{category: "bug", body: "x", app_version: "9.9.9"})
      assert [%Message{diagnostics: %{"platform" => "ios", "app_version" => "9.9.9"}}] = messages(t)
    end

    test "consent without usage data falls back to platform and version", %{creds: creds, tenant: t} do
      call(:post, @base, creds, %{category: "bug", body: "x", diagnostics_consent: true, app_version: "1.0"})
      assert [%Message{diagnostics: %{"platform" => "ios", "app_version" => "1.0"}}] = messages(t)
    end

    test "every message of a conversation keeps its own snapshot", %{
      creds: creds,
      key: key,
      session: session,
      tenant: t
    } do
      track(key, session)
      id = create_conversation(creds, %{diagnostics_consent: true, session_id: session})["id"]
      call(:post, "#{@base}/#{id}/messages", creds, %{body: "later", diagnostics_consent: false})

      by_body = Map.new(messages(t), &{&1.body, &1.diagnostics})
      assert Map.has_key?(by_body["Something is broken"], "recent_events")
      assert by_body["later"] == %{"platform" => "ios", "app_version" => "2.5.0"}
    end
  end

  describe "own app state" do
    test "values that look like personal data are masked", %{creds: creds, tenant: t} do
      state = %{
        "user" => %{"mail" => "max@example.com", "phone" => "+43 660 1234567", "name_of_plan" => "pro"},
        "tokens" => ["api_key: abcdefghijklmnopqrstuvwxyz123456", "ok"],
        "count" => 3,
        "flag" => true,
        "contact max@example.com" => "key with a mail"
      }

      call(:post, @base, creds, %{category: "bug", body: "state", diagnostics_consent: true, app_state: state})
      assert [%Message{app_state: stored}] = messages(t)

      assert stored["user"]["mail"] == "[redacted]"
      assert stored["user"]["phone"] == "[redacted]"
      assert stored["user"]["name_of_plan"] == "pro"
      assert stored["count"] == 3 and stored["flag"] == true
      assert hd(stored["tokens"]) =~ "[redacted]"
      refute Jason.encode!(stored) =~ "example.com"
      refute Jason.encode!(stored) =~ "abcdefghijklmnopqrstuvwxyz123456"
    end

    test "a state over the limit is dropped and noted, the message is kept", %{creds: creds, tenant: t} do
      huge = %{"blob" => String.duplicate("x", Diagnostics.max_state_bytes())}

      conn =
        call(:post, @base, creds, %{category: "bug", body: "big state", diagnostics_consent: true, app_state: huge})

      assert conn.status == 201

      assert [%Message{body: "big state", app_state: state, diagnostics: diagnostics}] = messages(t)
      assert state == %{}
      assert diagnostics["app_state_discarded"] == true
    end

    test "a state that is not an object is dropped as well", %{creds: creds, tenant: t} do
      call(:post, @base, creds, %{category: "bug", body: "x", diagnostics_consent: true, app_state: [1, 2, 3]})
      assert [%Message{app_state: %{}, diagnostics: %{"app_state_discarded" => true}}] = messages(t)
    end

    test "multipart sends the state as a JSON string and the consent as text", %{creds: creds, tenant: t} do
      {type, body} =
        MetriOwl.SupportFixtures.multipart_body(%{
          category: "bug",
          body: "multipart",
          diagnostics_consent: "true",
          app_state: Jason.encode!(%{"screen" => "settings", "mail" => "max@example.com"})
        })

      assert call(:post, @base, creds, {type, body}).status == 201
      assert [%Message{app_state: %{"screen" => "settings", "mail" => "[redacted]"}}] = messages(t)
    end

    test "state: depth, keys and strings are bounded" do
      deep = Enum.reduce(1..20, "leaf", fn _, acc -> %{"n" => acc} end)
      assert {:ok, masked} = Diagnostics.state(deep)
      assert Jason.encode!(masked) |> String.length() < 200

      many = Map.new(1..200, &{"k#{&1}", &1})
      assert {:ok, masked} = Diagnostics.state(many)
      assert map_size(masked) == 50

      assert {:ok, %{"s" => long}} = Diagnostics.state(%{"s" => String.duplicate("a", 5000)})
      assert String.length(long) == 500

      assert Diagnostics.state(nil) == :none
      assert Diagnostics.state("{not json") == :discarded
      assert {:ok, %{"a" => 1}} = Diagnostics.state(~s({"a": 1}))
    end
  end
end
