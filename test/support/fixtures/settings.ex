defmodule ReviewRelay.SettingsFixtures do
  @moduledoc "Test helpers of the Settings area."

  alias ReviewRelay.Tenancy

  @doc """
  Compiles the tenant migrations once per test VM without the 5 s call timeout of AshPostgres' compile cache
  (scratch schemas of restore drills are created inside tests).
  """
  def warm_tenant_migrations! do
    case AshPostgres.MigrationCompileCache.start_link() do
      {:ok, _} -> :ok
      {:error, {:already_started, _}} -> :ok
    end

    for file <- Path.wildcard(Path.expand("priv/repo/tenant_migrations/*.exs")) do
      Agent.get_and_update(
        AshPostgres.MigrationCompileCache,
        fn state ->
          Code.put_compiler_option(:ignore_module_conflict, true)
          {:ok, Map.put_new_lazy(state, file, fn -> Code.compile_file(file) end)}
        end,
        :infinity
      )
    end

    Code.put_compiler_option(:ignore_module_conflict, false)
    :ok
  end

  def app_store_connection_fixture(tenant, attrs \\ %{}) do
    ReviewRelay.Fixtures.create!(
      tenant,
      ReviewRelay.Reviews.AppStoreConnection,
      Map.merge(
        %{name: "ASC", key_type: "team", key_id: "KEY", private_key_encrypted: "x", enabled: true},
        Map.new(attrs)
      )
    )
  end

  def google_play_connection_fixture(tenant, attrs \\ %{}) do
    ReviewRelay.Fixtures.create!(
      tenant,
      ReviewRelay.Reviews.GooglePlayConnection,
      Map.merge(%{name: "Play", service_account_encrypted: "enc", enabled: true}, Map.new(attrs))
    )
  end

  def admin_actor(tenant) do
    admin = ReviewRelay.TestTenants.admin(tenant)
    ReviewRelay.Auth.Access.actor_for_user(tenant, admin)
  end

  @doc "Runs a JSON stub for `ReviewRelay.ExternalHTTP`."
  def stub_json(fun) do
    Req.Test.stub(ReviewRelay.ExternalHTTP, fn conn ->
      {status, body} = fun.(conn)
      conn |> Plug.Conn.put_resp_content_type("application/json") |> Plug.Conn.send_resp(status, Jason.encode!(body))
    end)
  end

  def opts(tenant), do: Tenancy.system_opts(tenant.id)
end

defmodule ReviewRelay.SettingsFixtures.StepUpOk do
  @moduledoc "Step-up stand-in for tests (the Auth area owns the real implementation)."
  def active?(_actor), do: false
  def verify(_actor, %{"stepUpPassword" => "correct-password"}, _ip), do: :ok
  def verify(_actor, _params, _ip), do: {:error, :invalid}
end

defmodule ReviewRelay.SettingsFixtures.StepUpActive do
  @moduledoc "Step-up window always active (tests)."
  def active?(_actor), do: true
  def verify(_actor, _params, _ip), do: :ok
end

defmodule ReviewRelay.SettingsFixtures.Contracts do
  @moduledoc "Stand-ins for other areas' functions used by the diagnostics and onboarding pages."
  def appstore_test(_tenant_id, _connection_id), do: {:ok, %{name: "Demo App"}}
  def openai_test(_tenant_id), do: {:ok, %{model: "gpt-test", text: "pong"}}
  def telegram_test(_tenant_id, _target_id), do: :ok
  def failing(_tenant_id, _id), do: {:error, "401 Unauthorized"}
  def transcribe(_tenant_id, %{data: data}), do: {:ok, %{model: "whisper-test", text: "heard #{byte_size(data)} bytes"}}
  def ok3(_tenant_id, _actor, _params), do: {:ok, %{}}
end
