defmodule Revadra.Settings.Contracts do
  @moduledoc """
  Calls into other areas from the diagnostics and onboarding pages.

  Where a documented contract exists (`Revadra.Reviews.Poller`, `Revadra.Insights.Processing`) it is called
  directly. The remaining test actions of the Node.js debug page (App Store test, OpenAI test and transcription,
  Telegram test, test email) and the inline forms of the onboarding page have no contract stub yet; they are
  resolved here by module/function name and return `{:error, :not_implemented}` until the owning area provides
  them (requested in "Wünsche an das Fundament" of the Settings section). Tests can map a key to their own
  `{module, function}` with `Application.put_env(:revadra, Revadra.Settings.Contracts, %{key => {m, f}})`.

  | key | expected function | expected result |
  |---|---|---|
  | `:appstore_test` | `Revadra.Reviews.AppStore.test_connection(tenant_id, connection_id)` | `{:ok, %{name: app_name \\| nil}}` |
  | `:openai_test` | `Revadra.AI.OpenAI.test_connection(tenant_id)` | `{:ok, %{model, text}}` |
  | `:transcribe` | `Revadra.AI.OpenAI.transcribe(tenant_id, %{data, filename, content_type})` | `{:ok, %{model, text}}` |
  | `:telegram_test` | `Revadra.Notifications.Telegram.send_debug_test(tenant_id, target_id)` | `:ok` |
  | `:test_email` | `Revadra.Notifications.Email.send_test(tenant_id, actor, to)` | `:ok` |
  | `:connection_create` | `Revadra.Reviews.Connections.create(tenant_id, actor, params)` | `{:ok, connection}` |
  | `:connection_sync` | `Revadra.Reviews.Connections.sync_apps(tenant_id, actor, connection_id)` | `{:ok, %{created, updated}}` |
  | `:google_connection_save` | `Revadra.Reviews.GooglePlay.save_connection(tenant_id, actor, params)` | `{:ok, connection}` |
  | `:android_app_create` | `Revadra.Reviews.Apps.create_android(tenant_id, actor, params)` | `{:ok, app}` |
  | `:openai_save` | `Revadra.AI.Settings.save(tenant_id, actor, params)` | `{:ok, settings}` |
  | `:telemetry_save` | `Revadra.Public.Telemetry.save_integration(tenant_id, actor, params)` | `{:ok, %{id, ingest_secret}}` |
  """

  @defaults %{
    appstore_test: {Revadra.Reviews.AppStore, :test_connection},
    openai_test: {Revadra.AI.OpenAI, :test_connection},
    transcribe: {Revadra.AI.OpenAI, :transcribe},
    telegram_test: {Revadra.Notifications.Telegram, :send_debug_test},
    test_email: {Revadra.Notifications.Email, :send_test},
    connection_create: {Revadra.Reviews.Connections, :create},
    connection_sync: {Revadra.Reviews.Connections, :sync_apps},
    google_connection_save: {Revadra.Reviews.GooglePlay, :save_connection},
    android_app_create: {Revadra.Reviews.Apps, :create_android},
    openai_save: {Revadra.AI.Settings, :save},
    telemetry_save: {Revadra.Public.Telemetry, :save_integration}
  }

  @doc "Calls the contract `key` with `args`; `{:error, :not_implemented}` when the function does not exist."
  def call(key, args) when is_list(args) do
    {module, function} = Map.get(Application.get_env(:revadra, __MODULE__, %{}), key) || Map.fetch!(@defaults, key)

    if Code.ensure_loaded?(module) and function_exported?(module, function, length(args)),
      do: apply(module, function, args),
      else: {:error, :not_implemented}
  end

  @doc "Review poll of the tenant (`Revadra.Reviews.Poller.poll_tenant/2`)."
  def poll(tenant_id), do: dynamic(Revadra.Reviews.Poller, :poll_tenant, [tenant_id, [manual: true]])

  @doc "Release-notes sync (`Revadra.Reviews.Poller.sync_release_notes/1`)."
  def release_sync(tenant_id), do: dynamic(Revadra.Reviews.Poller, :sync_release_notes, [tenant_id])

  @doc "Insights and reports recalculation (`Revadra.Insights.Processing.run_tenant/2` with every step due)."
  def insights_run(tenant_id), do: dynamic(Revadra.Insights.Processing, :run_tenant, [tenant_id, %{force: true}])

  @doc "Telemetry sync (`Revadra.Public.Handoffs.sync_telemetry/1`)."
  def telemetry_sync(tenant_id), do: dynamic(Revadra.Public.Handoffs, :sync_telemetry, [tenant_id])

  @doc "Whether the session of `actor` is inside its step-up window (`Revadra.Auth.StepUp.active?/1`)."
  def step_up_active?(actor), do: dynamic(Revadra.Auth.StepUp, :active?, [actor]) == true

  @doc "Inline step-up (`Revadra.Auth.StepUp.verify/3`): `:ok` or `{:error, term}`."
  def step_up_verify(actor, params, client_ip) do
    case dynamic(Revadra.Auth.StepUp, :verify, [actor, params, client_ip]) do
      :ok -> :ok
      {:error, _} = error -> error
      _ -> {:error, :step_up_failed}
    end
  end

  # Contracts of other areas are stubs in this worktree; calling them through apply/3 keeps the compiler from
  # specialising on the stub return values (the owning area replaces the bodies).
  # Tests may redirect a documented contract with `%{{module, function} => {test_module, test_function}}`.
  defp dynamic(module, function, args) do
    {module, function} =
      Map.get(Application.get_env(:revadra, __MODULE__, %{}), {module, function}, {module, function})

    apply(module, function, args)
  end

  @doc "User-facing text for `{:error, :not_implemented}`."
  def not_available,
    do:
      Revadra.UserError.new(
        "Diese Funktion ist in dieser Installation noch nicht verfügbar.",
        "This function is not available in this installation yet."
      )
end
