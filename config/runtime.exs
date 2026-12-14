import Config

# Runtime configuration for all environments (also `mix release`).
#
# Product settings use the METRIOWL_ prefix (meanings as in the Node.js version). New: DATABASE_URL.

app_env = fn name ->
  case System.get_env("METRIOWL_" <> name) do
    nil -> nil
    "" -> nil
    value -> value
  end
end

# Operating mode (MetriOwl.Application): the instance (default) or the push relay (METRIOWL_ROLE=push_relay: no
# database, only the relay endpoints; MetriOwl.PushRelay, docs/MOBILE.md). Tests always run as the instance.
role_value =
  if config_env() == :test, do: "", else: String.downcase(String.trim(System.get_env("METRIOWL_ROLE") || ""))

role =
  case role_value do
    value when value in ["", "app"] -> :app
    "push_relay" -> :push_relay
    _ -> raise "METRIOWL_ROLE must be empty, app or push_relay"
  end

config :metriowl, :role, role

# Public demo mode (MetriOwl.DemoMode): no outbound traffic, demo AI instead of AI providers, guarded
# account/server actions, an own sandbox per visitor (MetriOwl.DemoMode.Sandbox, maintained every minute), anonymous
# visitor statistics and a nightly reset of the shared demo workspace at 03:30 UTC.
demo_mode = String.downcase(System.get_env("METRIOWL_DEMO_MODE") || "") in ~w(1 true yes on)
config :metriowl, :demo_mode, demo_mode

demo_sandbox =
  [
    pool_size: app_env.("DEMO_POOL_SIZE"),
    max_active: app_env.("DEMO_MAX_SANDBOXES"),
    hours: app_env.("DEMO_SANDBOX_HOURS"),
    idle_hours: app_env.("DEMO_IDLE_HOURS"),
    starts_per_ip_hour: app_env.("DEMO_STARTS_PER_IP_HOUR")
  ]
  |> Enum.flat_map(fn
    {_key, nil} -> []
    {key, value} -> [{key, value |> String.trim() |> String.to_integer() |> max(0)}]
  end)

if demo_sandbox != [], do: config(:metriowl, :demo_sandbox, demo_sandbox)

if demo_mode and config_env() != :test do
  config :metriowl, Oban,
    plugins: [
      {Oban.Plugins.Pruner, max_age: 60 * 60 * 24},
      {Oban.Plugins.Lifeline, rescue_after: :timer.minutes(30)},
      {Oban.Plugins.Cron,
       crontab: [
         {"30 3 * * *", MetriOwl.Workers.DemoReset},
         {"* * * * *", MetriOwl.Workers.DemoSandboxes}
       ]}
    ]
end

# Mobile apps (add-mobile-app-foundation): METRIOWL_MOBILE_APPS=off is the server-wide emergency switch (no device
# sign-in, existing device sessions are refused, `device-sign-in` leaves GET /api/v1/meta). METRIOWL_PUSH_RELAY_URL
# is the push relay the devices register with (default https://push.metriowl.com; "off" = no device push).
mobile_apps = String.downcase(System.get_env("METRIOWL_MOBILE_APPS") || "on") not in ~w(0 false no off)
config :metriowl, :mobile_apps, mobile_apps

case app_env.("PUSH_RELAY_URL") do
  nil -> :ok
  value -> config(:metriowl, :push_relay_url, if(String.downcase(value) == "off", do: "", else: value))
end

# Extra fixed app clients (a self-built app with its own relay): METRIOWL_APP_CLIENTS="id=redirect_uri,id2=uri2".
# Invalid entries are ignored by MetriOwl.Auth.OAuth.Config.app_clients/0.
case app_env.("APP_CLIENTS") do
  nil ->
    :ok

  value ->
    clients =
      for entry <- String.split(value, ",", trim: true),
          [id, uri] <- [String.split(String.trim(entry), "=", parts: 2)],
          do: {String.trim(id), String.trim(uri)}

    config :metriowl, MetriOwl.Auth.OAuth, app_clients: clients
end

