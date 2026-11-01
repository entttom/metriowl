import Config

# Runtime configuration for all environments (also `mix release`).
#
# Product settings use the REVIEWRELAY_ prefix (meanings as in the Node.js version). New: DATABASE_URL.

app_env = fn name ->
  case System.get_env("REVIEWRELAY_" <> name) do
    nil -> nil
    "" -> nil
    value -> value
  end
end

# Public demo mode (ReviewRelay.DemoMode): no outbound traffic, demo AI instead of AI providers, guarded
# account/server actions, an own sandbox per visitor (ReviewRelay.DemoMode.Sandbox, maintained every minute), anonymous
# visitor statistics and a nightly reset of the shared demo workspace at 03:30 UTC.
demo_mode = String.downcase(System.get_env("REVIEWRELAY_DEMO_MODE") || "") in ~w(1 true yes on)
config :reviewrelay, :demo_mode, demo_mode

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

if demo_sandbox != [], do: config(:reviewrelay, :demo_sandbox, demo_sandbox)

if demo_mode and config_env() != :test do
  config :reviewrelay, Oban,
    plugins: [
      {Oban.Plugins.Pruner, max_age: 60 * 60 * 24},
      {Oban.Plugins.Lifeline, rescue_after: :timer.minutes(30)},
      {Oban.Plugins.Cron,
       crontab: [
         {"30 3 * * *", ReviewRelay.Workers.DemoReset},
         {"* * * * *", ReviewRelay.Workers.DemoSandboxes}
       ]}
    ]
end

if System.get_env("PHX_SERVER") do
  config :reviewrelay, ReviewRelayWeb.Endpoint, server: true
end

port = String.to_integer(System.get_env("PORT") || "3100")
config :reviewrelay, ReviewRelayWeb.Endpoint, http: [port: port]

if url = System.get_env("DATABASE_URL") do
  maybe_ipv6 = if System.get_env("ECTO_IPV6") in ~w(true 1), do: [:inet6], else: []

  config :reviewrelay, ReviewRelay.Repo,
    url: url,
    pool_size: String.to_integer(System.get_env("POOL_SIZE") || "10"),
    socket_options: maybe_ipv6
end

# Machine API rate limits per minute (REST v1, MCP, telemetry, Slack): per credential and per client IP.
api_limits =
  [credential: app_env.("API_RATE_LIMIT"), ip: app_env.("API_RATE_LIMIT_IP")]
  |> Enum.flat_map(fn
    {_key, nil} -> []
    {key, value} -> [{key, value |> String.trim() |> String.to_integer() |> max(1)}]
  end)

if api_limits != [], do: config(:reviewrelay, ReviewRelayWeb.Plugs.MachineRateLimit, api_limits)

if config_env() != :test do
  data_dir =
    app_env.("DATA_DIR") ||
      if(config_env() == :prod, do: "/data", else: Path.expand("../tmp/data", __DIR__))

  File.mkdir_p!(data_dir)
  File.chmod(data_dir, 0o700)

  # Environment values win; otherwise generated once into the data directory (src/lib/runtime-secrets.ts).
  session_secret = ReviewRelay.RuntimeSecrets.session_secret(data_dir)
  encryption_key_hex = ReviewRelay.RuntimeSecrets.encryption_key_hex(data_dir)

  secret_key_base =
    System.get_env("SECRET_KEY_BASE") ||
      Base.encode16(:crypto.mac(:hmac, :sha512, session_secret, "reviewrelay:phoenix-secret-key-base"),
        case: :lower
      )

  config :reviewrelay,
    data_dir: data_dir,
    session_secret: session_secret,
    encryption_key: Base.decode16!(encryption_key_hex, case: :mixed)

  config :reviewrelay, ReviewRelayWeb.Endpoint, secret_key_base: secret_key_base

  config :ash,
    keyset_signing_secret: :crypto.mac(:hmac, :sha256, secret_key_base, "ash keyset signing")
end

if config_env() == :prod do
  System.get_env("DATABASE_URL") ||
    raise """
    environment variable DATABASE_URL is missing.
    For example: ecto://USER:PASS@HOST/DATABASE
    """

  base_url = app_env.("BASE_URL")
  uri = if base_url, do: URI.parse(base_url), else: %URI{host: System.get_env("PHX_HOST") || "localhost"}

  config :reviewrelay, ReviewRelayWeb.Endpoint,
    url: [host: uri.host, port: uri.port || 443, scheme: uri.scheme || "https"],
    http: [ip: {0, 0, 0, 0, 0, 0, 0, 0}, port: port]
end
