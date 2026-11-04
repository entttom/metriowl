defmodule ReviewRelay.Sales.Google.Client do
  @moduledoc """
  Cloud Storage client for the Google Play bulk reports (`pubsite_prod_rev_<developer id>`). Read only.

  ## Access

  The **same service account** as the review sync's Google Play connection (`google_play_connections`) is used, with
  the OAuth scope `https://www.googleapis.com/auth/devstorage.read_only`. In the Play Console the service account must
  be invited with the right to download bulk reports (and "View financial data" for `sales/` and `earnings/`); the
  bucket itself is owned by Google, there is no IAM to edit. Access tokens are cached per connection in
  `:persistent_term` for at most 50 minutes (bound to a fingerprint of the encrypted key, so replacing the key drops
  the cache); a `401` drops the token and the request is repeated once. **Tokens, keys and JWTs are never logged,
  returned or put into error reasons** (the reasons below carry no upstream text).

  ## Requests

  All traffic goes through `ReviewRelay.ExternalHTTP.vendor_request/3` to the single host `storage.googleapis.com`
  (https, port 443; the bucket name is validated and path-encoded, object names are path-encoded, redirects are not
  followed):

  * `list_objects/3` – `GET /storage/v1/b/{bucket}/o?prefix=…&fields=…&pageToken=…` (pages of up to 1000, at most
    `@max_pages` pages) → `[%{name, size, md5, generation, updated}]` with `md5` as lower case hex (the `md5Hash` of the
    object metadata is the cheap change detector; `nil` for composite objects) and `token` = `md5` or `"gen-<generation>"`.
  * `download/2` – `GET /storage/v1/b/{bucket}/o/{object}?alt=media` → raw bytes (max 64 MiB compressed) and their
    MD5.

  ## Results

  `{:ok, value}` or `{:error, reason}` with `:unauthorized` (401), `:forbidden` (403), `:bucket_missing` (404 on a
  listing), `:not_found` (404 on an object), `{:bad_request, detail}` (400), `{:rate_limited, until}` (429 and the
  rate-limit style 403 `rateLimitExceeded`, `Retry-After` honoured, 30 s .. 2 h), `{:upstream, status | :transport}`
  (5xx, other statuses, network), `:bad_credentials`, `:too_large`, `:invalid_response`, `:unexpected_host`.
  """

  alias ReviewRelay.ExternalHTTP
  alias ReviewRelay.Reviews.{GooglePlay, GooglePlayConnection}

  @origin "https://storage.googleapis.com"
  @scope "https://www.googleapis.com/auth/devstorage.read_only"
  @timeout 60_000
  @max_object 64 * 1024 * 1024
  @max_json 4 * 1024 * 1024
  @max_pages 30
  @page_size 1000
  @token_ttl_seconds 50 * 60
  @default_retry_seconds 300
  # Cloud Storage dictates MD5 (`md5Hash` of the object metadata); it only detects a damaged or changed download
  # (no security use).
  @object_digest :md5

  @type ctx :: %{tenant_id: String.t(), connection: struct(), bucket: String.t()}
  @type object :: %{
          name: String.t(),
          size: non_neg_integer() | nil,
          md5: String.t() | nil,
          generation: String.t() | nil,
          updated: DateTime.t() | nil,
          token: String.t()
        }

  @doc "Request context for a connection and bucket."
  @spec ctx(String.t(), struct(), String.t()) :: ctx()
  def ctx(tenant_id, %GooglePlayConnection{} = connection, bucket),
    do: %{tenant_id: tenant_id, connection: connection, bucket: bucket}

  @doc "The OAuth scope used for Cloud Storage."
  @spec scope() :: String.t()
  def scope, do: @scope

  @doc "Normalises what an admin pastes (`gs://bucket/`, `gs://bucket/stats/…`, whitespace) to a bucket name or `nil`."
  @spec normalize_bucket(term()) :: String.t() | nil
  def normalize_bucket(value) when is_binary(value) do
    name =
      value
      |> String.trim()
      |> String.replace(~r{\Ags://}i, "")
      |> String.split("/", parts: 2)
      |> hd()
      |> String.downcase()

    if valid_bucket?(name), do: name, else: nil
  end

  def normalize_bucket(_), do: nil

  @doc "True for a syntactically valid Cloud Storage bucket name (3-63 characters, a-z 0-9 `_` `-` `.`)."
  @spec valid_bucket?(term()) :: boolean()
  def valid_bucket?(name) when is_binary(name), do: Regex.match?(~r/\A[a-z0-9][a-z0-9_.-]{1,61}[a-z0-9]\z/, name)
  def valid_bucket?(_), do: false

  # ------------------------------------------------------------------------------------------------ listing

  @doc """
  Lists the objects under `prefix`. Options: `:max_results` (page size, default 1000) and `:single_page` (only the
  first page, used by the permission probe).
  """
  @spec list_objects(ctx(), String.t(), keyword()) :: {:ok, [object()]} | {:error, term()}
  def list_objects(ctx, prefix, opts \\ []) do
    size = Keyword.get(opts, :max_results, @page_size)
    list_pages(ctx, prefix, size, opts[:single_page] == true, @max_pages, nil, [])
  end

  defp list_pages(ctx, prefix, size, single?, pages_left, page_token, acc) do
    query =
      [
        {"prefix", prefix},
        {"maxResults", Integer.to_string(size)},
        {"fields", "items(name,size,md5Hash,generation,updated),nextPageToken"}
      ] ++ if(page_token, do: [{"pageToken", page_token}], else: [])

    with {:ok, bucket} <- check_bucket(ctx.bucket),
         {:ok, json} <- get_json(ctx, "/storage/v1/b/#{bucket}/o?" <> URI.encode_query(query)) do
      acc = acc ++ (json |> Map.get("items", []) |> List.wrap() |> Enum.flat_map(&object/1))
      next = json["nextPageToken"]

      cond do
        not (is_binary(next) and next != "") -> {:ok, acc}
        single? -> {:ok, acc}
        pages_left <= 1 -> {:error, :too_large}
        true -> list_pages(ctx, prefix, size, single?, pages_left - 1, next, acc)
      end
    end
  end

  defp object(%{"name" => name} = item) when is_binary(name) do
    md5 = decode_md5(item["md5Hash"])
    generation = text(item["generation"])

    [
      %{
        name: name,
        size: int(item["size"]),
        md5: md5,
        generation: generation,
        updated: datetime(item["updated"]),
        token: md5 || "gen-" <> (generation || "unknown")
      }
    ]
  end

  defp object(_), do: []

  defp decode_md5(value) when is_binary(value) do
    case Base.decode64(value) do
      {:ok, <<_::binary-size(16)>> = raw} -> Base.encode16(raw, case: :lower)
      _ -> nil
    end
  end

  defp decode_md5(_), do: nil

  defp text(value) when is_binary(value) and value != "", do: value
  defp text(value) when is_integer(value), do: Integer.to_string(value)
  defp text(_), do: nil

  defp int(value) when is_integer(value) and value >= 0, do: value

  defp int(value) when is_binary(value) do
    case Integer.parse(value) do
      {n, ""} when n >= 0 -> n
      _ -> nil
    end
  end

  defp int(_), do: nil

  defp datetime(value) when is_binary(value) do
    case DateTime.from_iso8601(value) do
      {:ok, dt, _} -> dt
      _ -> nil
    end
  end

  defp datetime(_), do: nil

  # ------------------------------------------------------------------------------------------------ download

  @doc """
  Downloads one object. Returns `{:ok, %{raw: bytes, md5: hex}}`; when `expected_md5` is given and differs the result
  is `{:error, {:checksum_mismatch, "md5"}}` (the bytes are dropped).
  """
  @spec download(ctx(), String.t(), String.t() | nil) :: {:ok, %{raw: binary(), md5: String.t()}} | {:error, term()}
  def download(ctx, object_name, expected_md5 \\ nil) when is_binary(object_name) do
    with {:ok, bucket} <- check_bucket(ctx.bucket),
         :ok <- check_object(object_name),
         path = "/storage/v1/b/#{bucket}/o/#{encode_segment(object_name)}?alt=media",
         {:ok, %{body: body}} <- perform(ctx, path, "*/*", @max_object, true) do
      md5 = @object_digest |> :crypto.hash(body) |> Base.encode16(case: :lower)

      if is_nil(expected_md5) or expected_md5 == md5,
        do: {:ok, %{raw: body, md5: md5}},
        else: {:error, {:checksum_mismatch, "md5"}}
    end
  end

  # ------------------------------------------------------------------------------------------------ requests

  defp get_json(ctx, path) do
    with {:ok, %{body: body}} <- perform(ctx, path, "application/json", @max_json, true),
         {:ok, %{} = json} <- Jason.decode(body) do
      {:ok, json}
    else
      {:error, %Jason.DecodeError{}} -> {:error, :invalid_response}
      {:error, _} = error -> error
      _ -> {:error, :invalid_response}
    end
  end

  defp perform(ctx, path, accept, max_body, retry_auth?) do
    url = @origin <> path

    with :ok <- same_origin(url),
         {:ok, token} <- token(ctx) do
      opts = [
        headers: [{"authorization", "Bearer " <> token}, {"accept", accept}],
        timeout: @timeout,
        max_body: max_body,
        label: "Google Cloud Storage"
      ]

      case ExternalHTTP.vendor_request(:get, url, opts) do
        {:ok, %{status: 401}} when retry_auth? ->
          invalidate_token(ctx)
          perform(ctx, path, accept, max_body, false)

        {:ok, %{status: status, body: body}} when status in 200..299 ->
          {:ok, %{body: body}}

        {:ok, response} ->
          {:error, status_reason(response, path)}

        {:error, %ReviewRelay.UserError{} = error} ->
          if outbound_disabled?(error), do: {:error, :outbound_disabled}, else: {:error, {:upstream, :transport}}

        {:error, _} ->
          {:error, {:upstream, :transport}}
      end
    end
  end

  defp outbound_disabled?(error), do: error == ReviewRelay.DemoMode.outbound_error()

  defp status_reason(%{status: 401}, _path), do: :unauthorized

  defp status_reason(%{status: 403} = response, _path),
    do: if(rate_limit_403?(response), do: rate_limited(response), else: :forbidden)

  defp status_reason(%{status: 404}, path), do: if(object_path?(path), do: :not_found, else: :bucket_missing)
  defp status_reason(%{status: 400} = response, _path), do: {:bad_request, detail(response)}
  defp status_reason(%{status: 429} = response, _path), do: rate_limited(response)
  defp status_reason(%{status: status}, _path), do: {:upstream, status}

  defp object_path?(path), do: String.contains?(path, "/o/") and String.contains?(path, "alt=media")

  # Cloud Storage reports some quota errors as 403 with reason `rateLimitExceeded` / `userRateLimitExceeded`.
  defp rate_limit_403?(%{body: body}) when is_binary(body),
    do: String.contains?(body, "ateLimitExceeded") and byte_size(body) < 16_384

  defp rate_limit_403?(_), do: false

  defp rate_limited(response), do: {:rate_limited, retry_until(response)}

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

  # ------------------------------------------------------------------------------------------------ hosts and names

  defp same_origin(url) do
    case URI.parse(url) do
      %URI{scheme: "https", host: "storage.googleapis.com", port: 443, userinfo: nil} -> :ok
      _ -> {:error, :unexpected_host}
    end
  end

  defp check_bucket(bucket), do: if(valid_bucket?(bucket), do: {:ok, bucket}, else: {:error, :unexpected_host})

  defp check_object(name) do
    if name != "" and byte_size(name) <= 1024 and String.valid?(name) and not String.contains?(name, <<0>>),
      do: :ok,
      else: {:error, :unexpected_host}
  end

  # A path segment: everything but unreserved characters is percent-encoded (including "/").
  defp encode_segment(name), do: URI.encode(name, &URI.char_unreserved?/1)

  # ------------------------------------------------------------------------------------------------ token

  @doc "Drops the cached token of a connection (key changed, or Google answered 401)."
  @spec invalidate_token(ctx()) :: :ok
  def invalidate_token(%{tenant_id: tenant_id, connection: connection}) do
    :persistent_term.erase(token_key(tenant_id, connection.id))
    :ok
  end

  defp token(%{tenant_id: tenant_id, connection: connection}) do
    key = token_key(tenant_id, connection.id)
    fingerprint = fingerprint(connection)
    now = System.system_time(:second)

    case :persistent_term.get(key, nil) do
      {^fingerprint, token, expires_at} when expires_at > now -> {:ok, token}
      _ -> fetch_token(tenant_id, connection, key, fingerprint, now)
    end
  end

  defp fetch_token(tenant_id, connection, key, fingerprint, now) do
    with {:ok, json} <- decrypt(tenant_id, connection),
         {:ok, account} <- account(json),
         {:ok, assertion} <- assertion(account),
         {:ok, response} <- token_request(assertion) do
      lifetime = min(token_lifetime(response), @token_ttl_seconds)
      if lifetime > 120, do: :persistent_term.put(key, {fingerprint, response["access_token"], now + lifetime - 60})
      {:ok, response["access_token"]}
    end
  end

  defp decrypt(tenant_id, connection) do
    case ReviewRelay.Crypto.decrypt_secret_or_nil(tenant_id, connection.service_account_encrypted) do
      nil -> {:error, :bad_credentials}
      value -> {:ok, value}
    end
  end

  defp account(json) do
    case GooglePlay.validate_service_account(json) do
      {:ok, account} -> {:ok, account}
      {:error, _} -> {:error, :bad_credentials}
    end
  end

  defp assertion(account) do
    now = System.system_time(:second)

    claims = %{
      "scope" => @scope,
      "iss" => account.client_email,
      "aud" => GooglePlay.token_url(),
      "iat" => now,
      "exp" => now + 3600
    }

    jwk = JOSE.JWK.from_pem(account.private_key)
    {_, token} = jwk |> JOSE.JWT.sign(%{"alg" => "RS256", "typ" => "JWT"}, claims) |> JOSE.JWS.compact()
    {:ok, token}
  rescue
    _ -> {:error, :bad_credentials}
  end

  defp token_request(assertion) do
    opts = [
      form: [grant_type: "urn:ietf:params:oauth:grant-type:jwt-bearer", assertion: assertion],
      timeout: 20_000,
      max_body: 64 * 1024,
      label: "Google OAuth"
    ]

    case ExternalHTTP.vendor_request(:post, GooglePlay.token_url(), opts) do
      {:ok, %{status: status, body: body}} when status in 200..299 ->
        case Jason.decode(body) do
          {:ok, %{"access_token" => token} = json} when is_binary(token) and token != "" -> {:ok, json}
          _ -> {:error, :bad_credentials}
        end

      {:ok, %{status: 429} = response} ->
        {:error, rate_limited(response)}

      {:ok, %{status: status}} when status >= 500 ->
        {:error, {:upstream, status}}

      {:ok, _response} ->
        # invalid_grant, invalid_client ...: the key was revoked or is malformed; the upstream text is not kept.
        {:error, :bad_credentials}

      {:error, error} ->
        if outbound_disabled?(error), do: {:error, :outbound_disabled}, else: {:error, {:upstream, :transport}}
    end
  end

  defp token_lifetime(%{"expires_in" => n}) when is_integer(n) and n > 0, do: n
  defp token_lifetime(_), do: 3600

  defp token_key(tenant_id, connection_id), do: {__MODULE__, :token, tenant_id, connection_id}

  defp fingerprint(connection), do: :erlang.phash2({connection.service_account_encrypted, @scope})
end