if System.get_env("PHX_SERVER") do
  config :metriowl, MetriOwlWeb.Endpoint, server: true
end

port = String.to_integer(System.get_env("PORT") || "3100")
config :metriowl, MetriOwlWeb.Endpoint, http: [port: port]

# Push relay (METRIOWL_ROLE=push_relay): address keys, public origin, allowed apps, APNs key and FCM service account
# from the METRIOWL_RELAY_* variables (MetriOwl.PushRelay.Config). The start stops here with a clear message when
# something is missing or malformed; the message names the variable, never its value.
if role == :push_relay do
  relay =
    case MetriOwl.PushRelay.Config.from_env(System.get_env()) do
      {:ok, relay} -> relay
      {:error, message} -> raise message
    end

  config :metriowl, MetriOwl.PushRelay, relay

  relay_uri = URI.parse(relay[:public_url])

  config :metriowl, MetriOwlWeb.PushRelayEndpoint,
    url: [host: relay_uri.host, port: relay_uri.port, scheme: relay_uri.scheme],
    http: [ip: if(config_env() == :prod, do: {0, 0, 0, 0, 0, 0, 0, 0}, else: {127, 0, 0, 1}), port: port],
    server: System.get_env("PHX_SERVER") != nil
end

if url = System.get_env("DATABASE_URL") do
  maybe_ipv6 = if System.get_env("ECTO_IPV6") in ~w(true 1), do: [:inet6], else: []

  config :metriowl, MetriOwl.Repo,
    url: url,
    pool_size: String.to_integer(System.get_env("POOL_SIZE") || "10"),
    socket_options: maybe_ipv6
end

# Machine API rate limits per minute (REST v1, MCP, telemetry, Slack): per credential and per client IP.
api_limits =
  [
    credential: app_env.("API_RATE_LIMIT"),
    ip: app_env.("API_RATE_LIMIT_IP"),
    write_credential: app_env.("API_WRITE_RATE_LIMIT")
  ]
  |> Enum.flat_map(fn
    {_key, nil} -> []
    {key, value} -> [{key, value |> String.trim() |> String.to_integer() |> max(1)}]
  end)

if api_limits != [], do: config(:metriowl, MetriOwlWeb.Plugs.MachineRateLimit, api_limits)

if config_env() != :test and role == :app do
  data_dir =
    app_env.("DATA_DIR") ||
      if(config_env() == :prod, do: "/data", else: Path.expand("../tmp/data", __DIR__))

  File.mkdir_p!(data_dir)
  File.chmod(data_dir, 0o700)

  # Environment values win; otherwise generated once into the data directory (src/lib/runtime-secrets.ts).
  session_secret = MetriOwl.RuntimeSecrets.session_secret(data_dir)
  encryption_key_hex = MetriOwl.RuntimeSecrets.encryption_key_hex(data_dir)

  secret_key_base =
    System.get_env("SECRET_KEY_BASE") ||
      Base.encode16(:crypto.mac(:hmac, :sha512, session_secret, "metriowl:phoenix-secret-key-base"),
        case: :lower
      )

  config :metriowl,
    data_dir: data_dir,
    session_secret: session_secret,
    encryption_key: Base.decode16!(encryption_key_hex, case: :mixed)

  config :metriowl, MetriOwlWeb.Endpoint, secret_key_base: secret_key_base

  config :ash,
    keyset_signing_secret: :crypto.mac(:hmac, :sha256, secret_key_base, "ash keyset signing")
end

if config_env() == :prod and role == :app do
  System.get_env("DATABASE_URL") ||
    raise """
    environment variable DATABASE_URL is missing.
    For example: ecto://USER:PASS@HOST/DATABASE
    """

  base_url = app_env.("BASE_URL")
  uri = if base_url, do: URI.parse(base_url), else: %URI{host: System.get_env("PHX_HOST") || "localhost"}

  config :metriowl, MetriOwlWeb.Endpoint,
    url: [host: uri.host, port: uri.port || 443, scheme: uri.scheme || "https"],
    http: [ip: {0, 0, 0, 0, 0, 0, 0, 0}, port: port]
end
