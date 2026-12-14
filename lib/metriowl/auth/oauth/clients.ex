defmodule MetriOwl.Auth.OAuth.Clients do
  @moduledoc """
  OAuth clients of the MCP endpoint (table `oauth_clients`). A client becomes known in two ways:

  * Dynamic Client Registration (RFC 7591, `POST /api/oauth/register`): claude.ai registers a new client per
    connection, so registration is strictly checked, bounded and cleaned up.
  * Client ID Metadata Document (CIMD): the `client_id` is the https address of a JSON document on an allowed host
    (claude.ai, claude.com, chatgpt.com), fetched through `MetriOwl.ExternalHTTP.vendor_request/3` without
    redirects and cached for an hour.

  * App clients of the MetriOwl mobile apps (`source` "app"): fixed in `MetriOwl.Auth.OAuth.Config.app_clients/0`,
    each with exactly one redirect address (private-use URI scheme). The row is created on first use and kept in step
    with the configuration; only these clients may ask for a device session (`/api/v1`).

  For registered and metadata clients only redirect addresses on the allow-list (`MetriOwl.Auth.OAuth.Config.redirect_targets/0`, plus
  loopback for CLI clients) are accepted, so the code is only ever sent back to a known app. All clients are public
  (`token_endpoint_auth_method: none`); PKCE protects the code.
  """

  require Logger

  alias MetriOwl.Auth.OAuth.{Config, Error, Secrets}
  alias MetriOwl.Repo

  @max_redirect_uris 10
  @max_redirect_uri_length 2000
  @max_client_name 200
  @metadata_max_bytes 64 * 1024
  @metadata_cache_seconds 3600
  @loopback_hosts ["localhost", "127.0.0.1", "[::1]", "::1"]
  @now "(now() AT TIME ZONE 'utc')"
  @columns "id::text, client_id, source, client_name, redirect_uris"

  # ------------------------------------------------------------------------------------------- redirect addresses

  @doc "Loopback redirect of a CLI client (`http://localhost|127.0.0.1|[::1]`, any port)."
  def loopback?(%URI{scheme: "http", host: host}), do: host in @loopback_hosts
  def loopback?(_), do: false

  @doc """
  May the browser be sent to this address? https on an allowed host (default port; for hosts with known callback
  paths exactly such a path, no query and no percent-encoding), or a loopback address over http. Never fragments,
  user info, whitespace, control characters or backslashes (browsers read a backslash as a slash).
  """
  def allowed_redirect_uri?(value) when is_binary(value) do
    with true <- byte_size(value) in 1..@max_redirect_uri_length,
         false <- Regex.match?(~r/[\s\\\x{0000}-\x{001f}\x{007f}]/u, value),
         %URI{fragment: nil, userinfo: nil, host: host} = uri when is_binary(host) and host != "" <- URI.parse(value) do
      cond do
        loopback?(uri) -> Config.get(:allow_loopback) == true
        uri.scheme != "https" -> false
        true -> allowed_target?(uri, value)
      end
    else
      _ -> false
    end
  end

  def allowed_redirect_uri?(_), do: false

  defp allowed_target?(%URI{host: host, port: port, path: path, query: query}, raw) do
    host = String.downcase(host)

    port_ok = port in [nil, 443]

    port_ok and
      Enum.any?(Config.redirect_targets(), fn
        {^host, :any} ->
          true

        {^host, paths} when is_list(paths) ->
          is_nil(query) and not String.contains?(raw, "%") and Enum.any?(paths, &path_matches?(path || "/", &1))

        _ ->
          false
      end)
  end

  defp path_matches?(path, allowed) do
    if String.ends_with?(allowed, "/"),
      do:
        String.starts_with?(path, allowed) and
          Regex.match?(~r/^[A-Za-z0-9_-]+$/, String.replace_prefix(path, allowed, "")),
      else: path == allowed
  end

  @doc "Exact match with a registered address; for loopback addresses the port may differ (RFC 8252 §7.3)."
  def redirect_uri_matches?(registered, requested) when is_list(registered) and is_binary(requested) do
    requested in registered or
      (loopback?(URI.parse(requested)) and
         Enum.any?(registered, fn entry ->
           a = URI.parse(entry)
           b = URI.parse(requested)
           loopback?(a) and a.host == b.host and a.path == b.path and a.query == b.query
         end))
  end

  def redirect_uri_matches?(_, _), do: false

  @doc "Host shown to the user and stored on the connection (for loopback: the loopback host)."
  def redirect_host(uri) when is_binary(uri), do: uri |> URI.parse() |> Map.get(:host, "") |> String.downcase()

  # ------------------------------------------------------------------------------------------- registration

  @doc "RFC 7591 registration. Returns the response body or raises `MetriOwl.Auth.OAuth.Error`."
  def register(metadata, ip) when is_map(metadata) do
    redirect_uris = validate_redirect_uris!(metadata["redirect_uris"])
    validate_grant_types!(metadata["grant_types"])
    validate_response_types!(metadata["response_types"])

    ip = ip_key(ip)
    # Registration is open: never-connected clients are bounded per IP and in total. Hitting a bound evicts the
    # oldest unused clients instead of refusing, so filling the quota cannot block everyone else.
    evict_unused("dcr", Config.get(:max_unused_clients_per_ip), ip)
    evict_unused("dcr", Config.get(:max_unused_clients), nil)

    client_id = Secrets.client_id()
    name = clean_name(metadata["client_name"])

    %{rows: [[issued_at]]} =
      Repo.query!(
        """
        INSERT INTO oauth_clients (client_id, source, client_name, redirect_uris, created_ip)
        VALUES ($1, 'dcr', $2, $3, $4) RETURNING created_at
        """,
        [client_id, name, redirect_uris, ip]
      )

    %{
      client_id: client_id,
      client_id_issued_at: issued_at |> DateTime.from_naive!("Etc/UTC") |> DateTime.to_unix(),
      redirect_uris: redirect_uris,
      # Public client: no secret. A requested client_secret_* method is replaced by none (RFC 7591 §3.2.1).
      token_endpoint_auth_method: "none",
      grant_types: ["authorization_code", "refresh_token"],
      response_types: ["code"]
    }
    |> then(fn body -> if name, do: Map.put(body, :client_name, name), else: body end)
  end

  def register(_, _), do: raise(Error.new("invalid_client_metadata", "client metadata must be a JSON object"))

  defp validate_redirect_uris!(list) when is_list(list) and list != [] and length(list) <= @max_redirect_uris do
    uris = Enum.uniq(list)

    Enum.each(uris, fn uri ->
      unless allowed_redirect_uri?(uri) do
        Logger.warning("[oauth] registration: redirect address rejected: #{loggable(uri)}")
        raise Error.new("invalid_redirect_uri", "redirect_uri is not allowed for this server")
      end
    end)

    uris
  end

  defp validate_redirect_uris!(_),
    do: raise(Error.new("invalid_redirect_uri", "redirect_uris must contain between 1 and 10 entries"))

  # Further grant types (Claude and ChatGPT list e.g. jwt-bearer) are no error: the response names the effective
  # values. The code flow must be among them, though.
  defp validate_grant_types!(nil), do: :ok

  defp validate_grant_types!(types) when is_list(types) do
    cond do
      not Enum.all?(types, &is_binary/1) ->
        raise Error.new("invalid_client_metadata", "grant_types must be a list of strings")

      "authorization_code" not in types ->
        raise Error.new("invalid_client_metadata", "grant type authorization_code is required")

      true ->
        :ok
    end
  end

  defp validate_grant_types!(_),
    do: raise(Error.new("invalid_client_metadata", "grant_types must be a list of strings"))

  defp validate_response_types!(nil), do: :ok
  defp validate_response_types!(types) when is_list(types) and types != [], do: check_codes(types)

  defp validate_response_types!(_),
    do: raise(Error.new("invalid_client_metadata", "only response type code is supported"))

  defp check_codes(types) do
    if Enum.all?(types, &(&1 == "code")),
      do: :ok,
      else: raise(Error.new("invalid_client_metadata", "only response type code is supported"))
  end

  # ------------------------------------------------------------------------------------------- lookup

  @doc """
  Finds a client (`%{id, client_id, source, client_name, redirect_uris}` or nil). `fetch: true` only at the
  authorization endpoint: the token endpoint never fetches a document (a client unknown there is invalid).
  """
  def resolve(client_id, opts \\ [])

  def resolve(client_id, opts) when is_binary(client_id) and byte_size(client_id) in 1..512 do
    case Config.app_redirect_uri(client_id) do
      nil -> resolve_registered(client_id, opts)
      redirect_uri -> ensure_app_client(client_id, redirect_uri)
    end
  end

  def resolve(_, _), do: nil

  @doc "True for a client of the MetriOwl apps (`source` \"app\")."
  def app_client?(%{source: "app"}), do: true
  def app_client?(_), do: false

  # The row of a fixed app client (codes and grants refer to it); the configured address always wins.
  defp ensure_app_client(client_id, redirect_uri) do
    %{rows: [row]} =
      Repo.query!(
        """
        INSERT INTO oauth_clients (client_id, source, client_name, redirect_uris)
        VALUES ($1, 'app', $2, $3)
        ON CONFLICT (client_id) DO UPDATE
          SET source = 'app', client_name = EXCLUDED.client_name, redirect_uris = EXCLUDED.redirect_uris,
              updated_at = #{@now}
        RETURNING #{@columns}
        """,
        [client_id, app_name(client_id), [redirect_uri]]
      )

    to_client(row)
  rescue
    _ -> find_by_client_id(client_id)
  end

  defp app_name("metriowl-ios"), do: "MetriOwl für iOS"
  defp app_name("metriowl-android"), do: "MetriOwl für Android"
  defp app_name(client_id), do: "MetriOwl (#{client_id})"

  defp resolve_registered(client_id, opts) do
    existing = find_by_client_id(client_id)

    cond do
      existing && existing.source == "dcr" -> existing
      not metadata_url?(client_id) -> nil
      existing && (existing.fresh or not Keyword.get(opts, :fetch, false)) -> existing
      not Keyword.get(opts, :fetch, false) -> nil
      true -> fetch_metadata(client_id, existing, Keyword.get(opts, :ip))
    end
  end

  def find(id) when is_binary(id) do
    case Repo.query!(
           "SELECT #{@columns} FROM oauth_clients WHERE id = $1::text::uuid",
           [id]
         ) do
      %{rows: [row]} -> to_client(row)
      _ -> nil
    end
  rescue
    _ -> nil
  end

  defp find_by_client_id(client_id) do
    case Repo.query!(
           """
           SELECT #{@columns},
                  (metadata_fetched_at IS NOT NULL
                   AND metadata_fetched_at > #{@now} - make_interval(secs => $2)) AS fresh
             FROM oauth_clients WHERE client_id = $1
           """,
           [client_id, @metadata_cache_seconds]
         ) do
      %{rows: [row]} -> to_client(row)
      _ -> nil
    end
  end

  defp to_client([id, client_id, source, name, uris | rest]),
    do: %{
      id: id,
      client_id: client_id,
      source: source,
      client_name: name,
      redirect_uris: uris || [],
      fresh: rest == [true]
    }

  @doc "`client_id` in CIMD form: https address with a path on an allowed host, no query, fragment or user info."
  def metadata_url?(client_id) when is_binary(client_id) do
    with true <- String.starts_with?(client_id, "https://") and byte_size(client_id) <= 512,
         %URI{host: host, path: path, query: nil, fragment: nil, userinfo: nil, port: port}
         when is_binary(host) and path not in [nil, "", "/"] and port in [nil, 443] <- URI.parse(client_id) do
      String.downcase(host) in Config.get(:metadata_hosts)
    else
      _ -> false
    end
  end

  def metadata_url?(_), do: false

  # Outgoing fetches are budgeted per caller and in total: the authorization endpoint is public, and without a bound
  # this server could be used as a relay against the providers (who might then block it).
  defp fetch_metadata(client_id, existing, ip) do
    if budget?(ip) do
      case fetch_document(client_id) do
        {:ok, document} -> store_metadata(client_id, document, existing)
        {:error, reason} -> log_and_fallback("not available (#{reason})", existing)
      end
    else
      log_and_fallback("fetch budget exhausted", existing)
    end
  end

  defp log_and_fallback(reason, existing) do
    Logger.warning("[oauth] client metadata #{reason}")
    # A cached document stays usable while a fetch fails.
    existing
  end

  defp budget?(ip) do
    per_ip = MetriOwl.MachineRateLimit.hit("oauth-cimd:ip:" <> ip_key(ip), 60_000, 5)
    total = if match?({:allow, _}, per_ip), do: MetriOwl.MachineRateLimit.hit("oauth-cimd:all", 60_000, 60)
    match?({:allow, _}, per_ip) and match?({:allow, _}, total)
  end

  defp fetch_document(url) do
    case MetriOwl.ExternalHTTP.vendor_request(:get, url,
           headers: [{"accept", "application/json"}],
           max_body: @metadata_max_bytes,
           timeout: 5_000,
           label: "Client metadata"
         ) do
      {:ok, %{status: 200, body: body}} when is_binary(body) ->
        case Jason.decode(body) do
          {:ok, %{} = document} -> {:ok, document}
          _ -> {:error, "no JSON object"}
        end

      {:ok, %{status: status}} ->
        {:error, "status #{status}"}

      {:error, _} ->
        {:error, "request failed"}
    end
  end

  defp store_metadata(client_id, document, existing) do
    # The document must name itself with exactly this address (no substitution).
    if document["client_id"] != client_id do
      log_and_reject("client_id does not match its address")
    else
      listed = if is_list(document["redirect_uris"]), do: Enum.take(document["redirect_uris"], 50), else: []

      # Unusable entries are skipped instead of discarding the whole document: when a provider adds an address, the
      # existing one keeps working. Which address a sign-in really uses is checked at the authorization endpoint.
      uris = listed |> Enum.filter(&allowed_redirect_uri?/1) |> Enum.uniq() |> Enum.take(@max_redirect_uris)

      for uri <- listed, uri not in uris, do: Logger.warning("[oauth] client metadata: skipped #{loggable(uri)}")

      if uris == [] do
        log_and_reject("no allowed redirect address")
      else
        if is_nil(existing), do: evict_unused("cimd", Config.get(:max_unused_metadata_clients), nil)

        %{rows: [row]} =
          Repo.query!(
            """
            INSERT INTO oauth_clients (client_id, source, client_name, redirect_uris, metadata_fetched_at)
            VALUES ($1, 'cimd', $2, $3, #{@now})
            ON CONFLICT (client_id) DO UPDATE
              SET client_name = EXCLUDED.client_name, redirect_uris = EXCLUDED.redirect_uris,
                  metadata_fetched_at = #{@now}, updated_at = #{@now}
            RETURNING #{@columns}
            """,
            [client_id, clean_name(document["client_name"]), uris]
          )

        to_client(row)
      end
    end
  end

  defp log_and_reject(reason) do
    Logger.warning("[oauth] client metadata rejected: #{reason}")
    nil
  end

  @doc "Marks a client as used (kept long by the clean-up, apps reuse their client_id when reconnecting)."
  def touch(id), do: Repo.query!("UPDATE oauth_clients SET last_used_at = #{@now} WHERE id = $1::text::uuid", [id])

  # Keeps the number of never-connected clients below the bound by deleting the oldest ones, except those with a
  # running sign-in. With `ip`, only clients of that address.
  defp evict_unused(source, limit, ip) do
    Repo.query!(
      """
      DELETE FROM oauth_clients WHERE id IN (
        SELECT c.id FROM oauth_clients c
         WHERE c.source = $1 AND c.last_used_at IS NULL
           AND ($3::text IS NULL OR c.created_ip = $3)
           AND NOT EXISTS (SELECT 1 FROM oauth_grants g WHERE g.client_id = c.id)
           AND NOT EXISTS (SELECT 1 FROM oauth_authorization_requests r
                            WHERE r.client_id = c.id AND r.consumed_at IS NULL AND r.expires_at > #{@now})
         ORDER BY c.created_at DESC
         OFFSET $2
      )
      """,
      [source, max(limit - 1, 0), ip]
    )
  end

  @doc "Deletes clients that never connected after `unused_days`, and connected ones unused for `used_days`."
  def purge(unused_days \\ 7, used_days \\ 400) do
    %{num_rows: n} =
      Repo.query!(
        """
        DELETE FROM oauth_clients c
         WHERE c.created_at < #{@now} - make_interval(days => $1)
           AND (c.last_used_at IS NULL OR c.last_used_at < #{@now} - make_interval(days => $2))
           AND NOT EXISTS (SELECT 1 FROM oauth_grants g WHERE g.client_id = c.id)
           AND NOT EXISTS (SELECT 1 FROM oauth_authorization_requests r
                            WHERE r.client_id = c.id AND r.expires_at > #{@now})
        """,
        [unused_days, used_days]
      )

    n
  end

  # Control and format characters are removed: the name is shown on the consent page as unverified text, and
  # direction marks could otherwise turn the surrounding sentence, invisible characters fake a known name.
  defp clean_name(value) when is_binary(value) do
    value
    |> String.replace(
      ~r/[\x{0000}-\x{001f}\x{007f}-\x{009f}\x{00ad}\x{061c}\x{200b}-\x{200f}\x{2028}-\x{202e}\x{2060}-\x{206f}\x{feff}]/u,
      " "
    )
    |> String.replace(~r/\s+/u, " ")
    |> String.trim()
    |> String.slice(0, @max_client_name)
    |> case do
      "" -> nil
      name -> name
    end
  end

  defp clean_name(_), do: nil

  @doc "Counting key of an address for per-IP bounds: IPv6 per /56 (one customer network), IPv4 as is."
  def ip_key(ip) when is_binary(ip) do
    case :inet.parse_address(String.to_charlist(ip)) do
      {:ok, {a, b, c, d, _, _, _, _}} ->
        "#{Integer.to_string(a, 16)}:#{Integer.to_string(b, 16)}:" <>
          "#{Integer.to_string(c, 16)}:#{Integer.to_string(Bitwise.band(d, 0xFF00), 16)}::/56"

      _ ->
        String.slice(ip, 0, 128)
    end
  end

  def ip_key(_), do: "unknown"

  # Scheme, host and path only: the query can carry values of the client.
  defp loggable(uri) when is_binary(uri) do
    case URI.parse(uri) do
      %URI{scheme: s, host: h, path: p} when is_binary(h) -> String.slice("#{s}://#{h}#{p}", 0, 300)
      _ -> "invalid address"
    end
  end

  defp loggable(_), do: "invalid address"
end
