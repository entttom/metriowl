# This file is responsible for configuring your application
# and its dependencies with the aid of the Config module.
#
# This configuration file is loaded before any dependency and
# is restricted to this project.

# General application configuration
import Config

# Oban (open source). Queue limits mirror the semaphores of src/worker.ts (delivery 4, processing 3); one job per
# tenant and loop (unique per tenant) keeps tenants fair. ReviewRelay.Workers.Scheduler enqueues the per-tenant jobs
# at the cadences of the Node.js worker (delivery 15 s, processing 60 s, store poll when due).
config :reviewrelay, Oban,
  engine: Oban.Engines.Basic,
  notifier: Oban.Notifiers.Postgres,
  repo: ReviewRelay.Repo,
  queues: [delivery: 4, processing: 3, polling: 3, sales: 2, default: 5, maintenance: 2],
  plugins: [
    {Oban.Plugins.Pruner, max_age: 60 * 60 * 24},
    {Oban.Plugins.Lifeline, rescue_after: :timer.minutes(30)},
    # Server-wide jobs (not per tenant). Demo mode replaces this list in config/runtime.exs (no outbound traffic).
    {Oban.Plugins.Cron,
     crontab: [
       # ECB euro reference rates (ReviewRelay.Sales.FX), every 6 hours.
       {"17 */6 * * *", ReviewRelay.Workers.ExchangeRates}
     ]}
  ]

# These enable behaviors that will become the default in the next major
# version of Ash. Setting them now opts your application into the new
# behavior and ensures a seamless upgrade. See the backwards compatibility
# guide for an explanation of each setting:
# https://hexdocs.pm/ash/backwards-compatibility-config.html
config :ash,
  allow_forbidden_field_for_relationships_by_default: true,
  include_embedded_source_by_default?: false,
  show_keysets_for_all_actions?: false,
  default_page_type: :keyset,
  policies: [no_filter_static_forbidden_reads?: false],
  keep_read_action_loads_when_loading?: false,
  default_actions_require_atomic?: true,
  read_action_after_action_hooks_in_order?: true,
  bulk_actions_default_to_errors?: true,
  transaction_rollback_on_error?: true,
  redact_sensitive_values_in_errors?: true,
  default_string_length_count: :codepoints,
  infer_generic_action_reactors?: false,
  many_to_many_destroy_destination_on_match?: true,
  known_types: [AshPostgres.Timestamptz, AshPostgres.TimestamptzUsec]

config :spark,
  formatter: [
    remove_parens?: true,
    "Ash.Resource": [
      section_order: [
        :postgres,
        :resource,
        :code_interface,
        :actions,
        :policies,
        :pub_sub,
        :preparations,
        :changes,
        :validations,
        :multitenancy,
        :attributes,
        :relationships,
        :calculations,
        :aggregates,
        :identities
      ]
    ],
    "Ash.Domain": [section_order: [:resources, :policies, :authorization, :domain, :execution]]
  ]

config :reviewrelay,
  ash_domains: [
    ReviewRelay.Control,
    ReviewRelay.Accounts,
    ReviewRelay.Reviews,
    ReviewRelay.Notifications,
    ReviewRelay.AI,
    ReviewRelay.Intelligence,
    ReviewRelay.Insights,
    ReviewRelay.Sales,
    ReviewRelay.ASO,
    ReviewRelay.ProductAnalytics,
    ReviewRelay.Settings,
    ReviewRelay.Public
  ],
  namespace: ReviewRelay,
  ecto_repos: [ReviewRelay.Repo],
  generators: [timestamp_type: :utc_datetime]

# Configure the endpoint
config :reviewrelay, ReviewRelayWeb.Endpoint,
  url: [host: "localhost"],
  adapter: Bandit.PhoenixAdapter,
  render_errors: [
    formats: [html: ReviewRelayWeb.ErrorHTML, json: ReviewRelayWeb.ErrorJSON],
    layout: false
  ],
  pubsub_server: ReviewRelay.PubSub,
  live_view: [signing_salt: "D8r8ECoJ"]

# Configure LiveView
config :phoenix_live_view,
  # the attribute set on all root tags. Used for Phoenix.LiveView.ColocatedCSS.
  root_tag_attribute: "phx-r"

# Configure the mailer
#
# By default it uses the "Local" adapter which stores the emails
# locally. You can see the emails in your browser, at "/dev/mailbox".
#
# For production it's recommended to configure a different adapter
# at the `config/runtime.exs`.
config :reviewrelay, ReviewRelay.Mailer, adapter: Swoosh.Adapters.Local

# Configure esbuild (the version is required)
config :esbuild,
  version: "0.25.4",
  reviewrelay: [
    args:
      ~w(js/app.js --bundle --target=es2022 --outdir=../priv/static/assets/js --external:/fonts/* --external:/images/* --alias:@=.),
    cd: Path.expand("../assets", __DIR__),
    env: %{"NODE_PATH" => [Path.expand("../deps", __DIR__), Mix.Project.build_path()]}
  ],
  reviewrelay_css: [
    args: ~w(css/app.css --bundle --outdir=../priv/static/assets/css --loader:.svg=dataurl),
    cd: Path.expand("../assets", __DIR__)
  ]

# Configure Elixir's Logger
config :logger, :default_formatter,
  format: "$time $metadata[$level] $message\n",
  metadata: [:request_id]

# German is the default UI language (cookie reviewrelay_locale switches to English).
config :reviewrelay, ReviewRelayWeb.Gettext, default_locale: "de", locales: ~w(de en)

# Use Jason for JSON parsing in Phoenix
config :phoenix, :json_library, Jason

# Security review finding 13: request parameters that can carry secrets are filtered from logs (substring match,
# case-sensitive, so both spellings of the camelCase form fields are listed).
config :phoenix, :filter_parameters, ~w(
  password Password passphrase Passphrase secret Secret token Token code Code key Key
  webhook Webhook serviceAccount credential Credential pem authorization
)

# Import environment specific config. This must remain at the bottom
# of this file so it overrides the configuration defined above.
import_config "#{config_env()}.exs"
