defmodule MetriOwl.PushGateway.APNs do
  @moduledoc """
  Apple Push Notification service (token based, HTTP/2) through `MetriOwl.ExternalHTTP.vendor_request/3`.

  ## Credential

  `%{key_id, team_id, private_key, bundle_id}` plus an optional `cache_key`. `private_key` is the PEM text of the
  `.p8` key (EC P-256). The provider token is an ES256 JWT (`kid` = key id, `iss` = team id), cached for 50 minutes
  (`MetriOwl.PushGateway.TokenCache`, key `cache_key` or `{:apns, key_id, team_id}`; Apple wants a fresh one between
  20 and 60 minutes) and signed again once when Apple answers `ExpiredProviderToken`.

  ## Message

  A map the caller builds; the gateway adds nothing to the payload:

  * `payload` (required): the JSON body, including the `aps` object, which the caller builds freely (for example
    `alert` with `title`/`body` or `loc-key`, `mutable-content`, `interruption-level`, `sound`, `badge`,
    `content-changed`).
  * `push_type`: `"alert"` (default), `"background"` or `"widgets"` (`apns-push-type`). For `"widgets"` the topic is
    `<bundle_id>.push-type.widgets`, otherwise the bundle id.
  * `priority`: `10` (default), `5` or `1` (`apns-priority`).
  * `collapse_id`: `apns-collapse-id` (at most 64 bytes; longer values are not sent).
  * `expiration`: `apns-expiration`, a UNIX time in seconds (`0`: deliver once, do not store).

  ## Hosts and result

  `api.push.apple.com` for the token environment `production`, `api.sandbox.push.apple.com` for `sandbox`. The result
  is `t:MetriOwl.PushGateway.result/0`. The text of Apple's answer, the key and the JWT never leave this module.
  """

  alias MetriOwl.ExternalHTTP
  alias MetriOwl.PushGateway
  alias MetriOwl.PushGateway.TokenCache

  @ttl 3000
  @production "https://api.push.apple.com"
  @sandbox "https://api.sandbox.push.apple.com"
  @rejected ~w(InvalidProviderToken MissingProviderToken Forbidden BadCertificate BadCertificateEnvironment
               TopicDisallowed MissingTopic)
  @unregistered ~w(BadDeviceToken DeviceTokenNotForTopic Unregistered)
  @device_token ~r/^[0-9A-Fa-f]{16,400}$/

  @type credential :: %{
          required(:key_id) => String.t(),
          required(:team_id) => String.t(),
          required(:private_key) => String.t(),
          required(:bundle_id) => String.t(),
          optional(:cache_key) => term(),
          optional(atom()) => term()
        }

  @type message :: %{
          required(:payload) => map(),
          optional(:push_type) => String.t(),
          optional(:priority) => 1 | 5 | 10,
          optional(:collapse_id) => String.t() | nil,
          optional(:expiration) => non_neg_integer() | nil
        }

  @doc "Sends `message` to a device token. `environment` is `production` or `sandbox`."
  @spec deliver(credential(), String.t(), String.t(), message()) :: PushGateway.result()
  def deliver(credential, token, environment, message) do
    if is_binary(token) and Regex.match?(@device_token, token),
      do: deliver(credential, token, environment, message, 0),
      else: {:error, :gone}
  end

  defp deliver(credential, token, environment, message, attempt) do
    case provider_token(credential) do
      :error ->
        {:error, :rejected}

      {:ok, jwt} ->
        case post(credential, jwt, token, environment, message) do
          {:ok, %{status: 200}} ->
            :ok

          {:ok, %{status: 403} = response} when attempt == 0 ->
            if reason(response) == "ExpiredProviderToken" do
              TokenCache.drop(cache_key(credential))
              deliver(credential, token, environment, message, 1)
            else
              interpret(response)
            end

          {:ok, response} ->
            interpret(response)

          {:error, _} ->
            {:error, :unavailable, :transport}
        end
    end
  end

  defp interpret(%{status: status} = response) do
    reason = reason(response)

    cond do
      status == 410 or reason in @unregistered -> {:error, :gone}
      status in [401, 403] or reason in @rejected -> {:error, :rejected}
      status == 429 -> PushGateway.throttled(response[:headers])
      status >= 500 -> {:error, :unavailable}
      true -> {:error, :failed}
    end
  end

  @doc "The `apns-topic` of a message: `<bundle_id>.push-type.widgets` for widget pushes, else the bundle id."
  @spec topic(credential(), message()) :: String.t()
  def topic(credential, message) do
    case Map.get(message, :push_type, "alert") do
      "widgets" -> credential.bundle_id <> ".push-type.widgets"
      _ -> credential.bundle_id
    end
  end

  defp post(credential, jwt, token, environment, message) do
    host = if environment == "sandbox", do: @sandbox, else: @production

    ExternalHTTP.vendor_request(:post, "#{host}/3/device/#{token}",
      http2: true,
      json: Map.fetch!(message, :payload),
      label: "Apple push",
      timeout: 20_000,
      max_body: 64 * 1024,
      headers: headers(credential, jwt, message)
    )
  end

  defp headers(credential, jwt, message) do
    [
      {"authorization", "bearer " <> jwt},
      {"apns-topic", topic(credential, message)},
      {"apns-push-type", Map.get(message, :push_type) || "alert"},
      {"apns-priority", Integer.to_string(Map.get(message, :priority) || 10)}
    ]
    |> put_header("apns-collapse-id", collapse_id(Map.get(message, :collapse_id)))
    |> put_header("apns-expiration", expiration(Map.get(message, :expiration)))
  end

  defp collapse_id(value) when is_binary(value) and value != "" and byte_size(value) <= 64, do: value
  defp collapse_id(_), do: nil

  defp expiration(value) when is_integer(value) and value >= 0, do: Integer.to_string(value)
  defp expiration(_), do: nil

  defp put_header(headers, _name, nil), do: headers
  defp put_header(headers, name, value), do: headers ++ [{name, value}]

  defp reason(%{body: body}) when is_binary(body) and byte_size(body) <= 4096 do
    case Jason.decode(body) do
      {:ok, %{"reason" => reason}} when is_binary(reason) -> reason
      _ -> ""
    end
  end

  defp reason(_), do: ""

  defp cache_key(credential), do: Map.get(credential, :cache_key) || {:apns, credential.key_id, credential.team_id}

  defp provider_token(credential) do
    key = cache_key(credential)
    fingerprint = TokenCache.fingerprint([credential.key_id, credential.team_id, credential.private_key])

    case TokenCache.get(key, fingerprint) do
      nil -> sign(credential, key, fingerprint)
      token -> {:ok, token}
    end
  end

  defp sign(credential, key, fingerprint) do
    jwk = JOSE.JWK.from_pem(credential.private_key)

    {_, token} =
      jwk
      |> JOSE.JWT.sign(
        %{"alg" => "ES256", "kid" => credential.key_id, "typ" => "JWT"},
        %{"iss" => credential.team_id, "iat" => System.system_time(:second)}
      )
      |> JOSE.JWS.compact()

    {:ok, TokenCache.put(key, fingerprint, token, @ttl)}
  rescue
    _ -> :error
  end
end
