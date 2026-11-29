import Config

config :metriowl, Oban, testing: :manual

# No exchange-rate fetch is enqueued when the test application starts.
config :metriowl, :fx_on_start, false

# No GeoIP database download in tests (lookups use a Geolix fake database where a test needs one).
config :metriowl, :geoip_autostart, false

config :ash,
  policies: [show_policy_breakdowns?: true],
  keyset_signing_secret: "lbkwu/nJOq7d6W/0EIf2VmZwBLC7ZRaBzZzetL0WMdY",
  disable_async?: true

# Configure your database
#
# The MIX_TEST_PARTITION environment variable can be used
# to provide built-in test partitioning in CI environment.
# Run `mix help test` for more information.
config :metriowl, MetriOwl.Repo,
  username: "postgres",
  password: "postgres",
  hostname: "localhost",
  database: "metriowl_test#{System.get_env("MIX_TEST_PARTITION")}",
  pool: Ecto.Adapters.SQL.Sandbox,
  pool_size: System.schedulers_online() * 2

# We don't run a server during test. If one is required,
# you can enable the server option below.
config :metriowl, MetriOwlWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 4002],
  secret_key_base: "HOjECAbnb1A8vne2i6OKo6uR9pytd569WqjARVCToOKcUIy8voBx2yIddKWLgyaF",
  server: false

# In test we don't send emails
config :metriowl, MetriOwl.Mailer, adapter: Swoosh.Adapters.Test

# Disable swoosh api client as it is only required for production adapters
config :swoosh, :api_client, false

# Print only warnings and errors during test
config :logger, level: :warning

# Initialize plugs at runtime for faster test compilation
config :phoenix, :plug_init_mode, :runtime

# Enable helpful, but potentially expensive runtime checks
config :phoenix_live_view,
  enable_expensive_runtime_checks: true

# Sort query params output of verified routes for robust url comparisons
config :phoenix,
  sort_verified_routes_query_params: true

config :metriowl,
  data_dir: Path.expand("../tmp/test-data", __DIR__),
  session_secret: "test-session-secret-0123456789abcdef",
  encryption_key: Base.decode16!("00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff", case: :lower)

config :argon2_elixir, t_cost: 1, m_cost: 8

config :metriowl,
  secure_cookies: false,
  scheduler_enabled: false,
  external_http_plug: {Req.Test, MetriOwl.ExternalHTTP},
  dns_resolver: MetriOwl.TestDNS

# No retry backoff for the OpenAI client in tests.
config :metriowl, openai_retry_backoff_ms: 0

# Machine API limits are exercised by their own tests with explicit values.
config :metriowl, MetriOwlWeb.Plugs.MachineRateLimit,
  ip: 1_000_000,
  credential: 1_000_000,
  write_credential: 1_000_000,
  slack: 1_000_000
