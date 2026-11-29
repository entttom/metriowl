defmodule MetriOwlWeb.Settings.APIOperationsTest do
  @moduledoc """
  Operations of the Settings area over REST and MCP (`MetriOwl.Settings.APIOperations`): setup state and decisions,
  configuration warnings and the diagnostics tests with `settings:manage`. Other areas are replaced through
  `MetriOwl.Settings.Contracts`; errors of other services come back as friendly texts, never raw.
  """
  use MetriOwlWeb.ConnCase, async: false
  use Oban.Testing, repo: MetriOwl.Repo

  import MetriOwl.PublicFixtures
  import MetriOwl.SettingsFixtures

  alias MetriOwl.Fixtures.NotificationsTelegram
  alias MetriOwl.Onboarding

  defmodule Stub do
    @moduledoc false
    def release_sync(_tenant_id), do: {:ok, %{app_store: 2, google_play: 1, failed: 0}}
    def insights_run(tenant_id, _opts), do: send(Process.get(:test_pid) || self(), {:insights_run, tenant_id})
    def failing(_tenant_id), do: {:error, "401 Unauthorized: raw upstream body"}
  end

  setup do
    a = TestTenants.a()
    b = TestTenants.b()
    Process.put(:test_pid, self())
    %{a: a, b: b, token: full_token(a, TestTenants.admin(a)), b_token: full_token(b, TestTenants.admin(b))}
  end

  defp contracts(map) do
    Application.put_env(:metriowl, MetriOwl.Settings.Contracts, map)
    on_exit(fn -> Application.delete_env(:metriowl, MetriOwl.Settings.Contracts) end)
  end

  defp call(tenant, token, method, path, body \\ nil) do
    conn = build_conn() |> api_headers(tenant, token)

    case body do
      nil ->
        dispatch(conn, MetriOwlWeb.Endpoint, method, "/api" <> path)

      body ->
        conn
        |> put_req_header("content-type", "application/json")
        |> dispatch(MetriOwlWeb.Endpoint, method, "/api" <> path, Jason.encode!(body))
    end
  end

  defp audit(tenant, event) do
    require Ash.Query

    MetriOwl.Accounts.AuditLog
    |> Ash.Query.filter(event == ^event)
    |> Ash.read!(opts(tenant))
  end

  describe "setup" do
    test "state, skip, resume, hide and show", %{a: a, token: token} do
      %{"data" => state} = call(a, token, :get, "/v1/onboarding") |> json_response(200)
      assert length(state["steps"]) == 8
      assert %{"status" => _} = Enum.find(state["steps"], &(&1["id"] == "ai"))
      refute Map.has_key?(state["facts"], "lastAppError")

      assert %{"data" => %{"steps" => steps}} =
               call(a, token, :post, "/v1/onboarding/steps/team/skip", %{}) |> json_response(200)

      assert %{"status" => "skipped"} = Enum.find(steps, &(&1["id"] == "team"))
      assert [_] = audit(a, "onboarding.step_skipped")

      assert %{"error" => "unprocessable"} =
               call(a, token, :post, "/v1/onboarding/steps/store/skip", %{}) |> json_response(422)

      assert %{"error" => "validation_failed"} =
               call(a, token, :post, "/v1/onboarding/steps/nope/skip", %{}) |> json_response(422)

      assert %{"data" => %{"steps" => steps}} =
               call(a, token, :post, "/v1/onboarding/steps/team/resume", %{}) |> json_response(200)

      refute Enum.find(steps, &(&1["id"] == "team"))["skipped"]

      assert %{"data" => %{"hidden" => true}} = call(a, token, :post, "/v1/onboarding/hide", %{}) |> json_response(200)
      assert Onboarding.tenant_flags(a.id).dismissed
      assert %{"data" => %{"hidden" => false}} = call(a, token, :post, "/v1/onboarding/show", %{}) |> json_response(200)
    end

    test "decisions of tenant A do not reach tenant B", %{a: a, b: b, b_token: b_token} do
      assert call(b, b_token, :post, "/v1/onboarding/hide", %{}) |> json_response(200)
      assert Onboarding.tenant_flags(b.id).dismissed
      refute Onboarding.tenant_flags(a.id).dismissed
    end

    test "configuration warnings in the requested language", %{a: a, token: token} do
      assert %{"data" => warnings} = call(a, token, :get, "/v1/config-warnings?locale=de") |> json_response(200)
      assert is_list(warnings)
    end

    test "needs settings:manage", %{a: a} do
      token = api_token(a, TestTenants.admin(a), ["reviews:read"])
      assert %{"error" => "missing_permission"} = call(a, token, :get, "/v1/onboarding") |> json_response(403)

      assert %{"error" => "missing_permission"} =
               call(a, token, :post, "/v1/diagnostics/poll", %{}) |> json_response(403)

      refute_enqueued(worker: MetriOwl.Workers.StorePoll)
    end
  end

  describe "diagnostics" do
    test "overview lists what the tests can use, per tenant", %{a: a, b: b, token: token, b_token: b_token} do
      connection = app_store_connection_fixture(a)

      assert %{"data" => %{"appStoreConnections" => [%{"id" => id}], "database" => %{"ok" => _}}} =
               call(a, token, :get, "/v1/diagnostics") |> json_response(200)

      assert id == connection.id

      assert %{"data" => %{"appStoreConnections" => []}} =
               call(b, b_token, :get, "/v1/diagnostics") |> json_response(200)
    end

    test "poll: queued as the store-poll job, 202", %{a: a, token: token} do
      assert %{"data" => %{"status" => "queued"}} =
               call(a, token, :post, "/v1/diagnostics/poll", %{}) |> json_response(202)

      assert_enqueued(worker: MetriOwl.Workers.StorePoll, args: %{tenant_id: a.id})
      assert [_] = audit(a, "debug.review_poll_queued")

      assert %{"data" => %{"status" => "already_queued"}} =
               call(a, token, :post, "/v1/diagnostics/poll", %{}) |> json_response(202)
    end

    test "AI test: success, and an upstream error only as friendly text", %{a: a, token: token} do
      contracts(%{openai_test: {MetriOwl.SettingsFixtures.Contracts, :openai_test}})

      assert %{"data" => %{"model" => "gpt-test", "response" => "pong"}} =
               call(a, token, :post, "/v1/diagnostics/ai", %{}) |> json_response(200)

      assert [_] = audit(a, "debug.openai_test_completed")

      contracts(%{openai_test: {Stub, :failing}})
      conn = call(a, token, :post, "/v1/diagnostics/ai", %{})
      assert %{"error" => "unprocessable", "detail" => detail} = json_response(conn, 422)
      refute detail =~ "raw upstream body"
      refute conn.resp_body =~ "raw upstream body"
    end

    test "App Store test: only connections of the tenant", %{a: a, b: b, token: token, b_token: b_token} do
      connection = app_store_connection_fixture(a)
      contracts(%{appstore_test: {MetriOwl.SettingsFixtures.Contracts, :appstore_test}})

      assert %{"data" => %{"appName" => "Demo App"}} =
               call(a, token, :post, "/v1/diagnostics/app-store", %{connectionId: connection.id}) |> json_response(200)

      assert call(b, b_token, :post, "/v1/diagnostics/app-store", %{connectionId: connection.id}) |> json_response(404)

      contracts(%{appstore_test: {MetriOwl.SettingsFixtures.Contracts, :failing}})
      conn = call(a, token, :post, "/v1/diagnostics/app-store", %{connectionId: connection.id})
      assert json_response(conn, 422)
      refute conn.resp_body =~ "401 Unauthorized"
    end

    test "Telegram test: enabled targets of the tenant", %{a: a, b: b, token: token, b_token: b_token} do
      bot = NotificationsTelegram.bot_fixture(a)
      target = NotificationsTelegram.target_fixture(a, bot)
      off = NotificationsTelegram.target_fixture(a, bot, enabled: false)
      contracts(%{telegram_test: {MetriOwl.SettingsFixtures.Contracts, :telegram_test}})

      assert %{"data" => %{"sent" => true}} =
               call(a, token, :post, "/v1/diagnostics/telegram", %{targetId: target.id}) |> json_response(200)

      assert [_] = audit(a, "debug.telegram_test_sent")
      assert call(a, token, :post, "/v1/diagnostics/telegram", %{targetId: off.id}) |> json_response(422)
      assert call(b, b_token, :post, "/v1/diagnostics/telegram", %{targetId: target.id}) |> json_response(404)
    end

    test "test email: invalid address and SMTP error as 422", %{a: a, token: token} do
      assert %{"error" => "validation_failed"} =
               call(a, token, :post, "/v1/diagnostics/email", %{to: "nope"}) |> json_response(422)

      assert %{"error" => "unprocessable"} =
               call(a, token, :post, "/v1/diagnostics/email", %{to: "ops@example.test"}) |> json_response(422)
    end

    test "release notes and processing", %{a: a, token: token} do
      contracts(%{
        {MetriOwl.Reviews.Poller, :sync_release_notes} => {Stub, :release_sync},
        {MetriOwl.Insights.Processing, :run_tenant} => {Stub, :insights_run}
      })

      assert %{"data" => %{"appStore" => 2, "googlePlay" => 1, "failed" => 0}} =
               call(a, token, :post, "/v1/diagnostics/release-notes", %{}) |> json_response(200)

      assert %{"data" => %{"ok" => true}} =
               call(a, token, :post, "/v1/diagnostics/processing", %{}) |> json_response(200)

      assert_received {:insights_run, tenant_id}
      assert tenant_id == a.id
      assert [_] = audit(a, "debug.release_notes_synced")
      assert [_] = audit(a, "debug.processing_run")
    end

    test "over MCP", %{a: a, token: token} do
      result =
        build_conn()
        |> api_headers(a, token)
        |> put_req_header("content-type", "application/json")
        |> post(
          "/api/mcp",
          Jason.encode!(%{
            jsonrpc: "2.0",
            id: 1,
            method: "tools/call",
            params: %{name: "settings_onboarding_step_skip", arguments: %{step: "style"}}
          })
        )
        |> json_response(200)

      steps = result["result"]["structuredContent"]["data"]["steps"]
      assert %{"skipped" => true} = Enum.find(steps, &(&1["id"] == "style"))
    end
  end
end
