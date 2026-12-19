defmodule MetriOwl.SettingsFixtures do
  @moduledoc "Test helpers of the Settings area."

  alias MetriOwl.Tenancy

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
    MetriOwl.Fixtures.create!(
      tenant,
      MetriOwl.Reviews.AppStoreConnection,
      Map.merge(
        %{name: "ASC", key_type: "team", key_id: "KEY", private_key_encrypted: "x", enabled: true},
        Map.new(attrs)
      )
    )
  end

  def google_play_connection_fixture(tenant, attrs \\ %{}) do
    MetriOwl.Fixtures.create!(
      tenant,
      MetriOwl.Reviews.GooglePlayConnection,
      Map.merge(%{name: "Play", service_account_encrypted: "enc", enabled: true}, Map.new(attrs))
    )
  end

  @doc """
  The GitHub App of `tenant` with a throwaway RSA key (JWTs can be signed), client secret and webhook secret
  (`attrs` override; `client_secret: nil` / `webhook_secret: nil` leave them out).
  """
  def github_app_fixture(tenant, attrs \\ %{}) do
    attrs = Map.new(attrs)
    pem = JOSE.JWK.generate_key({:rsa, 2048}) |> JOSE.JWK.to_pem() |> elem(1)
    secret = fn key, default -> Map.get(attrs, key, default) end

    encrypt = fn
      nil -> nil
      value -> MetriOwl.Crypto.encrypt_secret(tenant.id, value)
    end

    MetriOwl.Fixtures.create!(tenant, MetriOwl.Settings.GithubAppConfig, %{
      id: 1,
      app_id: Map.get(attrs, :app_id, 4711),
      client_id: "Iv1.testclient",
      slug: "metriowl-test",
      name: "MetriOwl Test",
      owner_login: "acme",
      private_key_encrypted: MetriOwl.Crypto.encrypt_secret(tenant.id, pem),
      client_secret_encrypted: encrypt.(secret.(:client_secret, "client-secret-1")),
      webhook_secret_encrypted: encrypt.(secret.(:webhook_secret, "webhook-secret-1"))
    })
  end

  @doc "A GitHub connection of `user` (tokens encrypted; `attrs`: `:login`, `:github_user_id`, `:access_expires_at`, …)."
  def github_connection_fixture(tenant, user, attrs \\ %{}) do
    attrs = Map.new(attrs)

    MetriOwl.Fixtures.create!(tenant, MetriOwl.Settings.GithubUserConnection, %{
      user_id: user.id,
      github_user_id: Map.get(attrs, :github_user_id, 7001),
      github_login: Map.get(attrs, :login, "tom-gh"),
      access_token_encrypted: MetriOwl.Crypto.encrypt_secret(tenant.id, Map.get(attrs, :access_token, "ghu_access")),
      access_expires_at: Map.get(attrs, :access_expires_at, DateTime.add(DateTime.utc_now(), 3600, :second)),
      refresh_token_encrypted: MetriOwl.Crypto.encrypt_secret(tenant.id, Map.get(attrs, :refresh_token, "ghr_refresh")),
      refresh_expires_at: Map.get(attrs, :refresh_expires_at, DateTime.add(DateTime.utc_now(), 86_400 * 30, :second))
    })
  end

  def admin_actor(tenant) do
    admin = MetriOwl.TestTenants.admin(tenant)
    MetriOwl.Auth.Access.actor_for_user(tenant, admin)
  end

  @doc "Runs a JSON stub for `MetriOwl.ExternalHTTP`."
  def stub_json(fun) do
    Req.Test.stub(MetriOwl.ExternalHTTP, fn conn ->
      {status, body} = fun.(conn)
      conn |> Plug.Conn.put_resp_content_type("application/json") |> Plug.Conn.send_resp(status, Jason.encode!(body))
    end)
  end

  def opts(tenant), do: Tenancy.system_opts(tenant.id)
end

defmodule MetriOwl.SettingsFixtures.StepUpOk do
  @moduledoc "Step-up stand-in for tests (the Auth area owns the real implementation)."
  def active?(_actor), do: false
  def verify(_actor, %{"stepUpPassword" => "correct-password"}, _ip), do: :ok
  def verify(_actor, _params, _ip), do: {:error, :invalid}
end

defmodule MetriOwl.SettingsFixtures.StepUpActive do
  @moduledoc "Step-up window always active (tests)."
  def active?(_actor), do: true
  def verify(_actor, _params, _ip), do: :ok
end

defmodule MetriOwl.SettingsFixtures.Contracts do
  @moduledoc "Stand-ins for other areas' functions used by the diagnostics and onboarding pages."
  def appstore_test(_tenant_id, _connection_id), do: {:ok, %{name: "Demo App"}}
  def openai_test(_tenant_id), do: {:ok, %{model: "gpt-test", text: "pong"}}
  def telegram_test(_tenant_id, _target_id), do: :ok
  def failing(_tenant_id, _id), do: {:error, "401 Unauthorized"}
  def transcribe(_tenant_id, %{data: data}), do: {:ok, %{model: "whisper-test", text: "heard #{byte_size(data)} bytes"}}
  def ok3(_tenant_id, _actor, _params), do: {:ok, %{}}
end
