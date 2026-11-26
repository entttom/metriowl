import Config

# Digested static files (mix assets.deploy).
config :metriowl, MetriOwlWeb.Endpoint, cache_static_manifest: "priv/static/cache_manifest.json"

# No HTTP client for API mailers: mail is sent via SMTP (Swoosh.Adapters.SMTP, per tenant), every other outgoing
# request goes through MetriOwl.ExternalHTTP.
config :swoosh, api_client: false, local: false

config :logger, level: :info

# TLS is terminated by the reverse proxy (METRIOWL_BASE_URL https://… enables __Host- cookies).

# HTTPS redirect + HSTS (Plug.SSL) apply only when METRIOWL_BASE_URL is https://…; plain-HTTP installations (no
# proxy, local evaluation) and the container health check keep working. See MetriOwlWeb.SSLPolicy.
config :metriowl, MetriOwlWeb.Endpoint,
  force_ssl: [
    rewrite_on: [:x_forwarded_proto],
    exclude: [
      hosts: ["localhost", "127.0.0.1"],
      paths: ["/api/health"],
      conn: {MetriOwlWeb.SSLPolicy, :exclude?, []}
    ]
  ]
