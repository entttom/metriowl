defmodule ReviewRelay.Sales.Apple.Client do
  @moduledoc """
  Raw App Store Connect client for the sales, subscription, finance and analytics reports. All traffic goes through
  `ReviewRelay.ExternalHTTP.vendor_request/3` (no direct Req/Finch); `Reviews.AppStore` is used only for
  `token/2` (ES256 JWT) and is not changed.

  ## Context

  `ctx/2` bundles `tenant_id` and the `AppStoreConnection`. Tokens are cached per connection in `:persistent_term`
  for 8 minutes (a JWT lives 10 minutes; a fresh one is signed before that) and bound to a fingerprint of the key
  material, so changing the key invalidates the cache. A 401 drops the cached token and the request is repeated once
  with a fresh one. **Tokens and keys are never logged, returned or put into error reasons.**

  ## Results

  * `{:ok, %{body: text, bytes: compressed_size}}` for reports (gzip is detected by its magic bytes and unpacked with
    a hard cap: 512 MiB decompressed, 128 MiB compressed), `{:ok, json}` for JSON endpoints.
  * `{:error, reason}`: `:unauthorized` (401), `:forbidden` (403), `:not_found` (404), `{:bad_request, detail}`
    (400), `{:conflict, detail}` (409), `{:rate_limited, until}` (429, from `Retry-After`, default 15 minutes, clamped
    to 30 s .. 2 h), `{:upstream, status | :transport}` (5xx, other statuses, network errors), `:bad_credentials`
    (key cannot be decrypted/used), `:too_large`, `:invalid_response`, `:unexpected_host`. `detail` is sanitised
    (`ExternalHTTP.upstream_error_detail/1`), raw upstream bodies never appear in reasons.

  ## Rate limit

  Apple sends `X-Rate-Limit: user-hour-lim:3500;user-hour-rem:500;`. After every response the numbers are available
  from `last_rate/0` (process dictionary of the calling process, so a sequential import loop can read them without
  every function returning a triple): `%{limit: 3500, remaining: 500}` or `nil`.
  """

  alias ReviewRelay.ExternalHTTP
  alias ReviewRelay.Reviews.{AppStore, AppStoreConnection}

  @origin "https://api.appstoreconnect.apple.com"
  @timeout 60_000
  @max_compressed 128 * 1024 * 1024
  @max_decompressed 512 * 1024 * 1024
  @max_json 8 * 1024 * 1024
  @token_ttl_seconds 480
  @default_retry_seconds 900
  # Apple dictates MD5 for the checksum of analytics segments; it only detects a damaged download (no security use).
  @segment_digest :md5

  @download_host_suffixes [".amazonaws.com", ".apple.com", ".mzstatic.com", ".cdn-apple.com", ".cloudfront.net"]

  @type ctx :: %{tenant_id: String.t(), connection: struct()}
  @type rate :: %{limit: integer() | nil, remaining: integer() | nil}

  @doc "Request context for a connection."
  @spec ctx(String.t(), struct()) :: ctx()
  def ctx(tenant_id, %AppStoreConnection{} = connection), do: %{tenant_id: tenant_id, connection: connection}

  @doc "Rate-limit numbers of the last response seen by this process."
  @spec last_rate() :: rate() | nil
  def last_rate, do: Process.get({__MODULE__, :rate})

  @doc "Forgets the rate-limit numbers (start of a new pass)."
  @spec reset_rate() :: :ok
  def reset_rate do
    Process.delete({__MODULE__, :rate})
    :ok
  end

  # ------------------------------------------------------------------------------------------------ reports

  @doc """
  Sales and Trends report. `params`: `:vendor_number`, `:report_type` (`"SALES"`, `"SUBSCRIPTION_EVENT"`,
  `"SUBSCRIPTION"`), `:report_date` (`Date`), optional `:version` (default per type), `:frequency` (`"DAILY"`),
  `:report_sub_type` (`"SUMMARY"`).
  """
  @spec sales_report(ctx(), keyword()) :: {:ok, %{body: String.t(), bytes: non_neg_integer()}} | {:error, term()}
  def sales_report(ctx, params) do
    type = Keyword.fetch!(params, :report_type)

    query = [
      {"filter[frequency]", Keyword.get(params, :frequency, "DAILY")},
      {"filter[reportType]", type},
      {"filter[reportSubType]", Keyword.get(params, :report_sub_type, "SUMMARY")},
      {"filter[vendorNumber]", Keyword.fetch!(params, :vendor_number)},
      {"filter[reportDate]", Date.to_iso8601(Keyword.fetch!(params, :report_date))},
      {"filter[version]", Keyword.get(params, :version, default_version(type))}
    ]

    report(ctx, "/v1/salesReports", query)
  end

  @doc "Default `filter[version]` of a report type (`SALES` `1_0`, subscription reports `1_3`)."
  @spec default_version(String.t()) :: String.t()
  def default_version("SALES"), do: "1_0"
  def default_version(_), do: "1_3"

  @doc "Finance report (`FINANCIAL`) of the Apple fiscal month (`YYYY-MM`) and region code (for example `ZZ`)."
  @spec finance_report(ctx(), String.t(), String.t(), String.t()) ::
          {:ok, %{body: String.t(), bytes: non_neg_integer()}} | {:error, term()}
  def finance_report(ctx, vendor_number, region_code, fiscal_month) do
    query = [
      {"filter[regionCode]", region_code},
      {"filter[reportDate]", fiscal_month},
      {"filter[reportType]", "FINANCIAL"},
      {"filter[vendorNumber]", vendor_number}
    ]

    report(ctx, "/v1/financeReports", query)
  end

  @doc "GET of a (gzip) TSV report endpoint; query as a list of `{key, value}`."
  @spec report(ctx(), String.t(), [{String.t(), String.t()}]) ::
          {:ok, %{body: String.t(), bytes: non_neg_integer()}} | {:error, term()}
  def report(ctx, path, query) do
    request(ctx, :get, path <> "?" <> URI.encode_query(query),
      accept: "application/a-gzip, application/json",
      as: :report
    )
  end

  @doc "GET of a JSON endpoint (path or same-origin URL, query list optional)."
  @spec get_json(ctx(), String.t(), [{String.t(), String.t()}]) :: {:ok, map()} | {:error, term()}
  def get_json(ctx, path_or_url, query \\ []) do
    target = if query == [], do: path_or_url, else: path_or_url <> "?" <> URI.encode_query(query)
    request(ctx, :get, target, accept: "application/json", as: :json)
  end

  @doc "POST of a JSON body (analytics report requests)."
  @spec post_json(ctx(), String.t(), map()) :: {:ok, map()} | {:error, term()}
  def post_json(ctx, path, body), do: request(ctx, :post, path, accept: "application/json", json: body, as: :json)

  @doc """
  Downloads a pre-signed analytics segment. The signed URL (valid for 5 minutes) is requested **without** the bearer
  token, only over `https` to an Apple/AWS/CDN host and without following redirects. Returns the raw (gzip) bytes so
  the caller can verify Apple's MD5 checksum before unpacking with `gunzip/1`.
  """
  @spec download(String.t()) :: {:ok, %{raw: binary()}} | {:error, term()}
  def download(url) when is_binary(url) do
    with :ok <- check_download_host(url) do
      opts = [
        headers: [{"accept", "*/*"}],
        timeout: @timeout,
        max_body: @max_compressed,
        label: "App Store Connect download"
      ]

      case ExternalHTTP.vendor_request(:get, url, opts) do
        {:ok, %{status: status, body: body}} when status in 200..299 -> {:ok, %{raw: body}}
        {:ok, %{status: status}} -> {:error, status_reason(status, nil)}
        {:error, _} -> {:error, {:upstream, :transport}}
      end
    end
  end

  @doc "Unpacks gzip data (or returns plain data) with the decompressed-size cap; `{:error, :too_large | :invalid_response}`."
  @spec gunzip(binary(), pos_integer()) :: {:ok, binary()} | {:error, :too_large | :invalid_response}
  def gunzip(data, max \\ @max_decompressed)

  def gunzip(<<0x1F, 0x8B, _::binary>> = data, max) do
    z = :zlib.open()

    try do
      :ok = :zlib.inflateInit(z, 31)
      inflate(z, :zlib.safeInflate(z, data), 0, max, [])
    rescue
      _ -> {:error, :invalid_response}
    catch
      _, _ -> {:error, :invalid_response}
    after
      :zlib.close(z)
    end
  end

  def gunzip(data, max) when is_binary(data) do
    if byte_size(data) > max, do: {:error, :too_large}, else: {:ok, data}
  end

  defp inflate(z, {state, output}, size, max, acc) do
    size = size + IO.iodata_length(output)
    acc = [output | acc]

    cond do
      size > max -> {:error, :too_large}
      state == :finished -> {:ok, acc |> Enum.reverse() |> IO.iodata_to_binary()}
      true -> inflate(z, :zlib.safeInflate(z, []), size, max, acc)
    end
  end

  @doc "MD5 (hex, lower case) of data, as Apple reports it for analytics segments."
  @spec md5(binary()) :: String.t()
  def md5(data), do: @segment_digest |> :crypto.hash(data) |> Base.encode16(case: :lower)

  @doc "Drops the cached token of a connection (key changed, or Apple answered 401)."
  @spec invalidate_token(ctx()) :: :ok
  def invalidate_token(%{tenant_id: tenant_id, connection: connection}) do
    :persistent_term.erase(token_key(tenant_id, connection))
    :ok
  end

  # ------------------------------------------------------------------------------------------------ requests

  defp request(ctx, method, path_or_url, opts) do
    url = if String.starts_with?(path_or_url, "http"), do: path_or_url, else: @origin <> path_or_url

    with :ok <- same_origin(url) do
      perform(ctx, method, url, opts, true)
    end
  end

  defp perform(ctx, method, url, opts, retry_auth?) do
    with {:ok, token} <- token(ctx) do
      http_opts =
        [
          headers: [{"authorization", "Bearer " <> token}, {"accept", opts[:accept]}],
          timeout: @timeout,
          max_body: @max_compressed,
          label: "App Store Connect"
        ] ++ if(opts[:json], do: [json: opts[:json]], else: [])

      case ExternalHTTP.vendor_request(method, url, http_opts) do
        {:ok, %{status: 401}} when retry_auth? ->
          invalidate_token(ctx)
          perform(ctx, method, url, opts, false)

        {:ok, response} ->
          track_rate(response.headers)
          handle(response, opts[:as])

        {:error, _error} ->
          {:error, {:upstream, :transport}}
      end
    end
  end

  defp handle(%{status: status, body: body}, :report) when status in 200..299 do
    with {:ok, text} <- gunzip(body) do
      {:ok, %{body: text, bytes: byte_size(body)}}
    end
  end

  defp handle(%{status: 204}, :json), do: {:ok, %{}}

  defp handle(%{status: status, body: body}, :json) when status in 200..299 do
    with true <- byte_size(body) <= @max_json,
         {:ok, %{} = json} <- Jason.decode(body) do
      {:ok, json}
    else
      false -> {:error, :too_large}
      _ -> {:error, :invalid_response}
    end
  end

  defp handle(%{status: status} = response, _as), do: {:error, status_reason(status, response)}

  defp status_reason(401, _), do: :unauthorized
  defp status_reason(403, _), do: :forbidden
  defp status_reason(404, _), do: :not_found
  defp status_reason(400, response), do: {:bad_request, detail(response)}
  defp status_reason(409, response), do: {:conflict, detail(response)}
  defp status_reason(429, response), do: {:rate_limited, retry_until(response)}
  defp status_reason(status, _), do: {:upstream, status}

  defp detail(nil), do: ""

  defp detail(response),
    do: response |> ExternalHTTP.upstream_error_detail() |> ExternalHTTP.sanitize_upstream_text(200)

  defp retry_until(%{headers: headers}) do
    seconds =
      case List.keyfind(headers, "retry-after", 0) do
        {_, value} -> parse_retry(value)
        nil -> @default_retry_seconds
      end

    DateTime.add(DateTime.utc_now(), seconds |> max(30) |> min(7200), :second)
  end

  defp retry_until(_), do: DateTime.add(DateTime.utc_now(), @default_retry_seconds, :second)

  defp parse_retry(value) when is_binary(value) do
    case Integer.parse(String.trim(value)) do
      {seconds, ""} -> seconds
      _ -> @default_retry_seconds
    end
  end

  defp track_rate(headers) do
    rate =
      case List.keyfind(headers, "x-rate-limit", 0) do
        {_, value} -> parse_rate(value)
        nil -> nil
      end

    if rate, do: Process.put({__MODULE__, :rate}, rate)
    :ok
  end

  @doc false
  @spec parse_rate(String.t()) :: rate() | nil
  def parse_rate(value) when is_binary(value) do
    pairs =
      value
      |> String.split(";", trim: true)
      |> Enum.flat_map(fn part ->
        case String.split(part, ":", parts: 2) do
          [key, number] -> [{String.trim(key), String.trim(number)}]
          _ -> []
        end
      end)
      |> Map.new()

    limit = to_int(pairs["user-hour-lim"])
    remaining = to_int(pairs["user-hour-rem"])
    if limit || remaining, do: %{limit: limit, remaining: remaining}, else: nil
  end

  defp to_int(nil), do: nil

  defp to_int(text) do
    case Integer.parse(text) do
      {int, ""} -> int
      _ -> nil
    end
  end

  # ------------------------------------------------------------------------------------------------ hosts

  defp same_origin(url) do
    case URI.parse(url) do
      %URI{scheme: "https", host: "api.appstoreconnect.apple.com", port: 443} -> :ok
      _ -> {:error, :unexpected_host}
    end
  end

  defp check_download_host(url) do
    case URI.parse(url) do
      %URI{scheme: "https", host: host, port: 443, userinfo: nil} when is_binary(host) ->
        host = String.downcase(host)
        if Enum.any?(@download_host_suffixes, &String.ends_with?(host, &1)), do: :ok, else: {:error, :unexpected_host}

      _ ->
        {:error, :unexpected_host}
    end
  end

  # ------------------------------------------------------------------------------------------------ token cache

  defp token(%{tenant_id: tenant_id, connection: connection}) do
    key = token_key(tenant_id, connection)
    fingerprint = fingerprint(connection)
    now = System.system_time(:second)

    case :persistent_term.get(key, nil) do
      {^fingerprint, token, expires_at} when expires_at > now ->
        {:ok, token}

      _ ->
        sign(tenant_id, connection, key, fingerprint, now)
    end
  end

  defp sign(tenant_id, connection, key, fingerprint, now) do
    case AppStore.token(tenant_id, connection) do
      {:ok, token} ->
        :persistent_term.put(key, {fingerprint, token, now + @token_ttl_seconds})
        {:ok, token}

      {:error, _message} ->
        {:error, :bad_credentials}
    end
  rescue
    _ -> {:error, :bad_credentials}
  end

  defp token_key(tenant_id, connection), do: {__MODULE__, :token, tenant_id, connection.id}

  defp fingerprint(connection) do
    :erlang.phash2({connection.key_id, connection.issuer_id, connection.key_type, connection.private_key_encrypted})
  end
end
