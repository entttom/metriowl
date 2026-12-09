defmodule MetriOwl.ExternalHTTP do
  @moduledoc """
  The only module that talks HTTP to the outside world (port of `src/lib/external-http.ts`).
  No other code calls Req, Finch or Mint directly.

  Two kinds of requests:

  * `request/3` – targets entered by users (webhooks, Web Push endpoints, support/issue/status integrations,
    feedback sources, OIDC discovery, WebDAV/S3 …). The URL is validated, the host is resolved, every resolved
    address must be public, and the connection is **pinned** to the validated address (Mint connects to the IP
    while TLS SNI and certificate verification use the hostname), so DNS rebinding cannot steer the request
    to an internal target. Redirects are followed manually (max. 3, same origin only, every hop re-validated
    and re-pinned). Time and size limits always apply.
    `mode: :external` (default) honours ALLOW_PRIVATE_INTEGRATION_URLS / ALLOW_INSECURE_INTEGRATION_URLS;
    `mode: :public` (Web Push) never allows overrides and always requires HTTPS.
  * `vendor_request/3` – fixed, trusted vendor hosts (Apple, Google, GitHub, Telegram, OpenAI). No pinning is
    needed, but every call is bounded (connect, receive and body size) and redirects are not followed.
    `http2: true` speaks HTTP/2 (the push services of Apple and Google need it); it is only allowed for the push
    hosts of `http2_hosts/0` (`api.push.apple.com`, `api.sandbox.push.apple.com`, `fcm.googleapis.com`,
    `oauth2.googleapis.com`) and changes nothing for other calls, which stay on HTTP/1.1.

  Both return `{:ok, %{status: integer, headers: [{name, value}], body: binary}}` or `{:error, %MetriOwl.UserError{}}`.
  In demo mode (`MetriOwl.DemoMode`) both refuse every request with a friendly error.

  Tests stub the network with `Req.Test.stub(MetriOwl.ExternalHTTP, fn conn -> … end)` (enabled by the
  `:external_http_plug` config) and DNS with the `:dns_resolver` config; validation still runs in tests.
  """

  import Bitwise
  alias MetriOwl.UserError

  @max_redirects 3
  @http2_hosts ~w(api.push.apple.com api.sandbox.push.apple.com fcm.googleapis.com oauth2.googleapis.com)
  @default_timeout_ms 15_000
  @default_max_body 5 * 1024 * 1024
  @dns_host ~r/^(?=.{1,253}$)(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$/i

  @type response :: %{status: non_neg_integer(), headers: [{String.t(), String.t()}], body: binary()}

  # ---------------------------------------------------------------------------------------------------------------
  # Address classification
  # ---------------------------------------------------------------------------------------------------------------

  @v4_reserved [
    {{0, 0, 0, 0}, 8},
    {{10, 0, 0, 0}, 8},
    {{100, 64, 0, 0}, 10},
    {{127, 0, 0, 0}, 8},
    {{169, 254, 0, 0}, 16},
    {{172, 16, 0, 0}, 12},
    {{192, 0, 0, 0}, 24},
    {{192, 0, 2, 0}, 24},
    # 6to4 relay anycast (security review finding 14)
    {{192, 88, 99, 0}, 24},
    {{192, 168, 0, 0}, 16},
    {{198, 18, 0, 0}, 15},
    {{198, 51, 100, 0}, 24},
    {{203, 0, 113, 0}, 24},
    {{224, 0, 0, 0}, 4},
    {{240, 0, 0, 0}, 4}
  ]

  # IPv6 prefixes outside the IPv4-mapped/compatible ranges (which are checked as IPv4).
  @v6_reserved [
    # ::ffff:0:0/96 IPv4-translated (security review finding 14)
    {{0, 0, 0, 0, 0xFFFF, 0, 0, 0}, 96},
    # 100::/64 discard-only (finding 14)
    {{0x0100, 0, 0, 0, 0, 0, 0, 0}, 64},
    # 2001::/23 IETF protocol assignments incl. Teredo 2001::/32, benchmarking and ORCHID (finding 14)
    {{0x2001, 0, 0, 0, 0, 0, 0, 0}, 23},
    {{0x2001, 0x0DB8, 0, 0, 0, 0, 0, 0}, 32},
    {{0x2002, 0, 0, 0, 0, 0, 0, 0}, 16},
    # 3fff::/20 documentation (RFC 9637)
    {{0x3FFF, 0, 0, 0, 0, 0, 0, 0}, 20},
    {{0x0064, 0xFF9B, 0, 0, 0, 0, 0, 0}, 32},
    {{0xFC00, 0, 0, 0, 0, 0, 0, 0}, 7},
    {{0xFE80, 0, 0, 0, 0, 0, 0, 0}, 10},
    {{0xFEC0, 0, 0, 0, 0, 0, 0, 0}, 10},
    {{0xFF00, 0, 0, 0, 0, 0, 0, 0}, 8}
  ]

  @doc "True for private, loopback, link-local, multicast, documentation and other reserved addresses."
  def private_or_reserved?(address) when is_binary(address) do
    case parse_ip(address) do
      {:ok, ip} -> private_or_reserved?(ip)
      :error -> false
    end
  end

  def private_or_reserved?({_, _, _, _} = ip) do
    value = v4_int(ip)
    Enum.any?(@v4_reserved, fn {base, bits} -> in_v4?(value, v4_int(base), bits) end)
  end

  def private_or_reserved?({w0, w1, w2, w3, w4, w5, w6, w7} = words) do
    all_zero = Tuple.to_list(words) |> Enum.all?(&(&1 == 0))
    loopback = [w0, w1, w2, w3, w4, w5, w6] |> Enum.all?(&(&1 == 0)) and w7 == 1
    mapped = [w0, w1, w2, w3, w4] |> Enum.all?(&(&1 == 0)) and w5 == 0xFFFF
    compatible = [w0, w1, w2, w3, w4, w5] |> Enum.all?(&(&1 == 0)) and not all_zero and not loopback

    cond do
      all_zero or loopback -> true
      mapped or compatible -> private_or_reserved?({w6 >>> 8, w6 &&& 255, w7 >>> 8, w7 &&& 255})
      true -> Enum.any?(@v6_reserved, fn {network, bits} -> in_v6?(v6_int(words), v6_int(network), bits) end)
    end
  end

  defp v4_int({a, b, c, d}), do: (a <<< 24) + (b <<< 16) + (c <<< 8) + d

  defp v6_int(words), do: words |> Tuple.to_list() |> Enum.reduce(0, &((&2 <<< 16) + &1))

  defp in_v6?(value, network, bits), do: value >>> (128 - bits) == network >>> (128 - bits)

  defp in_v4?(value, network, bits) do
    mask = if bits == 0, do: 0, else: 0xFFFFFFFF <<< (32 - bits) &&& 0xFFFFFFFF
    (value &&& mask) == (network &&& mask)
  end

  @doc "Strips brackets, zone id and trailing dot; lowercases."
  def bare_hostname(hostname) do
    hostname
    |> String.trim()
    |> String.replace(~r/^\[|\]$/, "")
    |> String.split("%")
    |> hd()
    |> String.downcase()
    |> String.replace(~r/\.$/, "")
  end

  defp parse_ip(value) do
    case :inet.parse_strict_address(String.to_charlist(bare_hostname(value))) do
      {:ok, ip} -> {:ok, ip}
      _ -> :error
    end
  end

  defp ip_literal?(host), do: match?({:ok, _}, parse_ip(host))

  @suspicious_suffixes ~w(.localhost .local .internal .home.arpa .svc .cluster.local)
  @suspicious_names ~w(localhost metadata.google.internal metadata instance-data)

  @doc "Hostnames that point to local or internal infrastructure (or IP literals in reserved ranges)."
  def suspicious_hostname?(hostname) do
    h = bare_hostname(hostname)

    cond do
      h == "" -> true
      ip_literal?(h) -> private_or_reserved?(h)
      h in @suspicious_names -> true
      Enum.any?(@suspicious_suffixes, &String.ends_with?(h, &1)) -> true
      not String.contains?(h, ".") -> true
      true -> false
    end
  end

  # ---------------------------------------------------------------------------------------------------------------
  # Validation
  # ---------------------------------------------------------------------------------------------------------------

  defp private_target_error(label),
    do:
      UserError.new(
        "#{label} zeigt auf ein privates oder reserviertes Ziel. Der Server-Betreiber kann dies nur bewusst mit ALLOW_PRIVATE_INTEGRATION_URLS=1 erlauben.",
        "#{label} points to a private or reserved target. The server operator can only allow this deliberately with ALLOW_PRIVATE_INTEGRATION_URLS=1."
      )

  defp private_address_error(label),
    do:
      UserError.new(
        "#{label} löst auf eine private oder reservierte IP-Adresse auf.",
        "#{label} resolves to a private or reserved IP address."
      )

  defp allow_private?, do: MetriOwl.Env.enabled?("ALLOW_PRIVATE_INTEGRATION_URLS")
  defp allow_insecure?, do: MetriOwl.Env.enabled?("ALLOW_INSECURE_INTEGRATION_URLS")

  @doc "Validates a bare network host (SMTP, …). Returns `{:ok, host}`."
  def validate_external_network_host(raw, label \\ "Network host") do
    host = bare_hostname(to_string(raw))

    cond do
      host == "" or byte_size(host) > 253 or Regex.match?(~r/[\s\/@\\]/, host) or
          (not ip_literal?(host) and not Regex.match?(@dns_host, host)) ->
        {:error, UserError.new("#{label} ist ungültig.", "#{label} is invalid.")}

      suspicious_hostname?(host) and not allow_private?() ->
        {:error, private_target_error(label)}

      true ->
        {:ok, host}
    end
  end

  @doc """
  Validates host and resolution and returns the address to connect to, so a client that would otherwise resolve
  again on connect (SMTP) cannot be steered elsewhere by DNS rebinding.
  """
  def resolve_external_network_target(raw, label \\ "Network host") do
    with {:ok, host} <- validate_external_network_host(raw, label),
         {:ok, [first | _] = addresses} <- resolve_hostname(host, label, true) do
      {:ok, %{host: host, address: first, addresses: addresses}}
    end
  end

  defp parse_http_url(raw, label) do
    uri = URI.parse(to_string(raw))

    cond do
      uri.scheme not in ["http", "https"] or is_nil(uri.host) or uri.host == "" ->
        if uri.scheme in ["http", "https"] or is_nil(uri.scheme) do
          {:error, UserError.new("#{label} ist keine gültige URL.", "#{label} is not a valid URL.")}
        else
          {:error, UserError.new("#{label} muss HTTP oder HTTPS verwenden.", "#{label} must use HTTP or HTTPS.")}
        end

      uri.userinfo not in [nil, ""] ->
        {:error,
         UserError.new(
           "#{label} darf keine Zugangsdaten in der URL enthalten.",
           "#{label} must not contain credentials in the URL."
         )}

      true ->
        {:ok, uri}
    end
  end

  @doc "Validates a user-entered integration URL (HTTPS unless ALLOW_INSECURE_INTEGRATION_URLS)."
  def validate_external_http_url(raw, label \\ "External URL") do
    with {:ok, uri} <- parse_http_url(raw, label) do
      cond do
        uri.scheme != "https" and not allow_insecure?() ->
          {:error,
           UserError.new(
             "#{label} muss HTTPS verwenden. HTTP kann nur der Server-Betreiber explizit mit ALLOW_INSECURE_INTEGRATION_URLS=1 erlauben.",
             "#{label} must use HTTPS. Only the server operator can explicitly allow HTTP with ALLOW_INSECURE_INTEGRATION_URLS=1."
           )}

        suspicious_hostname?(uri.host) and not allow_private?() ->
          {:error, private_target_error(label)}

        true ->
          {:ok, uri}
      end
    end
  end

  @doc "Validates a public HTTPS URL (Web Push). Never allows overrides."
  def validate_public_https_url(raw, label \\ "Public URL") do
    with {:ok, uri} <- parse_http_url(raw, label) do
      cond do
        uri.scheme != "https" ->
          {:error, UserError.new("#{label} muss HTTPS verwenden.", "#{label} must use HTTPS.")}

        suspicious_hostname?(uri.host) ->
          {:error,
           UserError.new(
             "#{label} muss auf ein öffentliches Internet-Ziel zeigen.",
             "#{label} must point to a public internet target."
           )}

        true ->
          {:ok, uri}
      end
    end
  end

  @doc "Validates the URL and its DNS resolution (save-time check of integration URLs)."
  def assert_external_http_target(url, label \\ "External URL") do
    with {:ok, uri} <- validate_external_http_url(url, label),
         {:ok, _} <- resolve_hostname(uri.host, label, true),
         do: {:ok, uri}
  end

  def assert_public_https_target(url, label \\ "Public URL") do
    with {:ok, uri} <- validate_public_https_url(url, label),
         {:ok, _} <- resolve_hostname(uri.host, label, false),
         do: {:ok, uri}
  end

  defp resolve_hostname(hostname, label, allow_private_override) do
    private_allowed = allow_private_override and allow_private?()
    host = bare_hostname(hostname)

    case parse_ip(host) do
      {:ok, ip} ->
        if not private_allowed and private_or_reserved?(ip),
          do: {:error, private_address_error(label)},
          else: {:ok, [ip]}

      :error ->
        case dns_resolver().resolve(host) do
          {:ok, []} ->
            {:error, UserError.new("#{label} konnte nicht aufgelöst werden.", "#{label} could not be resolved.")}

          {:ok, addresses} ->
            if not private_allowed and Enum.any?(addresses, &private_or_reserved?/1),
              do: {:error, private_address_error(label)},
              else: {:ok, addresses}

          {:error, _} ->
            {:error, UserError.new("#{label} konnte nicht aufgelöst werden.", "#{label} could not be resolved.")}
        end
    end
  end

  defp dns_resolver, do: Application.get_env(:metriowl, :dns_resolver, MetriOwl.ExternalHTTP.DNS)

  # ---------------------------------------------------------------------------------------------------------------
  # Requests
  # ---------------------------------------------------------------------------------------------------------------

  @doc """
  SSRF-safe request to a user-controlled URL. Options:

    * `:headers` – list of `{name, value}`
    * `:body` – iodata (already encoded)
    * `:json` – term encoded as JSON (sets content-type)
    * `:label` – used in error messages (default "External URL")
    * `:mode` – `:external` (default) or `:public`
    * `:max_body` – maximum response body in bytes (default 5 MiB, clamped 1 KiB–512 MiB)
    * `:timeout` – overall deadline in ms (default EXTERNAL_HTTP_TIMEOUT_MS or 15 s)
  """
  @spec request(atom() | String.t(), String.t(), keyword()) :: {:ok, response()} | {:error, UserError.t()}
  def request(method, url, opts \\ []) do
    if MetriOwl.DemoMode.outbound_allowed?(),
      do: start_request(method, url, opts),
      else: {:error, MetriOwl.DemoMode.outbound_error()}
  end

  defp start_request(method, url, opts) do
    label = Keyword.get(opts, :label, "External URL")
    mode = Keyword.get(opts, :mode, :external)
    {headers, body} = encode_body(opts)
    deadline = System.monotonic_time(:millisecond) + timeout_ms(opts)
    do_request(normalize_method(method), url, headers, body, opts, label, mode, deadline, 0)
  end

  defp do_request(method, url, headers, body, opts, label, mode, deadline, redirects) do
    validator = if mode == :public, do: &validate_public_https_url/2, else: &validate_external_http_url/2

    with {:ok, uri} <- validator.(url, label),
         {:ok, addresses} <- resolve_hostname(uri.host, label, mode != :public),
         {:ok, response} <- pinned_send(method, uri, addresses, headers, body, opts, label, deadline) do
      if response.status in [301, 302, 303, 307, 308] do
        follow_redirect(method, uri, response, headers, body, opts, label, mode, deadline, redirects)
      else
        {:ok, response}
      end
    end
  end

  defp follow_redirect(method, uri, response, headers, body, opts, label, mode, deadline, redirects) do
    location = header(response, "location")

    cond do
      is_nil(location) ->
        {:error,
         UserError.new("#{label} lieferte einen Redirect ohne Ziel.", "#{label} returned a redirect without a target.")}

      redirects >= @max_redirects ->
        {:error, UserError.new("#{label} hat zu viele Redirects geliefert.", "#{label} returned too many redirects.")}

      true ->
        next = URI.merge(uri, location)

        if origin(next) != origin(uri) do
          {:error,
           UserError.new(
             "#{label} versucht auf einen anderen Origin umzuleiten.",
             "#{label} tried to redirect to a different origin."
           )}
        else
          {method, body} = if response.status == 303, do: {"GET", nil}, else: {method, body}
          do_request(method, URI.to_string(next), headers, body, opts, label, mode, deadline, redirects + 1)
        end
    end
  end

  defp origin(%URI{scheme: scheme, host: host, port: port}), do: {scheme, String.downcase(host || ""), port}

  @doc """
  Bounded request to a fixed vendor API host (Apple, Google, GitHub, Telegram, OpenAI). Options: `:headers`,
  `:body`, `:json`, `:form` (urlencoded), `:form_multipart`, `:max_body` (default 16 MiB), `:timeout`, `:http2`
  (`true`: HTTP/2, only for the hosts of `http2_hosts/0`; default HTTP/1.1). Redirects are not followed.
  """
  @spec vendor_request(atom() | String.t(), String.t(), keyword()) :: {:ok, response()} | {:error, UserError.t()}
  def vendor_request(method, url, opts \\ []) do
    cond do
      not MetriOwl.DemoMode.outbound_allowed?() ->
        {:error, MetriOwl.DemoMode.outbound_error()}

      Keyword.get(opts, :http2, false) == true and not http2_host?(url) ->
        label = Keyword.get(opts, :label, "Upstream")

        {:error,
         UserError.new(
           "#{label}: HTTP/2 ist für diesen Host nicht erlaubt.",
           "#{label}: HTTP/2 is not allowed for this host."
         )}

      true ->
        do_vendor_request(method, url, opts)
    end
  end

  @doc "The hosts `vendor_request/3` may speak HTTP/2 to (push services of Apple and Google)."
  @spec http2_hosts() :: [String.t()]
  def http2_hosts, do: @http2_hosts

  defp http2_host?(url) do
    case URI.parse(url) do
      %URI{scheme: "https", host: host} when is_binary(host) -> String.downcase(host) in @http2_hosts
      _ -> false
    end
  end

  defp do_vendor_request(method, url, opts) do
    max = max_body(opts, 16 * 1024 * 1024)
    run_req(vendor_req_options(method, url, opts), Keyword.get(opts, :label, "Upstream"), max)
  end

  @doc false
  # The options handed to `Req.request/1` (public so a test can check the protocol without a network).
  def vendor_req_options(method, url, opts) do
    max = max_body(opts, 16 * 1024 * 1024)
    timeout = timeout_ms(opts)
    connect = [timeout: min(timeout, 10_000)]
    connect = if Keyword.get(opts, :http2, false) == true, do: [{:protocols, [:http2]} | connect], else: connect

    [
      method: normalize_method(method) |> String.downcase() |> String.to_existing_atom(),
      url: url,
      headers: Keyword.get(opts, :headers, []),
      retry: false,
      redirect: false,
      decode_body: false,
      compressed: false,
      receive_timeout: timeout,
      connect_options: connect,
      into: limited_collector(max)
    ]
    |> put_body(opts)
    |> maybe_plug()
  end

  defp put_body(req_opts, opts) do
    cond do
      Keyword.has_key?(opts, :json) -> Keyword.put(req_opts, :json, opts[:json])
      Keyword.has_key?(opts, :form) -> Keyword.put(req_opts, :form, opts[:form])
      Keyword.has_key?(opts, :form_multipart) -> Keyword.put(req_opts, :form_multipart, opts[:form_multipart])
      Keyword.has_key?(opts, :body) -> Keyword.put(req_opts, :body, opts[:body])
      true -> req_opts
    end
  end

  defp maybe_plug(req_opts) do
    case Application.get_env(:metriowl, :external_http_plug) do
      nil -> req_opts
      plug -> Keyword.put(req_opts, :plug, plug)
    end
  end

  defp limited_collector(max) do
    fn {:data, data}, {req, resp} ->
      size = byte_size(resp.body || "") + byte_size(data)

      if size > max do
        {:halt, {req, %{resp | body: :too_large}}}
      else
        {:cont, {req, %{resp | body: (resp.body || "") <> data}}}
      end
    end
  end

  defp run_req(req_opts, label, max) do
    case Req.request(req_opts) do
      {:ok, %Req.Response{body: :too_large}} ->
        {:error, too_large(label, max)}

      {:ok, %Req.Response{status: status, headers: headers, body: body}} ->
        {:ok, %{status: status, headers: flatten_headers(headers), body: body || ""}}

      {:error, exception} ->
        {:error, transport_error(label, exception)}
    end
  rescue
    exception -> {:error, transport_error(label, exception)}
  end

  defp flatten_headers(headers) when is_map(headers) do
    Enum.flat_map(headers, fn {k, values} -> Enum.map(List.wrap(values), &{String.downcase(k), &1}) end)
  end

  defp flatten_headers(headers) when is_list(headers),
    do: Enum.map(headers, fn {k, v} -> {String.downcase(k), v} end)

  # Pinned send: Mint connects to the validated IP; Host header, SNI and certificate verification use the hostname.
  defp pinned_send(method, uri, addresses, headers, body, opts, label, deadline) do
    if plug = Application.get_env(:metriowl, :external_http_plug) do
      [
        method: method |> String.downcase() |> String.to_existing_atom(),
        url: URI.to_string(uri),
        headers: headers,
        body: body,
        retry: false,
        redirect: false,
        decode_body: false,
        plug: plug,
        into: limited_collector(max_body(opts, @default_max_body))
      ]
      |> run_req(label, max_body(opts, @default_max_body))
    else
      mint_send(method, uri, addresses, headers, body, opts, label, deadline)
    end
  end

  defp mint_send(method, uri, [address | _], headers, body, opts, label, deadline) do
    scheme = if uri.scheme == "https", do: :https, else: :http
    host = bare_hostname(uri.host)
    remaining = max(deadline - System.monotonic_time(:millisecond), 1)

    transport_opts =
      if scheme == :https do
        [
          timeout: min(remaining, 10_000),
          verify: :verify_peer,
          cacerts: :public_key.cacerts_get(),
          server_name_indication: String.to_charlist(host),
          customize_hostname_check: [match_fun: :public_key.pkix_verify_hostname_match_fun(:https)]
        ]
      else
        [timeout: min(remaining, 10_000)]
      end

    path = (uri.path || "/") <> if(uri.query, do: "?" <> uri.query, else: "")
    host_header = if uri.port in [80, 443], do: host, else: "#{host}:#{uri.port}"
    headers = [{"host", host_header}, {"connection", "close"} | reject_host(headers)]

    case Mint.HTTP.connect(scheme, address, uri.port,
           hostname: host,
           mode: :passive,
           protocols: [:http1],
           transport_opts: transport_opts
         ) do
      {:ok, conn} ->
        result =
          case Mint.HTTP.request(conn, method, path, headers, body) do
            {:ok, conn, ref} ->
              receive_response(conn, ref, %{status: nil, headers: [], body: []}, 0, opts, label, deadline)

            {:error, conn, error} ->
              {:error, conn, transport_error(label, error)}
          end

        case result do
          {:ok, conn, response} ->
            Mint.HTTP.close(conn)
            {:ok, response}

          {:error, conn, error} ->
            Mint.HTTP.close(conn)
            {:error, error}
        end

      {:error, error} ->
        {:error, transport_error(label, error)}
    end
  end

  defp reject_host(headers), do: Enum.reject(headers, fn {k, _} -> String.downcase(to_string(k)) == "host" end)

  defp receive_response(conn, ref, acc, size, opts, label, deadline) do
    remaining = deadline - System.monotonic_time(:millisecond)
    max = max_body(opts, @default_max_body)

    if remaining <= 0 do
      {:error, conn, timeout_error(label)}
    else
      case Mint.HTTP.recv(conn, 0, remaining) do
        {:ok, conn, responses} ->
          case consume(responses, ref, acc, size, max) do
            {:done, acc} ->
              {:ok, conn,
               %{status: acc.status, headers: acc.headers, body: acc.body |> Enum.reverse() |> IO.iodata_to_binary()}}

            {:more, acc, size} ->
              receive_response(conn, ref, acc, size, opts, label, deadline)

            :too_large ->
              {:error, conn, too_large(label, max)}
          end

        {:error, conn, %Mint.TransportError{reason: :timeout}, _} ->
          {:error, conn, timeout_error(label)}

        {:error, conn, error, _} ->
          {:error, conn, transport_error(label, error)}
      end
    end
  end

  defp consume([], _ref, acc, size, _max), do: {:more, acc, size}

  defp consume([{:status, ref, status} | rest], ref, acc, size, max),
    do: consume(rest, ref, %{acc | status: status}, size, max)

  defp consume([{:headers, ref, headers} | rest], ref, acc, size, max) do
    headers = Enum.map(headers, fn {k, v} -> {String.downcase(k), v} end)
    declared = headers |> List.keyfind("content-length", 0) |> then(&(&1 && elem(&1, 1)))

    case declared && Integer.parse(declared) do
      {n, _} when n > max -> :too_large
      _ -> consume(rest, ref, %{acc | headers: acc.headers ++ headers}, size, max)
    end
  end

  defp consume([{:data, ref, data} | rest], ref, acc, size, max) do
    size = size + byte_size(data)
    if size > max, do: :too_large, else: consume(rest, ref, %{acc | body: [data | acc.body]}, size, max)
  end

  defp consume([{:done, ref} | _], ref, acc, _size, _max), do: {:done, acc}
  defp consume([_ | rest], ref, acc, size, max), do: consume(rest, ref, acc, size, max)

  # ---------------------------------------------------------------------------------------------------------------
  # Helpers
  # ---------------------------------------------------------------------------------------------------------------

  @doc "First value of a response header (case-insensitive)."
  def header(%{headers: headers}, name) do
    name = String.downcase(name)
    Enum.find_value(headers, fn {k, v} -> if String.downcase(k) == name, do: v end)
  end

  @doc "Decodes a JSON response body."
  def json(%{body: body}, label \\ "External response") do
    case Jason.decode(body) do
      {:ok, value} -> {:ok, value}
      _ -> {:error, UserError.new("#{label} enthält kein gültiges JSON.", "#{label} does not contain valid JSON.")}
    end
  end

  @doc "Collapses control characters/whitespace and truncates, so upstream text is safe to store and show."
  def sanitize_upstream_text(value, max \\ 300) do
    value
    |> to_string()
    |> String.replace(~r/[\x{0000}-\x{001f}\x{007f}-\x{009f}]+/u, " ")
    |> String.replace(~r/\s+/u, " ")
    |> String.trim()
    |> String.slice(0, max)
  end

  @doc """
  Short, sanitized error hint from an upstream error response: only structured message fields of a JSON body
  (OAuth error/error_description, Google/GitHub error.message, Telegram description), never the raw body.
  """
  def upstream_error_detail(%{body: body}) when is_binary(body) and byte_size(body) <= 16 * 1024 do
    case Jason.decode(body) do
      {:ok, %{} = json} ->
        error = json["error"]

        first =
          cond do
            is_binary(error) -> error
            is_map(error) and is_binary(error["status"]) -> error["status"]
            true -> nil
          end

        second =
          cond do
            is_binary(json["error_description"]) -> json["error_description"]
            is_map(error) and is_binary(error["message"]) -> error["message"]
            is_binary(json["message"]) -> json["message"]
            is_binary(json["description"]) -> json["description"]
            match?([%{"detail" => d} | _] when is_binary(d), json["errors"]) -> hd(json["errors"])["detail"]
            true -> nil
          end

        [first, second] |> Enum.reject(&is_nil/1) |> Enum.join(": ") |> sanitize_upstream_text()

      _ ->
        ""
    end
  end

  def upstream_error_detail(_), do: ""

  defp encode_body(opts) do
    headers = Keyword.get(opts, :headers, [])

    if Keyword.has_key?(opts, :json),
      do: {[{"content-type", "application/json"} | headers], Jason.encode_to_iodata!(opts[:json])},
      else: {headers, Keyword.get(opts, :body)}
  end

  defp normalize_method(method) when is_atom(method), do: method |> Atom.to_string() |> String.upcase()
  defp normalize_method(method) when is_binary(method), do: String.upcase(method)

  defp timeout_ms(opts) do
    case Keyword.get(opts, :timeout) do
      ms when is_integer(ms) ->
        ms

      _ ->
        case Integer.parse(System.get_env("EXTERNAL_HTTP_TIMEOUT_MS") || "") do
          {ms, ""} -> ms |> max(1000) |> min(120_000)
          _ -> @default_timeout_ms
        end
    end
  end

  defp max_body(opts, default) do
    opts |> Keyword.get(:max_body, default) |> max(1024) |> min(512 * 1024 * 1024)
  end

  defp too_large(label, max),
    do: UserError.new("#{label} ist größer als #{max} Bytes.", "#{label} is larger than #{max} bytes.")

  defp timeout_error(label),
    do: UserError.new("#{label} hat nicht rechtzeitig geantwortet.", "#{label} did not respond in time.")

  defp transport_error(label, error) do
    detail = sanitize_upstream_text(Exception.message(normalize_exception(error)), 160)

    UserError.new(
      "#{label} konnte nicht erreicht werden (#{detail}).",
      "#{label} could not be reached (#{detail})."
    )
  end

  defp normalize_exception(%{__exception__: true} = e), do: e
  defp normalize_exception(other), do: RuntimeError.exception(inspect(other))
end

defmodule MetriOwl.ExternalHTTP.DNS do
  @moduledoc "Default DNS resolver: all A and AAAA records."

  @callback resolve(String.t()) :: {:ok, [:inet.ip_address()]} | {:error, term()}

  def resolve(host) do
    charlist = String.to_charlist(host)

    v4 =
      case :inet.getaddrs(charlist, :inet) do
        {:ok, list} -> list
        _ -> []
      end

    v6 =
      case :inet.getaddrs(charlist, :inet6) do
        {:ok, list} -> list
        _ -> []
      end

    case v4 ++ v6 do
      [] -> {:error, :nxdomain}
      list -> {:ok, list}
    end
  end
end
