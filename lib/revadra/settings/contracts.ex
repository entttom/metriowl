defmodule Revadra.Settings.Contracts do
  @moduledoc """
  Calls into other areas from the diagnostics, onboarding and support pages.

  Every key maps to a public function of the owning area; the small adapters below only turn that area's result
  into the shape the Settings pages render (`{:ok, …}` / `{:error, %UserError{} | term}`). Tests can map a key to
  their own `{module, function}` (same arguments as the adapter) with
  `Application.put_env(:revadra, Revadra.Settings.Contracts, %{key => {m, f}})`.

  | key | owning function | adapter result |
  |---|---|---|
  | `:appstore_test` | `Revadra.Reviews.AppStore.test_connection/2` | `{:ok, %{name: app_name \\| nil}}` |
  | `:openai_test` | `Revadra.AI.OpenAI.test_connection/2` | `{:ok, %{model, text}}` |
  | `:transcribe` | `Revadra.AI.OpenAI.transcribe/3` | `{:ok, %{model, text}}` |
  | `:telegram_test` | `Revadra.Telegram.Debug.send_test/2` | `:ok` |
  | `:test_email` | `Revadra.Notifications.SmtpSettings.test_email/2` | `{:ok, message, detail}` / `{:error, message, detail}` |
  | `:connection_create` | `Revadra.Reviews.Connections.create/3` | `{:ok, {de, en}}` |
  | `:connection_sync` | `Revadra.Reviews.Connections.sync/2` | `{:ok, {de, en}}` |
  | `:google_connection_save` | `Revadra.Reviews.AppSettings.save_google_connection/2` | `{:ok, {de, en}}` |
  | `:android_app_create` | `Revadra.Reviews.AppSettings.create_android/2` | `{:ok, {de, en}}` |
  | `:openai_save` | `Revadra.AI.Settings.save_openai/2` | `{:ok, {de, en} \\| nil}` |
  | `:telemetry_save` | `Revadra.Public.Telemetry.save_integration/2` | `{:ok, %{id, ingest_secret}}` |

  Documented contracts without an adapter (poller, insights processing, telemetry sync, step-up) are called through
  `apply/3`, so a test can redirect them with `%{{module, function} => {test_module, test_function}}`.
  """

  alias Revadra.UserError

  @keys ~w(appstore_test openai_test transcribe telegram_test test_email connection_create connection_sync
           google_connection_save android_app_create openai_save telemetry_save)a

  @doc "Calls the contract `key` with `args` (see the table)."
  def call(key, args) when key in @keys and is_list(args) do
    {module, function} = Map.get(Application.get_env(:revadra, __MODULE__, %{}), key, {__MODULE__, key})
    apply(module, function, args)
  end

  # ------------------------------------------------------------------------------------------------- adapters

  @doc false
  def appstore_test(tenant_id, connection_id) do
    with {:ok, json} <- Revadra.Reviews.AppStore.test_connection(tenant_id, connection_id) do
      first = json |> Map.get("data", []) |> List.wrap() |> List.first() || %{}
      {:ok, %{name: get_in(first, ["attributes", "name"])}}
    end
  end

  @doc false
  def openai_test(tenant_id), do: Revadra.AI.OpenAI.test_connection(tenant_id)

  @doc false
  def transcribe(tenant_id, %{data: data} = upload),
    do: Revadra.AI.OpenAI.transcribe(tenant_id, data, filename: upload[:filename], content_type: upload[:content_type])

  @doc false
  def telegram_test(tenant_id, target_id), do: Revadra.Telegram.Debug.send_test(tenant_id, target_id)

  @doc false
  def test_email(_tenant_id, actor, to), do: Revadra.Notifications.SmtpSettings.test_email(actor, to)

  @doc false
  def connection_create(_tenant_id, actor, params),
    do: actor |> Revadra.Reviews.Connections.create(params) |> pair_result()

  @doc false
  def connection_sync(_tenant_id, actor, connection_id),
    do: actor |> Revadra.Reviews.Connections.sync(connection_id) |> pair_result()

  @doc false
  def google_connection_save(_tenant_id, actor, params),
    do: actor |> Revadra.Reviews.AppSettings.save_google_connection(params) |> pair_result()

  @doc false
  def android_app_create(_tenant_id, actor, params),
    do: actor |> Revadra.Reviews.AppSettings.create_android(params) |> pair_result()

  @doc false
  def openai_save(_tenant_id, actor, params) do
    case Revadra.AI.Settings.save_openai(actor, params) do
      {:ok, %Revadra.AI.Feedback{message: %UserError{de: de, en: en}}} -> {:ok, {de, en}}
      {:ok, _} -> {:ok, nil}
      {:error, %Revadra.AI.Feedback{message: message}} -> {:error, message}
      {:error, _} = error -> error
    end
  end

  @doc false
  def telemetry_save(_tenant_id, actor, params), do: Revadra.Public.Telemetry.save_integration(actor, params)

  # Reviews returns `{:ok, {de, en}}` or `{:error, {de, en}, detail}`.
  defp pair_result({:ok, {_de, _en}} = ok), do: ok
  defp pair_result({:error, {de, en}, _detail}), do: {:error, UserError.new(de, en)}

  # ------------------------------------------------------------------------------------------------- contracts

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

  # Tests may redirect a documented contract with `%{{module, function} => {test_module, test_function}}`.
  defp dynamic(module, function, args) do
    {module, function} =
      Map.get(Application.get_env(:revadra, __MODULE__, %{}), {module, function}, {module, function})

    apply(module, function, args)
  end
end
