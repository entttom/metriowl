defmodule ReviewRelay.AI.ServerAccessTest do
  # Server AI access as fallback, own OpenAI-compatible providers and the server admin's cost limits.
  use ReviewRelay.DataCase, async: false

  import ReviewRelay.Fixtures.AI

  alias ReviewRelay.AI.{Access, AIUsage, Budget, OpenAI, ServerAccess}
  alias ReviewRelay.{Tenancy, UserError}

  @server_key "sk-server-0123456789abcdefghij"

  setup do
    Application.put_env(:reviewrelay, :openai_retry_backoff_ms, 0)
    on_exit(fn -> Application.delete_env(:reviewrelay, :openai_retry_backoff_ms) end)
    admin = ReviewRelay.Fixtures.Auth.server_admin_fixture()

    %{
      tenant: TestTenants.a(),
      other: TestTenants.b(),
      server: %ReviewRelay.Actor{kind: :server_admin, server_admin_id: admin.id}
    }
  end

  defp configure_server(server, overrides \\ %{}) do
    params =
      Map.merge(
        %{
          "provider" => "openai",
          "apiKey" => @server_key,
          "model" => "gpt-5.6-luna",
          "fastModel" => "",
          "defaultMonthlyLimitUsd" => "10",
          "warningPercent" => "80"
        },
        overrides
      )

    assert {:ok, _} = ServerAccess.save(server, params)
  end

  defp call(tenant, operation \\ "draft", params \\ %{}) do
    OpenAI.respond(tenant.id, operation, Map.merge(%{instructions: "i", input: "x", max_output_tokens: 100}, params))
  end

  defp usage_rows(tenant), do: Ash.read!(AIUsage, Tenancy.system_opts(tenant.id))

  describe "fallback to the server access" do
    test "a tenant without own settings uses the server key and the server model", %{tenant: tenant, server: server} do
      refute OpenAI.configured?(tenant.id)
      configure_server(server)
      assert Access.mode(tenant.id) == :server
      stub_openai("Hallo")

      assert {:ok, %{text: "Hallo", model: "gpt-5.6-luna"}} = call(tenant, "draft", %{model: "gpt-5.5"})
      assert_received {:openai_request, request}
      assert request.path == "/v1/responses"
      assert request.authorization == "Bearer " <> @server_key
      # The caller's (app) model is ignored on the server access.
      assert request["model"] == "gpt-5.6-luna"

      # Priced with the built-in price of the suggested model (0.20 / 1.20 per 1M).
      assert [row] = usage_rows(tenant)
      assert_in_delta row.estimated_cost_usd, (100 * 0.2 + 50 * 1.2) / 1_000_000, 1.0e-12
    end

    test "background steps run on the server's fast model", %{tenant: tenant, server: server} do
      configure_server(server, %{"model" => "gpt-5.6-terra", "fastModel" => "gpt-5.6-luna"})
      stub_openai("ok")

      assert {:ok, %{model: "gpt-5.6-luna"}} = call(tenant, "review_enrichment")
      assert {:ok, %{model: "gpt-5.6-terra"}} = call(tenant, "draft")
    end

    test "a blocked tenant has no AI access; the other tenant keeps it",
         %{tenant: tenant, other: other, server: server} do
      configure_server(server)
      assert {:ok, _} = ServerAccess.save_tenant_policy(server, tenant.id, %{"limitMode" => "default"})

      refute OpenAI.configured?(tenant.id)
      assert Access.mode(other.id) == :server
      assert {:error, %UserError{en: "OpenAI is not configured."}} = call(tenant)
    end

    test "an own key is used and never replaced by the server key", %{tenant: tenant, server: server} do
      configure_server(server)
      configure_openai(tenant)
      assert Access.mode(tenant.id) == :own

      stub_openai(fn _ -> {401, %{"error" => %{"message" => "Incorrect API key provided"}}} end)
      assert {:error, %UserError{en: "OpenAI rejected the API key." <> _}} = call(tenant)

      assert_received {:openai_request, %{authorization: "Bearer " <> key}}
      assert key == api_key()
      refute_received {:openai_request, %{authorization: "Bearer " <> @server_key}}
    end

    test "removing the server key ends the fallback", %{tenant: tenant, server: server} do
      configure_server(server)
      assert {:ok, _} = ServerAccess.remove_key(server)
      refute ServerAccess.configured?()
      assert Access.mode(tenant.id) == :none
    end
  end

  describe "server cost limits" do
    test "default limit, custom limit and no limit per tenant", %{tenant: tenant, server: server} do
      configure_server(server, %{"defaultMonthlyLimitUsd" => "5"})
      assert %{limit: 5.0, source: :server} = Budget.config(tenant.id)

      assert {:ok, _} =
               ServerAccess.save_tenant_policy(server, tenant.id, %{
                 "serverAccessAllowed" => "1",
                 "limitMode" => "custom",
                 "monthlyLimitUsd" => "12.5"
               })

      assert %{limit: 12.5, source: :server} = Budget.config(tenant.id)

      assert {:ok, _} =
               ServerAccess.save_tenant_policy(server, tenant.id, %{
                 "serverAccessAllowed" => "1",
                 "limitMode" => "unlimited"
               })

      assert %{limit: nil} = Budget.config(tenant.id)

      assert {:error, %UserError{}} =
               ServerAccess.save_tenant_policy(server, tenant.id, %{
                 "serverAccessAllowed" => "1",
                 "limitMode" => "custom",
                 "monthlyLimitUsd" => ""
               })
    end

    test "the tenant's own limit row does not apply on the server access", %{tenant: tenant, server: server} do
      configure_server(server, %{"defaultMonthlyLimitUsd" => "5"})
      budget(tenant, 1000)
      assert %{limit: 5.0, source: :server} = Budget.config(tenant.id)
      assert %{limit: 1000.0, source: :tenant} = Budget.tenant_config(tenant.id)
    end

    test "a reached server limit blocks with a hint to the server admin", %{tenant: tenant, server: server} do
      configure_server(server, %{"defaultMonthlyLimitUsd" => "0.01"})

      AIUsage
      |> Ash.Changeset.for_create(:create, %{
        operation: "draft",
        model: "gpt-5.6-luna",
        input_tokens: 1,
        output_tokens: 1,
        total_tokens: 2,
        estimated_cost_usd: 0.02
      })
      |> Ash.create!(Tenancy.system_opts(tenant.id))

      assert %{exceeded: true, source: :server} = Budget.status(tenant.id)
      assert {:error, %UserError{de: de}} = call(tenant)
      assert de =~ "vom Server-Administrator festgelegte"
      assert de =~ "Server-Administrator kontaktieren"
    end

    test "an unknown server model price blocks while a limit is active", %{tenant: tenant, server: server} do
      configure_server(server, %{"model" => "my-custom-model"})
      assert {:error, %UserError{en: en}} = call(tenant)
      assert en =~ "The server administrator has not stored an API price for the model my-custom-model"

      configure_server(server, %{"model" => "my-custom-model", "modelInputPrice" => "1", "modelOutputPrice" => "2"})
      stub_openai("ok")
      assert {:ok, _} = call(tenant)
    end
  end

  describe "own OpenAI-compatible providers" do
    defp save_own(tenant, params) do
      ReviewRelay.AI.Settings.save_openai(
        ReviewRelay.Fixtures.actor(tenant, TestTenants.admin(tenant)),
        Map.merge(%{"model" => "m", "systemPrompt" => "", "budgetWarningPercent" => "80"}, params)
      )
    end

    test "anthropic uses chat completions at its fixed URL", %{tenant: tenant} do
      assert {:ok, _} =
               save_own(tenant, %{
                 "provider" => "anthropic",
                 "apiKey" => "sk-ant-0123456789abcdefghij",
                 "model" => "claude-sonnet-5-5",
                 "baseUrl" => "https://evil.example.test"
               })

      stub_openai(fn _ ->
        {200,
         %{
           "choices" => [%{"message" => %{"role" => "assistant", "content" => "  Danke! "}}],
           "usage" => %{"prompt_tokens" => 10, "completion_tokens" => 5}
         }}
      end)

      assert {:ok, %{text: "Danke!", model: "claude-sonnet-5-5"}} = call(tenant)
      assert_received {:openai_request, request}
      assert request.path == "/v1/chat/completions"
      assert request.authorization == "Bearer sk-ant-0123456789abcdefghij"
      assert request["max_tokens"] == 100

      assert request["messages"] == [
               %{"role" => "system", "content" => "i"},
               %{"role" => "user", "content" => "x"}
             ]

      assert [%{input_tokens: 10, output_tokens: 5}] = usage_rows(tenant)
    end

    test "changing the provider without a new key is refused", %{tenant: tenant} do
      configure_openai(tenant)

      assert {:error, %UserError{en: "When changing the provider or URL, the API key has to be entered again."}} =
               save_own(tenant, %{"provider" => "openrouter", "apiKey" => ""})

      # Same provider without a key keeps the stored key.
      assert {:ok, _} = save_own(tenant, %{"provider" => "openai", "apiKey" => ""})
    end

    test "custom providers need a public HTTPS URL", %{tenant: tenant} do
      assert {:error, %UserError{}} =
               save_own(tenant, %{
                 "provider" => "custom",
                 "baseUrl" => "http://127.0.0.1:11434/v1",
                 "apiStyle" => "chat_completions",
                 "apiKey" => "sk-custom-0123456789abcdefghij"
               })
    end

    test "switching to the server access keeps the own key for later", %{tenant: tenant, server: server} do
      configure_openai(tenant)
      configure_server(server)

      assert {:ok, _} = save_own(tenant, %{"accessMode" => "server"})
      assert Access.mode(tenant.id) == :server
      assert Access.settings(tenant.id).api_key_encrypted != ""

      assert {:ok, _} = save_own(tenant, %{"accessMode" => "own", "provider" => "openai", "model" => "gpt-5.6-luna"})
      assert Access.mode(tenant.id) == :own
    end

    test "the server access cannot be chosen when it is not available", %{tenant: tenant} do
      assert {:error, %UserError{en: "The server's AI access is not available." <> _}} =
               save_own(tenant, %{"accessMode" => "server"})
    end
  end

  test "server settings validation and audit", %{server: server} do
    assert {:error, %UserError{en: "An API key is required for the initial setup."}} =
             ServerAccess.save(server, %{"provider" => "openai", "model" => "m"})

    configure_server(server)

    assert {:error, %UserError{en: "When changing the provider or URL, the API key has to be entered again."}} =
             ServerAccess.save(server, %{"provider" => "openrouter", "model" => "m", "apiKey" => ""})

    assert {:error, %UserError{}} =
             ServerAccess.save(server, %{"provider" => "openai", "model" => "m", "defaultMonthlyLimitUsd" => "-1"})

    actions =
      ReviewRelay.Control.ControlAuditLog |> Ash.read!(actor: ReviewRelay.Actor.system()) |> Enum.map(& &1.action)

    assert "ai.server_settings_updated" in actions
    refute Enum.any?(actions, &(&1 =~ @server_key))
  end

  test "a tenant admin cannot write the server settings", %{tenant: tenant} do
    assert {:error, %UserError{en: "You do not have permission for this action."}} =
             ServerAccess.save(ReviewRelay.Fixtures.actor(tenant, TestTenants.admin(tenant)), %{
               "provider" => "openai",
               "model" => "m",
               "apiKey" => @server_key
             })
  end
end
