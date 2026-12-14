defmodule MetriOwl.PushRelay do
  @moduledoc """
  The push relay between self-hosted MetriOwl instances and the push services of Apple and Google (area
  `push_relay`, change `add-mobile-app-foundation`, design.md section 11). It runs as its own operating mode of the
  same image (`METRIOWL_ROLE=push_relay`, see `MetriOwl.Application`), without a database, and cannot read the
  content it passes on. Configuration: `MetriOwl.PushRelay.Config`.

  The HTTP endpoints (`MetriOwlWeb.PushRelayRouter`) only translate between HTTP and the two functions below, which
  are public so that tests of a normal instance can call the relay directly (set the configuration with
  `Application.put_env(:metriowl, MetriOwl.PushRelay, …)` and start `MetriOwl.PushRelay.RateLimit`, e.g. with
  `start_supervised!({MetriOwl.PushRelay.RateLimit, clean_period: 60_000})`).

  ## `issue_address(params, ip)`

  `POST /v1/addresses` with the JSON object `params` (string or atom keys):

  * `platform`: `ios` | `android`
  * `kind`: `alert` | `signal`
  * `token`: the device token (APNs: hex, FCM: registration token; `invalid_token` also when it is so long that
    the resulting `url` would exceed 2048 bytes, the longest push endpoint an instance stores)
  * `environment`: `production` | `sandbox` (APNs; default `production`, ignored for Android)
  * `app`: the app identifier, which must be on the relay's list (`METRIOWL_RELAY_APP_IDS`)
  * `senderKey`: the instance's sender key (P-256 public key, uncompressed, base64url, 65 bytes)

  Returns `{:ok, %{address: "v1.<kid>.<…>", url: "<public_url>/v1/push/<address>"}}` (HTTP 201) or
  `{:error, status, code}`: 400 with `invalid_request`, `invalid_platform`, `invalid_kind`, `invalid_token`,
  `invalid_environment`, `unknown_app` or `invalid_sender_key`; 429 `rate_limited` (per client address); 503
  `not_configured` (no address key or public URL). The instance stores `url` as the endpoint of the device's push
  subscription. `ip` is the client address (string or tuple) used for the limit.

  ## `accept(address, headers, body, ip)`

  `POST /v1/push/<address>`. `headers` are the request headers (`[{name, value}]`), `body` the raw body. The request
  is a Web Push request (RFC 8030/8291/8292): `Authorization: vapid t=<ES256 JWT>, k=<sender key>` (`aud` = the
  relay's origin, `exp` at most 24 hours ahead), `TTL` (required, seconds, capped at 28 days), `Urgency`
  (`high` | `normal` | `low`, default `normal`), `Topic` (optional, at most 64 characters of A-Z a-z 0-9 `-` `_`),
  and for `alert` addresses `Content-Encoding: aes128gcm` with a body of at most 3072 bytes; `signal` addresses take
  an empty body.

  Returns `{status, resp_headers, resp_body}`:

  | Status | Code (`{"error": code}`) | When |
  |---|---|---|
  | 201 | (empty body, `TTL` header) | accepted by Apple or Google |
  | 400 | `missing_content`, `content_not_allowed`, `invalid_encoding`, `invalid_ttl`, `invalid_urgency`, `invalid_topic` | malformed request |
  | 403 | `forbidden` | no valid signature of the bound sender key, wrong `aud`, expired |
  | 404 | `not_found` | unreadable address (changed, or its key was removed) |
  | 410 | `gone` | the provider no longer knows the device token |
  | 413 | `too_large` | body over 3072 bytes, or the provider message would exceed 4096 bytes |
  | 429 | `rate_limited` / `provider_throttled` | own limit per address or sender, or the provider throttles; with `Retry-After` |
  | 502 | `provider_error` | the provider answered with an error (5xx, refused credentials, anything unexpected) |
  | 503 | `provider_unreachable` / `not_configured` | no answer from the provider, or no credentials for the platform |

  Checks run in this order: limit per sender address, address, signature, limit per address, request, delivery.

  ## Logs

  One line per request with platform, kind, body size and result (`[push_relay] push platform=ios kind=alert
  bytes=812 status=201 result=ok`); the time comes from the logger. Never tokens, addresses, keys or content.
  """

  require Logger

  alias MetriOwl.PushRelay.{Address, Config, Forward, RateLimit, Vapid}

  @max_body 3072
  @max_url 2048
  @max_ttl 2_419_200
  @apns_token ~r/^[0-9A-Fa-f]{64,200}$/
  @fcm_token ~r/^[A-Za-z0-9_:\-.]{20,4096}$/
  @topic ~r/^[A-Za-z0-9_-]{1,64}$/

  @doc "Maximum body size of a push request in bytes."
  @spec max_body() :: pos_integer()
  def max_body, do: @max_body

  @doc "State for `GET /health`: running, and which platforms have credentials."
  @spec health() :: %{status: String.t(), platforms: %{ios: boolean(), android: boolean()}}
  def health, do: %{status: "ok", platforms: %{ios: Config.apns() != nil, android: Config.fcm() != nil}}

  # ------------------------------------------------------------------------------------------------ addresses

  @doc "Issues an address for a device (see the module documentation)."
  @spec issue_address(map(), String.t() | :inet.ip_address() | nil) ::
          {:ok, %{address: String.t(), url: String.t()}} | {:error, pos_integer(), String.t()}
  def issue_address(params, ip) do
    params = if is_map(params), do: Map.new(params, fn {k, v} -> {to_string(k), v} end), else: nil
    limits = Config.limits()

    result =
      with :ok <- configured(),
           :ok <- limit("issue:" <> ip_key(ip), limits[:issue_ip], limits[:window_ms]),
           {:ok, fields} <- address_fields(params),
           {:ok, address} <- Address.issue(fields, Config.address_keys()),
           {:ok, url} <- address_url(address) do
        {:ok, %{address: address, url: url}}
      else
        {:error, :no_key} -> {:error, 503, "not_configured"}
        {:limited, _ms} -> {:error, 429, "rate_limited"}
        {:error, _status, _code} = error -> error
      end

    platform = params && params["platform"]
    kind = params && params["kind"]
    status = if match?({:ok, _}, result), do: 201, else: elem(result, 1)
    code = if match?({:ok, _}, result), do: "ok", else: elem(result, 2)

    Logger.info(
      "[push_relay] address platform=#{label(platform, ~w(ios android))} kind=#{label(kind, ~w(alert signal))} " <>
        "status=#{status} result=#{code}"
    )

    result
  end

  defp configured do
    if Config.address_keys() != [] and Config.public_url() != nil,
      do: :ok,
      else: {:error, 503, "not_configured"}
  end

  # An instance stores the URL as a push endpoint of at most 2048 bytes. A device token too long for that gets no
  # address, instead of one that no instance (and beyond 4096 bytes not even this relay) accepts.
  defp address_url(address) do
    url = "#{Config.public_url()}/v1/push/#{address}"
    if byte_size(url) <= @max_url, do: {:ok, url}, else: {:error, 400, "invalid_token"}
  end

  defp address_fields(nil), do: {:error, 400, "invalid_request"}

  defp address_fields(params) do
    with {:ok, platform} <- one_of(params["platform"], ~w(ios android), "invalid_platform"),
         {:ok, kind} <- one_of(params["kind"], ~w(alert signal), "invalid_kind"),
         {:ok, token} <- device_token(platform, params["token"]),
         {:ok, environment} <- environment(platform, params["environment"]),
         {:ok, app} <- app(params["app"]),
         {:ok, sender_key} <- sender_key(params["senderKey"]) do
      {:ok, %{platform: platform, kind: kind, token: token, environment: environment, app: app, sender_key: sender_key}}
    end
  end

  defp one_of(value, allowed, code) do
    if is_binary(value) and value in allowed, do: {:ok, value}, else: {:error, 400, code}
  end

  defp device_token("ios", value) when is_binary(value) do
    value = String.trim(value)
    if Regex.match?(@apns_token, value), do: {:ok, String.downcase(value)}, else: {:error, 400, "invalid_token"}
  end

  defp device_token("android", value) when is_binary(value) do
    value = String.trim(value)
    if Regex.match?(@fcm_token, value), do: {:ok, value}, else: {:error, 400, "invalid_token"}
  end

  defp device_token(_platform, _value), do: {:error, 400, "invalid_token"}

  defp environment("android", _value), do: {:ok, "production"}
  defp environment("ios", nil), do: {:ok, "production"}
  defp environment("ios", value), do: one_of(value, ~w(production sandbox), "invalid_environment")

  defp app(value) do
    if is_binary(value) and value in Config.apps(), do: {:ok, value}, else: {:error, 400, "unknown_app"}
  end

  # A P-256 public key, uncompressed (65 bytes, 0x04 ‖ x ‖ y), on the curve; stored as unpadded base64url.
  defp sender_key(value) when is_binary(value) and byte_size(value) <= 128 do
    with {:ok, <<4, _::binary-64>> = point} <- Base.url_decode64(String.trim_trailing(value, "="), padding: false),
         true <- on_curve?(point) do
      {:ok, Base.url_encode64(point, padding: false)}
    else
      _ -> {:error, 400, "invalid_sender_key"}
    end
  end

  defp sender_key(_value), do: {:error, 400, "invalid_sender_key"}

  defp on_curve?(point) do
    {_public, private} = :crypto.generate_key(:ecdh, :prime256v1)
    is_binary(:crypto.compute_key(:ecdh, point, private, :prime256v1))
  rescue
    _ -> false
  end

  # ------------------------------------------------------------------------------------------------- push

  @doc "Accepts a push request for an address and passes it on (see the module documentation)."
  @spec accept(String.t(), [{String.t(), String.t()}], binary(), String.t() | :inet.ip_address() | nil) ::
          {pos_integer(), [{String.t(), String.t()}], binary()}
  def accept(address, headers, body, ip) do
    headers = Enum.map(headers || [], fn {name, value} -> {String.downcase(to_string(name)), to_string(value)} end)
    body = body || ""
    limits = Config.limits()

    {fields, outcome} =
      with :ok <- limit("ip:" <> ip_key(ip), limits[:ip], limits[:window_ms]),
           {:ok, fields} <- read_address(address),
           :ok <- verify(header(headers, "authorization"), fields),
           :ok <- limit("address:" <> digest(address), limits[:address], limits[:window_ms]),
           {:ok, request} <- request(fields, headers, body) do
        {fields, {Forward.deliver(fields, request), request}}
      else
        {:fields, fields, error} -> {fields, error}
        error -> {nil, error}
      end

    {status, resp_headers, code} = respond(outcome)

    log_push(fields, byte_size(body), status, code)

    resp_body = if status == 201, do: "", else: Jason.encode!(%{error: code})
    {status, resp_headers, resp_body}
  end

  defp read_address(address) do
    case is_binary(address) && Address.read(address, Config.address_keys()) do
      {:ok, fields} -> {:ok, fields}
      _ -> :not_found
    end
  end

  defp verify(authorization, fields) do
    case Vapid.verify(authorization, fields.sender_key, Config.audience()) do
      :ok -> :ok
      {:error, :forbidden} -> {:fields, fields, :forbidden}
    end
  end

  defp request(fields, headers, body) do
    with :ok <- body_fits(fields.kind, body, headers),
         {:ok, ttl} <- ttl(header(headers, "ttl")),
         {:ok, urgency} <- urgency(header(headers, "urgency")),
         {:ok, topic} <- topic(header(headers, "topic")) do
      {:ok, %{kind: fields.kind, body: body, urgency: urgency, topic: topic, ttl: ttl}}
    else
      error -> {:fields, fields, error}
    end
  end

  defp body_fits(_kind, body, _headers) when byte_size(body) > @max_body, do: :too_large
  defp body_fits("signal", "", _headers), do: :ok
  defp body_fits("signal", _body, _headers), do: {:bad, "content_not_allowed"}
  defp body_fits("alert", "", _headers), do: {:bad, "missing_content"}

  defp body_fits("alert", _body, headers) do
    if String.downcase(String.trim(header(headers, "content-encoding") || "")) == "aes128gcm",
      do: :ok,
      else: {:bad, "invalid_encoding"}
  end

  defp ttl(nil), do: {:bad, "invalid_ttl"}

  defp ttl(value) do
    case Integer.parse(String.trim(value)) do
      {seconds, ""} when seconds >= 0 -> {:ok, min(seconds, @max_ttl)}
      _ -> {:bad, "invalid_ttl"}
    end
  end

  defp urgency(nil), do: {:ok, "normal"}

  defp urgency(value) do
    case String.downcase(String.trim(value)) do
      urgency when urgency in ["high", "normal", "low"] -> {:ok, urgency}
      "very-low" -> {:ok, "low"}
      _ -> {:bad, "invalid_urgency"}
    end
  end

  defp topic(nil), do: {:ok, nil}

  defp topic(value) do
    value = String.trim(value)
    if Regex.match?(@topic, value), do: {:ok, value}, else: {:bad, "invalid_topic"}
  end

  defp respond({:limited, ms}), do: {429, [{"retry-after", seconds(ms)}], "rate_limited"}
  defp respond(:not_found), do: {404, [], "not_found"}
  defp respond(:forbidden), do: {403, [], "forbidden"}
  defp respond(:too_large), do: {413, [], "too_large"}
  defp respond({:bad, code}), do: {400, [], code}
  defp respond({:ok, request}), do: {201, [{"ttl", Integer.to_string(request.ttl)}], "ok"}
  defp respond({{:error, :gone}, _request}), do: {410, [], "gone"}
  defp respond({{:error, :too_large}, _request}), do: {413, [], "too_large"}
  defp respond({{:error, :not_configured}, _request}), do: {503, [], "not_configured"}
  defp respond({{:error, :unavailable, :transport}, _request}), do: {503, [], "provider_unreachable"}
  defp respond({{:error, :throttled}, _request}), do: {429, [{"retry-after", "60"}], "provider_throttled"}

  defp respond({{:error, :throttled, seconds}, _request}),
    do: {429, [{"retry-after", Integer.to_string(seconds)}], "provider_throttled"}

  defp respond({{:error, :rejected}, _request}) do
    Logger.warning("[push_relay] the push service refused the relay's credentials")
    {502, [], "provider_error"}
  end

  defp respond({{:error, _unavailable_or_failed}, _request}), do: {502, [], "provider_error"}

  defp log_push(fields, size, status, code) do
    platform = if fields, do: fields.platform, else: "-"
    kind = if fields, do: fields.kind, else: "-"

    Logger.info("[push_relay] push platform=#{platform} kind=#{kind} bytes=#{size} status=#{status} result=#{code}")
  end

  # -------------------------------------------------------------------------------------------------- helpers

  defp limit(key, limit, window_ms) do
    case RateLimit.hit("push_relay:" <> key, window_ms, limit) do
      {:allow, _count} -> :ok
      {:deny, retry_after_ms} -> {:limited, retry_after_ms}
    end
  end

  defp seconds(ms), do: Integer.to_string(max(div(ms + 999, 1000), 1))

  defp header(headers, name) do
    case List.keyfind(headers, name, 0) do
      {_, value} -> value
      nil -> nil
    end
  end

  defp digest(value), do: :crypto.hash(:sha256, value) |> Base.encode16(case: :lower)

  defp ip_key(ip) when is_tuple(ip), do: ip |> :inet.ntoa() |> to_string()
  defp ip_key(ip) when is_binary(ip) and ip != "", do: ip
  defp ip_key(_ip), do: "unknown"

  defp label(value, allowed), do: if(value in allowed, do: value, else: "-")
end
