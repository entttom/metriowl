defmodule MetriOwl.PushRelayFixtures do
  @moduledoc """
  Fixtures of the push relay: a complete relay configuration with throwaway keys (`relay_config/1`, put in place with
  `use_relay_config/1` from a test), sender key pairs of an instance and VAPID headers as an instance sends them.
  Nothing here is a real credential.
  """

  import ExUnit.Callbacks, only: [on_exit: 1, start_supervised!: 1]

  alias MetriOwl.Notifications.WebPush

  @public_url "https://push.example.test"
  @apns_token String.duplicate("ab", 32)
  @fcm_token "fcm-token_" <> String.duplicate("x", 120) <> ":APA91b"

  def public_url, do: @public_url
  def apns_token, do: @apns_token
  def fcm_token, do: @fcm_token

  @doc "A fresh 32-byte address key."
  def address_key, do: :crypto.strong_rand_bytes(32)

  @doc "A throwaway EC P-256 private key (PEM), like an APNs .p8 key."
  def ec_pem, do: JOSE.JWK.generate_key({:ec, :secp256r1}) |> JOSE.JWK.to_pem() |> elem(1)

  @doc "A throwaway RSA private key (PEM), like the key of a Google service account."
  def rsa_pem, do: JOSE.JWK.generate_key({:rsa, 2048}) |> JOSE.JWK.to_pem() |> elem(1)

  @doc "A relay configuration (keyword list of `config :metriowl, MetriOwl.PushRelay`) with both platforms set up."
  def relay_config(overrides \\ []) do
    Keyword.merge(
      [
        address_keys: [{"k2", address_key()}],
        public_url: @public_url,
        apps: ["com.metriowl.app", "com.example.other"],
        apns: %{key_id: "RELAYKEY01", team_id: "RELAYTEAM1", private_key: ec_pem()},
        fcm: %{project_id: "relay-project", client_email: "relay@relay-project.example.test", private_key: rsa_pem()},
        limits: [address: 1000, ip: 1000, issue_ip: 1000, window_ms: 60_000]
      ],
      overrides
    )
  end

  @doc """
  Puts a relay configuration in place for the calling test (restored afterwards) and starts the relay's rate limit
  counters unless they run already. Can be called again in a test to change the configuration. Tests using it must
  not be async.
  """
  def use_relay_config(overrides \\ []) do
    previous = Application.get_env(:metriowl, MetriOwl.PushRelay)
    config = relay_config(overrides)
    Application.put_env(:metriowl, MetriOwl.PushRelay, config)

    on_exit(fn ->
      if previous,
        do: Application.put_env(:metriowl, MetriOwl.PushRelay, previous),
        else: Application.delete_env(:metriowl, MetriOwl.PushRelay)
    end)

    if :ets.whereis(MetriOwl.PushRelay.RateLimit) == :undefined,
      do: start_supervised!({MetriOwl.PushRelay.RateLimit, clean_period: 60_000})

    config
  end

  @doc "A sender key pair of an instance: `%{subject, public_key, private_key}` (unpadded base64url)."
  def sender do
    {public_key, private_key} = WebPush.generate_keys()
    %{subject: "mailto:ops@example.test", public_key: public_key, private_key: private_key}
  end

  @doc "The `Authorization` header an instance sends to `url` (exactly as Web Push: 12 h expiry, origin as `aud`)."
  def vapid(sender, url \\ @public_url <> "/v1/push/x"), do: WebPush.vapid_authorization(URI.parse(url), sender)

  @doc "A VAPID header with chosen claims (for expired or misdirected signatures)."
  def vapid_with_claims(sender, claims) do
    {:ok, public} = Base.url_decode64(sender.public_key, padding: false)
    {:ok, private} = Base.url_decode64(sender.private_key, padding: false)
    jwk = JOSE.JWK.from_key({:ECPrivateKey, 1, private, {:namedCurve, {1, 2, 840, 10_045, 3, 1, 7}}, public, nil})
    {_, token} = jwk |> JOSE.JWT.sign(%{"alg" => "ES256", "typ" => "JWT"}, claims) |> JOSE.JWS.compact()
    "vapid t=#{token}, k=#{sender.public_key}"
  end

  @doc "Parameters of `POST /v1/addresses`."
  def address_params(sender, overrides \\ %{}) do
    Map.merge(
      %{
        "platform" => "ios",
        "kind" => "alert",
        "token" => @apns_token,
        "environment" => "production",
        "app" => "com.metriowl.app",
        "senderKey" => sender.public_key
      },
      overrides
    )
  end

  @doc "Issues an address through the relay (configuration must be in place)."
  def issue!(sender, overrides \\ %{}) do
    {:ok, %{address: address}} = MetriOwl.PushRelay.issue_address(address_params(sender, overrides), "198.51.100.7")
    address
  end
end
