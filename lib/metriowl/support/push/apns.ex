defmodule MetriOwl.Support.Push.APNs do
  @moduledoc """
  Apple Push Notification service (token based, HTTP/2) through `MetriOwl.ExternalHTTP.vendor_request/3`.

  * Credential: `%{key_id, team_id, bundle_id, private_key, tenant_id, app_id}` (`private_key` is the decrypted `.p8`).
    The provider token is an ES256 JWT (`kid` = key id, `iss` = team id), cached for 50 minutes per app
    (`MetriOwl.Support.Push.TokenCache`; Apple wants a fresh one between 20 and 60 minutes) and signed again when
    Apple answers `ExpiredProviderToken`.
  * Hosts: `api.push.apple.com` (token environment `production`) and `api.sandbox.push.apple.com` (`sandbox`).
  * `deliver/4` returns `:ok`, `:unregistered` (410, or 400 `BadDeviceToken` / `DeviceTokenNotForTopic`: remove the
    token), `:rejected` (the credential was refused: 403 `InvalidProviderToken`, `MissingProviderToken`, `Forbidden`,
    `BadCertificate` …), `{:retry, reason}` (429, 5xx, transport) or `:failed` (anything else, not worth repeating).
    The text of Apple's answer is never returned, logged or stored; the secret and the JWT never leave this module.
  * `check/2` verifies a credential without a device: a push to a made-up token is answered `BadDeviceToken` when the
    credential is accepted and `403` when it is not.
  """

  alias MetriOwl.ExternalHTTP
  alias MetriOwl.Support.Push.TokenCache

  @ttl 3000
  @production "https://api.push.apple.com"
  @sandbox "https://api.sandbox.push.apple.com"
  @fake_token String.duplicate("0", 64)
  @rejected ~w(InvalidProviderToken MissingProviderToken Forbidden BadCertificate BadCertificateEnvironment
               TopicDisallowed MissingTopic InvalidProviderToken)
  @unregistered ~w(BadDeviceToken DeviceTokenNotForTopic Unregistered)

  @type notification :: %{title: String.t(), body: String.t(), data: map(), badge: non_neg_integer() | nil}
  @type result :: :ok | :unregistered | :rejected | {:retry, atom()} | :failed

  @doc "Sends a notification to a device token. `environment` is production or sandbox."
  @spec deliver(map(), String.t(), String.t(), notification()) :: result()
  def deliver(credential, token, environment, notification),
    do: deliver(credential, token, environment, notification, 0)

  defp deliver(credential, token, environment, notification, attempt) do
    case provider_token(credential) do
      :error ->
        :rejected

      {:ok, jwt} ->
        case post(credential, jwt, token, environment, payload(notification)) do
          {:ok, %{status: 200}} ->
            :ok

          {:ok, %{status: status} = response} ->
            reason = reason(response)

            cond do
              status == 403 and reason == "ExpiredProviderToken" and attempt == 0 ->
                TokenCache.drop(cache_key(credential))
                deliver(credential, token, environment, notification, 1)

              status == 410 or reason in @unregistered ->
                :unregistered

              status in [401, 403] or reason in @rejected or reason == "ExpiredProviderToken" ->
                :rejected

              status == 429 or status >= 500 ->
                {:retry, :provider_busy}

              true ->
                :failed
            end

          {:error, _} ->
            {:retry, :transport}
        end
    end
  end

  @doc """
  Checks the credential without a real device: `:ok` (Apple accepts the provider token), `:rejected` or
  `{:retry, reason}` (Apple unreachable).
  """
  @spec check(map(), String.t()) :: :ok | :rejected | {:retry, atom()}
  def check(credential, environment) do
    case provider_token(credential) do
      :error ->
        :rejected

      {:ok, jwt} ->
        case post(credential, jwt, @fake_token, environment, payload(%{title: "", body: "", data: %{}, badge: nil})) do
          {:ok, %{status: status} = response} ->
            reason = reason(response)

            cond do
              reason in @unregistered or status in [200, 410] -> :ok
              status in [401, 403] or reason in @rejected -> :rejected
              status == 429 or status >= 500 -> {:retry, :provider_busy}
              true -> :ok
            end

          {:error, _} ->
            {:retry, :transport}
        end
    end
  end

  defp post(credential, jwt, token, environment, payload) do
    host = if environment == "sandbox", do: @sandbox, else: @production

    ExternalHTTP.vendor_request(:post, "#{host}/3/device/#{token}",
      http2: true,
      json: payload,
      label: "Apple push",
      timeout: 20_000,
      max_body: 64 * 1024,
      headers: [
        {"authorization", "bearer " <> jwt},
        {"apns-topic", credential.bundle_id},
        {"apns-push-type", "alert"},
        {"apns-priority", "10"}
      ]
    )
  end

  defp payload(%{title: title, body: body, data: data, badge: badge}) do
    aps = %{"alert" => %{"title" => title, "body" => body}, "sound" => "default"}
    aps = if is_integer(badge), do: Map.put(aps, "badge", badge), else: aps
    Map.merge(Map.new(data, fn {k, v} -> {to_string(k), v} end), %{"aps" => aps})
  end

  defp reason(%{body: body}) when is_binary(body) and byte_size(body) <= 4096 do
    case Jason.decode(body) do
      {:ok, %{"reason" => reason}} when is_binary(reason) -> reason
      _ -> ""
    end
  end

  defp reason(_), do: ""

  defp cache_key(credential), do: {:apns, credential.tenant_id, credential.app_id}

  defp fingerprint(credential),
    do: TokenCache.fingerprint([credential.key_id, credential.team_id, credential.private_key])

  defp provider_token(credential) do
    key = cache_key(credential)
    fingerprint = fingerprint(credential)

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
