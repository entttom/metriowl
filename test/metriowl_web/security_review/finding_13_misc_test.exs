defmodule MetriOwlWeb.SecurityReview.Finding13MiscTest do
  # Security review finding 13: recovery-code race, log filtering, single-use GitHub state, timestamped webhook
  # signature and the optional setup token.
  use MetriOwlWeb.ConnCase, async: false

  import MetriOwl.Fixtures.Auth

  alias MetriOwl.Auth.TOTP
  alias MetriOwl.Notifications.Webhooks
  alias MetriOwl.Settings.GithubApp

  test "finding 13: a recovery code is accepted once, also under parallel use" do
    tenant = TestTenants.a()
    user = user_fixture(tenant)
    account = {:tenant, tenant.id, user.id}
    {_secret, [code | _]} = enable_totp!(account)

    results =
      1..6
      |> Enum.map(fn _ -> Task.async(fn -> TOTP.verify(account, code) end) end)
      |> Task.await_many(30_000)

    assert Enum.count(results, & &1) == 1
    refute TOTP.verify(account, code)
  end

  test "finding 13: secret request parameters are filtered from logs" do
    filtered =
      Phoenix.Logger.filter_values(%{
        "stepUpPassword" => "a",
        "stepUpCode" => "123456",
        "mfaCode" => "1",
        "apiKey" => "sk",
        "token" => "t",
        "backupPassphrase" => "p",
        "signingSecret" => "s",
        "webhook" => "https://hooks.slack.com/x",
        "serviceAccountJson" => "{}",
        "privateKey" => "pem",
        "name" => "visible"
      })

    assert filtered["name"] == "visible"
    assert filtered |> Map.delete("name") |> Map.values() |> Enum.all?(&(&1 == "[FILTERED]"))
  end

  test "finding 13: a GitHub manifest state works once" do
    state = GithubApp.create_state("t1", "u1")
    assert GithubApp.consume_state(state, "t1", "u1")
    refute GithubApp.consume_state(state, "t1", "u1")
    refute GithubApp.consume_state(GithubApp.create_state("t1", "u1"), "t1", "u2")
  end

  test "finding 13: webhooks carry a timestamp and a signature over timestamp.body" do
    MetriOwl.TestDNS.reset()
    tenant = TestTenants.a()

    {:ok, %{secret: secret}} =
      Webhooks.save_endpoint(actor(tenant, TestTenants.admin(tenant)), %{
        name: "Hook",
        url: "https://hooks.example.com/x",
        events: ["review.created"]
      })

    Webhooks.emit(tenant.id, "review.created", %{id: "r1"}, entity_type: "review", entity_id: "r1")
    test_pid = self()

    Req.Test.stub(MetriOwl.ExternalHTTP, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      send(test_pid, {:webhook, Map.new(conn.req_headers), body})
      Plug.Conn.send_resp(conn, 200, "ok")
    end)

    assert %{sent: 1} = Webhooks.process_deliveries(tenant.id, 25)
    assert_receive {:webhook, headers, body}

    timestamp = headers["x-metriowl-timestamp"]
    assert abs(String.to_integer(timestamp) - System.system_time(:second)) < 60
    assert headers["x-metriowl-timestamp-signature"] == Webhooks.signature(secret, timestamp <> "." <> body)
    assert headers["x-metriowl-signature"] == Webhooks.signature(secret, body)
  end

  describe "finding 13: setup token" do
    setup do
      on_exit(fn -> System.delete_env("METRIOWL_SETUP_TOKEN") end)

      Ash.read!(MetriOwl.Control.ServerAdmin, actor: MetriOwl.Actor.system())
      |> Enum.each(&Ash.destroy!(&1, actor: MetriOwl.Actor.system()))

      :ok
    end

    defp params(extra) do
      Map.merge(
        %{
          "locale" => "en",
          "displayName" => "Ops",
          "email" => "ops@example.test",
          "password" => "server-password-123",
          "passwordConfirm" => "server-password-123",
          "pollIntervalSeconds" => "300"
        },
        extra
      )
    end

    test "the form asks for the token and a wrong token creates nothing", %{conn: conn} do
      System.put_env("METRIOWL_SETUP_TOKEN", "bootstrap-token-123")
      {:ok, _view, html} = live(conn, "/setup")
      assert html =~ ~s(name="setupToken")

      wrong = post(init_test_session(build_conn(), %{}), "/setup", params(%{"setupToken" => "nope"}))
      assert redirected_to(wrong, 303) == "/setup"
      assert MetriOwl.Settings.Setup.required?()

      ok = post(init_test_session(build_conn(), %{}), "/setup", params(%{"setupToken" => "bootstrap-token-123"}))
      assert redirected_to(ok, 303) == "/server/tenants?welcome=1"
      refute MetriOwl.Settings.Setup.required?()
    end

    test "without the variable no token is needed", %{conn: conn} do
      {:ok, _view, html} = live(conn, "/setup")
      refute html =~ ~s(name="setupToken")
    end
  end
end
