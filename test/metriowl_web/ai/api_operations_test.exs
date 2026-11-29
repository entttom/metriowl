defmodule MetriOwlWeb.AI.APIOperationsTest do
  @moduledoc """
  Operations of the AI area over REST and MCP (`MetriOwl.AI.APIOperations`): provider and key (write-only), cost
  limit, budget and costs, privacy filter, prices, brand rules and style suggestions with `ai:manage`; values the
  server administrator decides answer 403; tenants A and B stay apart.
  """
  use MetriOwlWeb.ConnCase, async: false

  import MetriOwl.PublicFixtures
  import MetriOwl.Fixtures.AI

  alias MetriOwl.AI.{Access, BrandRule, Budget, Privacy, ResponseStyleSuggestion, ServerAccess}
  alias MetriOwl.Tenancy

  @server_key "sk-server-0123456789abcdefghij"

  setup do
    a = TestTenants.a()
    b = TestTenants.b()
    %{a: a, b: b, token: full_token(a, TestTenants.admin(a)), b_token: full_token(b, TestTenants.admin(b))}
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

  defp configure_server do
    admin = MetriOwl.Fixtures.Auth.server_admin_fixture()

    assert {:ok, _} =
             ServerAccess.save(%MetriOwl.Actor{kind: :server_admin, server_admin_id: admin.id}, %{
               "provider" => "openai",
               "apiKey" => @server_key,
               "model" => "gpt-5.6-luna",
               "fastModel" => "",
               "defaultMonthlyLimitUsd" => "10",
               "warningPercent" => "80"
             })
  end

  describe "provider, key and cost limit" do
    test "first own setup with a key: stored encrypted, never returned", %{a: a, token: token} do
      body =
        call(a, token, :patch, "/v1/ai/settings", %{
          accessMode: "own",
          provider: "openai",
          apiKey: "sk-new-key-0123456789abcdefgh",
          model: "gpt-5.5",
          monthlyBudgetUsd: 25,
          budgetWarningPercent: 70
        })
        |> json_response(200)

      assert %{"data" => %{"mode" => "own", "keyConfigured" => true, "model" => "gpt-5.5"}} = body
      assert body["data"]["ownBudget"] == %{"limit" => 25.0, "warningPercent" => 70}
      refute Jason.encode!(body) =~ "sk-new-key"
      assert Access.mode(a.id) == :own
      assert [_] = audit_events(a, "openai.settings_updated")
      # The new key went through the step-up stand-in of the confirmed credential.
      assert [_ | _] = audit_events(a, "security.step_up_credential")

      # Fields left out keep their value (the stored key stays).
      assert %{"data" => %{"model" => "gpt-5.5", "systemPrompt" => "Short", "keyConfigured" => true}} =
               call(a, token, :patch, "/v1/ai/settings", %{systemPrompt: "Short"}) |> json_response(200)

      assert Budget.tenant_config(a.id).limit == 25.0

      assert %{"data" => %{"ownBudget" => %{"limit" => nil}}} =
               call(a, token, :patch, "/v1/ai/settings", %{monthlyBudgetUsd: nil}) |> json_response(200)
    end

    test "validation errors of the domain come back as 422 without the key", %{a: a, token: token} do
      assert %{"error" => "unprocessable", "detail" => detail} =
               call(a, token, :patch, "/v1/ai/settings", %{accessMode: "own", model: "gpt-5.5"}) |> json_response(422)

      assert detail =~ "API key"

      assert %{"error" => "validation_failed", "fields" => %{"budgetWarningPercent" => _}} =
               call(a, token, :patch, "/v1/ai/settings", %{budgetWarningPercent: 500}) |> json_response(422)
    end

    test "server access: the server's cost limit stays locked (403), the prompt can change", %{a: a, token: token} do
      configure_server()
      assert Access.mode(a.id) == :server

      assert %{"error" => "forbidden", "detail" => detail} =
               call(a, token, :patch, "/v1/ai/settings", %{monthlyBudgetUsd: 500}) |> json_response(403)

      assert detail =~ "server administrator"
      assert Budget.tenant_config(a.id).limit == nil
      assert Budget.status(a.id).monthly_limit_usd == 10.0

      assert %{"data" => %{"mode" => "server", "systemPrompt" => "Server prompt", "budget" => budget}} =
               call(a, token, :patch, "/v1/ai/settings", %{accessMode: "server", systemPrompt: "Server prompt"})
               |> json_response(200)

      assert budget["source"] == "server"
      refute call(a, token, :get, "/v1/ai/settings").resp_body =~ @server_key
    end

    test "server access the server does not allow: 403", %{a: a, token: token} do
      assert %{"error" => "forbidden"} =
               call(a, token, :patch, "/v1/ai/settings", %{accessMode: "server"}) |> json_response(403)
    end

    test "budget, costs, providers and models; tenant B sees its own", %{a: a, b: b, token: token} = ctx do
      configure_openai(a)
      budget(a, 50)

      assert %{"data" => %{"enabled" => true, "monthlyLimitUsd" => 50.0, "source" => "tenant"}} =
               call(a, token, :get, "/v1/ai/budget") |> json_response(200)

      assert %{"data" => %{"enabled" => false}} = call(b, ctx.b_token, :get, "/v1/ai/budget") |> json_response(200)
      assert %{"data" => %{"month" => %{"calls" => 0}}} = call(a, token, :get, "/v1/ai/costs") |> json_response(200)

      assert %{"data" => providers} = call(a, token, :get, "/v1/ai/providers") |> json_response(200)
      assert Enum.any?(providers, &(&1["id"] == "anthropic"))

      assert %{"data" => %{"defaultModel" => _, "models" => [_ | _]}} =
               call(a, token, :get, "/v1/ai/models") |> json_response(200)
    end

    test "needs ai:manage and the admin role", %{a: a} do
      open_matrix!(a)
      editor = user_fixture(a, role: "editor")
      token = api_token(a, editor, ["ai:manage", "reviews:read"])
      assert %{"error" => "missing_permission"} = call(a, token, :get, "/v1/ai/settings") |> json_response(403)

      admin_token = api_token(a, TestTenants.admin(a), ["reviews:read"])

      assert %{"error" => "missing_permission"} =
               call(a, admin_token, :patch, "/v1/ai/privacy", %{enabled: true}) |> json_response(403)
    end
  end

  describe "prices and privacy" do
    test "save and list prices; the internal budget row is reserved", %{a: a, b: b, token: token} = ctx do
      assert %{"data" => %{"model" => "gpt-x"}} =
               call(a, token, :post, "/v1/ai/prices", %{model: "gpt-x", inputPrice: 1.5, outputPrice: 6})
               |> json_response(200)

      assert model_price(a, "gpt-x").input_per_million_usd == 1.5
      assert [_] = audit_events(a, "ai.model_price_saved")

      %{"data" => prices} = call(a, token, :get, "/v1/ai/prices?limit=200") |> json_response(200)
      assert %{"outputPerMillionUsd" => 6.0} = Enum.find(prices, &(&1["model"] == "gpt-x"))

      %{"data" => b_prices} = call(b, ctx.b_token, :get, "/v1/ai/prices?limit=200") |> json_response(200)
      refute Enum.any?(b_prices, &(&1["model"] == "gpt-x"))

      assert %{"error" => "unprocessable"} =
               call(a, token, :post, "/v1/ai/prices", %{model: Budget.config_model(), inputPrice: 1})
               |> json_response(422)
    end

    test "privacy filter: off without a row, partial changes keep the rest", %{a: a, token: token} do
      assert %{"data" => %{"configured" => false, "enabled" => false}} =
               call(a, token, :get, "/v1/ai/privacy") |> json_response(200)

      assert %{"data" => %{"enabled" => true, "redactEmail" => true, "redactPhone" => false}} =
               call(a, token, :patch, "/v1/ai/privacy", %{enabled: true, redactEmail: true, customPatterns: "abc\\d+"})
               |> json_response(200)

      assert %{"data" => %{"enabled" => true, "redactPhone" => true, "customPatterns" => "abc\\d+"}} =
               call(a, token, :patch, "/v1/ai/privacy", %{redactPhone: true}) |> json_response(200)

      assert Privacy.redact(a.id, "mail me at a@b.com").text =~ "[EMAIL]"
      assert [_, _] = audit_events(a, "ai.privacy_settings_updated")
    end
  end

  describe "brand rules" do
    test "create, list, change, delete; other tenant gets 404", %{a: a, b: b, token: token} = ctx do
      app = app_fixture(a)

      assert %{"data" => %{"id" => id, "kind" => "forbidden_term", "enabled" => true}} =
               call(a, token, :post, "/v1/ai/brand-rules", %{
                 appId: app.id,
                 kind: "forbidden_term",
                 sourceText: "cheap"
               })
               |> json_response(201)

      assert %{"data" => [%{"id" => ^id}]} =
               call(a, token, :get, "/v1/ai/brand-rules?appId=#{app.id}") |> json_response(200)

      assert %{"data" => []} = call(b, ctx.b_token, :get, "/v1/ai/brand-rules") |> json_response(200)
      assert call(b, ctx.b_token, :patch, "/v1/ai/brand-rules/#{id}", %{enabled: false}) |> json_response(404)
      assert call(b, ctx.b_token, :delete, "/v1/ai/brand-rules/#{id}") |> json_response(404)

      assert %{"data" => %{"enabled" => false, "sourceText" => "cheap"}} =
               call(a, token, :patch, "/v1/ai/brand-rules/#{id}", %{enabled: false}) |> json_response(200)

      assert %{"error" => "unprocessable"} =
               call(a, token, :patch, "/v1/ai/brand-rules/#{id}", %{kind: "preferred_term"}) |> json_response(422)

      assert %{"data" => %{"deleted" => true}} =
               call(a, token, :delete, "/v1/ai/brand-rules/#{id}") |> json_response(200)

      assert Ash.read!(BrandRule, Tenancy.system_opts(a.id)) == []
      assert call(a, token, :delete, "/v1/ai/brand-rules/#{id}") |> json_response(404)

      assert %{"error" => "unprocessable"} =
               call(a, token, :post, "/v1/ai/brand-rules", %{appId: "missing", kind: "tone_rule", instruction: "x"})
               |> json_response(422)

      assert [_] = audit_events(a, "operations.brand_rule_deleted")
    end
  end

  describe "style suggestions" do
    test "list and decide; other tenant gets 404", %{a: a, b: b, token: token} = ctx do
      app = app_fixture(a)

      suggestion =
        create!(a, ResponseStyleSuggestion, %{
          app_id: app.id,
          key: "greeting",
          suggestion: "Greet by name",
          evidence_count: 3,
          status: "pending",
          examples_json: Jason.encode!(["Hi Anna"])
        })

      assert %{"data" => [%{"id" => id, "status" => "pending", "examples" => ["Hi Anna"]}]} =
               call(a, token, :get, "/v1/ai/style-suggestions?status=pending") |> json_response(200)

      assert id == suggestion.id
      assert %{"data" => []} = call(b, ctx.b_token, :get, "/v1/ai/style-suggestions") |> json_response(200)

      assert call(b, ctx.b_token, :post, "/v1/ai/style-suggestions/#{id}/decide", %{status: "accepted"})
             |> json_response(404)

      assert %{"data" => %{"status" => "accepted"}} =
               call(a, token, :post, "/v1/ai/style-suggestions/#{id}/decide", %{status: "accepted"})
               |> json_response(200)

      assert [_] = audit_events(a, "style_suggestion.decided")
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
            params: %{name: "ai_privacy_update", arguments: %{enabled: true}}
          })
        )
        |> json_response(200)

      assert result["result"]["structuredContent"]["data"]["enabled"] == true
    end
  end
end
