defmodule ReviewRelayWeb.ServerLive.AITest do
  # Server page /server/ai and how the tenant AI page shows the server access and the server's limit.
  use ReviewRelayWeb.ConnCase, async: false

  import ReviewRelay.Fixtures.AI

  alias ReviewRelay.AI.ServerAccess

  @server_key "sk-server-0123456789abcdefghij"

  defp server_actor(admin), do: %ReviewRelay.Actor{kind: :server_admin, server_admin_id: admin.id}

  defp configure_server(admin, overrides \\ %{}) do
    params =
      Map.merge(
        %{"provider" => "openai", "apiKey" => @server_key, "model" => "gpt-5.6-terra", "defaultMonthlyLimitUsd" => "7"},
        overrides
      )

    {:ok, _} = ServerAccess.save(server_actor(admin), params)
  end

  describe "server page" do
    setup %{conn: conn} do
      admin = ReviewRelay.Fixtures.Auth.server_admin_fixture()
      %{admin: admin, conn: log_in_server_admin(conn, admin)}
    end

    test "is listed in the server navigation and needs a step-up to save", %{conn: conn} do
      {:ok, view, html} = live(conn, "/server/ai")
      assert html =~ "KI-Zugang"
      assert html =~ ~s(href="/server/ai")

      html =
        view
        |> element("#server-ai-form")
        |> render_submit(%{"provider" => "openai", "apiKey" => @server_key, "model" => "gpt-5.6-luna"})

      assert html =~ "Bitte bestätige diese Aktion"
      refute ServerAccess.configured?()
    end

    test "saves the access and a tenant policy; the key never appears in the page", %{conn: conn} do
      {:ok, view, _} = live(conn, "/server/ai")

      html =
        view
        |> element("#server-ai-form")
        |> render_submit(%{
          "provider" => "openai",
          "apiKey" => @server_key,
          "model" => "gpt-5.6-luna",
          "defaultMonthlyLimitUsd" => "15",
          "warningPercent" => "80",
          "stepUpPassword" => TestTenants.password()
        })

      assert html =~ "KI-Zugang des Servers gespeichert."
      refute html =~ @server_key
      assert ServerAccess.configured?()
      assert ServerAccess.settings().default_monthly_limit_usd == 15.0

      tenant = TestTenants.a()
      assert html =~ tenant.name

      html =
        view
        |> element("#tenant-ai-form-#{tenant.id}")
        |> render_submit(%{
          "tenantId" => tenant.id,
          "serverAccessAllowed" => "1",
          "limitMode" => "custom",
          "monthlyLimitUsd" => "3",
          "stepUpPassword" => TestTenants.password()
        })

      assert html =~ "gespeichert"
      assert ServerAccess.limit_for(tenant.id).limit == 3.0
    end

    test "custom provider shows the URL and style fields", %{conn: conn} do
      {:ok, view, _} = live(conn, "/server/ai")
      refute has_element?(view, "#server-ai-form input[name='baseUrl']")
      view |> element("#server-ai-form") |> render_change(%{"provider" => "custom"})
      assert has_element?(view, "#server-ai-form input[name='baseUrl']")
      assert has_element?(view, "#server-ai-form select[name='apiStyle']")
    end

    test "tenant users cannot open the page", %{} do
      tenant = TestTenants.a()
      conn = log_in_user(build_conn(), tenant, TestTenants.admin(tenant))
      assert {:error, {:redirect, _}} = live(conn, "/server/ai")
    end
  end

  describe "tenant AI page" do
    setup %{conn: conn} do
      tenant = TestTenants.a()
      admin = TestTenants.admin(tenant)
      server_admin = ReviewRelay.Fixtures.Auth.server_admin_fixture()
      %{tenant: tenant, server_admin: server_admin, conn: conn |> log_in_user(tenant, admin) |> with_step_up()}
    end

    test "without own settings the server access is preselected with its model and limit",
         %{conn: conn, server_admin: server_admin} do
      configure_server(server_admin)
      {:ok, view, html} = live(conn, ~p"/openai")

      assert has_element?(view, "input[name='accessMode'][value='server'][checked]")
      assert html =~ "Server-Zugang"
      assert html =~ "gpt-5.6-terra"
      assert html =~ "$7.00"
      assert html =~ "Hier kannst du es nicht ändern."
      refute has_element?(view, "#openai-form input[name='monthlyBudgetUsd']")

      view |> element("#openai-form") |> render_change(%{"accessMode" => "own"})
      assert has_element?(view, "#openai-form input[name='monthlyBudgetUsd']")
      assert has_element?(view, "#openai-form select[name='provider']")
    end

    test "the server access is disabled when not available", %{conn: conn} do
      {:ok, view, _} = live(conn, ~p"/openai")
      assert has_element?(view, "input[name='accessMode'][value='server'][disabled]")
      assert has_element?(view, "input[name='accessMode'][value='own'][checked]")
    end

    test "a reached server limit shows a notice that names the server admin",
         %{conn: conn, tenant: tenant, server_admin: server_admin} do
      configure_server(server_admin, %{"defaultMonthlyLimitUsd" => "0.01"})

      ReviewRelay.AI.AIUsage
      |> Ash.Changeset.for_create(:create, %{
        operation: "draft",
        model: "gpt-5.6-terra",
        input_tokens: 1,
        output_tokens: 1,
        total_tokens: 2,
        estimated_cost_usd: 0.05
      })
      |> Ash.create!(ReviewRelay.Tenancy.system_opts(tenant.id))

      {:ok, _view, html} = live(conn, ~p"/openai")
      assert html =~ "Kostenlimit erreicht"
      assert html =~ "Dieses Limit hat der Server-Administrator festgelegt."
    end

    test "own settings still save with OpenAI as before", %{conn: conn, tenant: tenant} do
      {:ok, view, _} = live(conn, ~p"/openai")

      view
      |> form("#openai-form", %{
        "accessMode" => "own",
        "provider" => "openai",
        "apiKey" => api_key(),
        "model" => "gpt-5.4",
        "budgetWarningPercent" => "80"
      })
      |> render_submit()

      assert ReviewRelay.AI.Access.mode(tenant.id) == :own
    end
  end
end
