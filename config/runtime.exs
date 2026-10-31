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

# Public demo mode (ReviewRelay.DemoMode): no outbound traffic, guarded account/server actions, demo accounts on the
# login page and a nightly reset of the demo workspace at 03:30 UTC.
demo_mode = String.downcase(System.get_env("REVIEWRELAY_DEMO_MODE") || "") in ~w(1 true yes on)
config :reviewrelay, :demo_mode, demo_mode

if demo_mode and config_env() != :test do
  config :reviewrelay, Oban,
    plugins: [
      {Oban.Plugins.Pruner, max_age: 60 * 60 * 24},
      {Oban.Plugins.Lifeline, rescue_after: :timer.minutes(30)},
      {Oban.Plugins.Cron, crontab: [{"30 3 * * *", ReviewRelay.Workers.DemoReset}]}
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

if config_env() != :test do
  data_dir =
    app_env.("DATA_DIR") ||
      if(config_env() == :prod, do: "/data", else: Path.expand("../tmp/data", __DIR__))

  File.mkdir_p!(data_dir)
  File.chmod(data_dir, 0o700)

  # Generated secrets are written once (tmp file with 0600, then hard-linked into place). When another process won
  # the race the existing file is read instead, exactly like src/lib/runtime-secrets.ts.
  read_or_create = fn files, generate, valid? ->
    existing =
      Enum.find_value(files, fn file ->
        path = Path.join(data_dir, file)

        case File.read(path) do
          {:ok, value} -> String.trim(value)
          _ -> nil
        end
      end)

    cond do
      existing && valid?.(existing) ->
        existing

      existing ->
        raise "#{hd(files)} in #{data_dir} is invalid"

      true ->
        target = Path.join(data_dir, hd(files))
        tmp = target <> ".tmp-" <> Integer.to_string(System.unique_integer([:positive]))
        value = generate.()
        File.write!(tmp, value <> "\n")
        File.chmod!(tmp, 0o600)

        result =
          case File.ln(tmp, target) do
            :ok -> value
            {:error, :eexist} -> target |> File.read!() |> String.trim()
          end

        File.rm(tmp)
        result
    end
  end

  session_secret =
    case System.get_env("SESSION_SECRET") do
      value when is_binary(value) and byte_size(value) >= 24 ->
        value

      value when is_binary(value) and value != "" ->
        raise "SESSION_SECRET must be at least 24 characters"

      _ ->
        read_or_create.(
          ["reviewrelay-session.secret"],
          fn -> Base.url_encode64(:crypto.strong_rand_bytes(48), padding: false) end,
          &(byte_size(&1) >= 24)
        )
    end

  encryption_key_hex =
    case System.get_env("APP_ENCRYPTION_KEY") do
      value when is_binary(value) and value != "" ->
        if Regex.match?(~r/^[a-fA-F0-9]{64}$/, value),
          do: value,
          else: raise("APP_ENCRYPTION_KEY must be 64 hex characters (32 bytes)")

      _ ->
        read_or_create.(
          ["reviewrelay-encryption.key"],
          fn -> Base.encode16(:crypto.strong_rand_bytes(32), case: :lower) end,
          &Regex.match?(~r/^[a-fA-F0-9]{64}$/, &1)
        )
    end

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
