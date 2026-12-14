defmodule MetriOwl.PushRelay.ConfigTest do
  # add-mobile-app-foundation, task 6.2: relay configuration from the environment; a start without address keys fails
  # with a clear message, and no value appears in an error.
  # Not async: validate!/0 reads the application environment.
  use ExUnit.Case, async: false

  alias MetriOwl.PushRelay.Config
  alias MetriOwl.PushRelayFixtures

  defp key64(bytes \\ 32), do: Base.encode64(:crypto.strong_rand_bytes(bytes))

  defp service_account(key \\ PushRelayFixtures.rsa_pem()) do
    Jason.encode!(%{
      "type" => "service_account",
      "project_id" => "relay-project",
      "client_email" => "relay@relay-project.example.test",
      "private_key" => key
    })
  end

  defp env(extra) do
    Map.merge(
      %{
        "METRIOWL_RELAY_ADDRESS_KEYS" => "k2:#{key64()},k1:#{key64()}",
        "METRIOWL_RELAY_PUBLIC_URL" => "https://push.example.test/"
      },
      extra
    )
  end

  test "minimal configuration: keys in order, origin, default app list, no platforms" do
    assert {:ok, config} = Config.from_env(env(%{}))
    assert [{"k2", k2}, {"k1", _}] = config[:address_keys]
    assert byte_size(k2) == 32
    assert config[:public_url] == "https://push.example.test"
    assert config[:apps] == ["com.metriowl.app"]
    assert config[:apns] == nil
    assert config[:fcm] == nil
    assert config[:limits][:address] == 60
  end

  test "APNs key (PEM with \\n escapes or base64), FCM service account (JSON or base64), apps and limits" do
    pem = PushRelayFixtures.ec_pem()

    for apns_key <- [String.replace(pem, "\n", "\\n"), Base.encode64(pem)],
        account <- [service_account(), Base.encode64(service_account())] do
      assert {:ok, config} =
               Config.from_env(
                 env(%{
                   "METRIOWL_RELAY_APNS_KEY" => apns_key,
                   "METRIOWL_RELAY_APNS_KEY_ID" => "ABC1234567",
                   "METRIOWL_RELAY_APNS_TEAM_ID" => "TEAM123456",
                   "METRIOWL_RELAY_FCM_SERVICE_ACCOUNT" => account,
                   "METRIOWL_RELAY_APP_IDS" => "com.metriowl.app, com.example.selfbuilt",
                   "METRIOWL_RELAY_RATE_LIMIT_ADDRESS" => "30"
                 })
               )

      assert %{key_id: "ABC1234567", team_id: "TEAM123456", private_key: "-----BEGIN" <> _} = config[:apns]
      assert %{project_id: "relay-project", client_email: "relay@relay-project.example.test"} = config[:fcm]
      assert config[:apps] == ["com.metriowl.app", "com.example.selfbuilt"]
      assert config[:limits][:address] == 30
    end
  end

  test "missing or broken values are refused with a message that names the variable, never the value" do
    secret_key = key64(16)
    pem = PushRelayFixtures.ec_pem()
    rsa = PushRelayFixtures.rsa_pem()

    cases = [
      {%{"METRIOWL_RELAY_ADDRESS_KEYS" => ""}, "METRIOWL_RELAY_ADDRESS_KEYS is missing"},
      {%{"METRIOWL_RELAY_ADDRESS_KEYS" => "k1:#{secret_key}"}, "METRIOWL_RELAY_ADDRESS_KEYS"},
      {%{"METRIOWL_RELAY_ADDRESS_KEYS" => "#{key64()}"}, "METRIOWL_RELAY_ADDRESS_KEYS"},
      {%{"METRIOWL_RELAY_ADDRESS_KEYS" => "k1:#{key64()},k1:#{key64()}"}, "twice"},
      {%{"METRIOWL_RELAY_PUBLIC_URL" => ""}, "METRIOWL_RELAY_PUBLIC_URL is missing"},
      {%{"METRIOWL_RELAY_PUBLIC_URL" => "http://push.example.test"}, "METRIOWL_RELAY_PUBLIC_URL"},
      {%{"METRIOWL_RELAY_PUBLIC_URL" => "https://push.example.test/relay"}, "METRIOWL_RELAY_PUBLIC_URL"},
      {%{"METRIOWL_RELAY_APP_IDS" => "not an app"}, "METRIOWL_RELAY_APP_IDS"},
      {%{"METRIOWL_RELAY_APNS_KEY" => pem}, "METRIOWL_RELAY_APNS_KEY_ID"},
      {%{
         "METRIOWL_RELAY_APNS_KEY" => rsa,
         "METRIOWL_RELAY_APNS_KEY_ID" => "ABC1234567",
         "METRIOWL_RELAY_APNS_TEAM_ID" => "TEAM123456"
       }, "METRIOWL_RELAY_APNS_KEY"},
      {%{"METRIOWL_RELAY_FCM_SERVICE_ACCOUNT" => service_account(pem)}, "METRIOWL_RELAY_FCM_SERVICE_ACCOUNT"},
      {%{"METRIOWL_RELAY_FCM_SERVICE_ACCOUNT" => "{broken"}, "METRIOWL_RELAY_FCM_SERVICE_ACCOUNT"},
      {%{"METRIOWL_RELAY_RATE_LIMIT_IP" => "-3"}, "METRIOWL_RELAY_RATE_LIMIT_IP"}
    ]

    for {extra, expected} <- cases do
      environment = env(extra)
      assert {:error, message} = Config.from_env(environment), inspect(Map.keys(extra))
      assert message =~ expected

      for {_name, value} <- environment, byte_size(value) > 12 do
        refute message =~ value
      end

      refute message =~ "PRIVATE KEY"
      refute message =~ secret_key
    end
  end

  test "validate!/0 stops the start without address keys or public URL" do
    previous = Application.get_env(:metriowl, MetriOwl.PushRelay)

    try do
      Application.put_env(:metriowl, MetriOwl.PushRelay, public_url: "https://push.example.test")
      assert_raise RuntimeError, ~r/METRIOWL_RELAY_ADDRESS_KEYS is missing/, &Config.validate!/0

      Application.put_env(:metriowl, MetriOwl.PushRelay, address_keys: [{"k1", :crypto.strong_rand_bytes(32)}])
      assert_raise RuntimeError, ~r/METRIOWL_RELAY_PUBLIC_URL is missing/, &Config.validate!/0

      Application.put_env(:metriowl, MetriOwl.PushRelay, PushRelayFixtures.relay_config())
      assert Config.validate!() == :ok
      assert Config.audience() == "https://push.example.test"
    after
      if previous,
        do: Application.put_env(:metriowl, MetriOwl.PushRelay, previous),
        else: Application.delete_env(:metriowl, MetriOwl.PushRelay)
    end
  end
end
