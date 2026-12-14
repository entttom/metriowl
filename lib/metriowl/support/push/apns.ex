defmodule MetriOwl.Support.Push.APNs do
  @moduledoc """
  Apple push of the area `support`: builds the notification of a reply or announcement and hands it to the
  foundation transport `MetriOwl.PushGateway.APNs` (HTTP/2 through `MetriOwl.ExternalHTTP.vendor_request/3`).

  * Credential: `%{key_id, team_id, bundle_id, private_key, tenant_id, app_id}` (`private_key` is the decrypted `.p8`).
    The provider token is cached per app (`MetriOwl.Support.Push.TokenCache`, key `{:apns, tenant_id, app_id}`) and
    signed again when Apple answers `ExpiredProviderToken` (both in the gateway).
  * Hosts: `api.push.apple.com` (token environment `production`) and `api.sandbox.push.apple.com` (`sandbox`).
  * `deliver/4` returns `:ok`, `:unregistered` (410, or 400 `BadDeviceToken` / `DeviceTokenNotForTopic`: remove the
    token), `:rejected` (the credential was refused: 403 `InvalidProviderToken`, `MissingProviderToken`, `Forbidden`,
    `BadCertificate` …), `{:retry, reason}` (429, 5xx: `:provider_busy`; no answer: `:transport`) or `:failed`
    (anything else, not worth repeating). The text of Apple's answer is never returned, logged or stored; the secret
    and the JWT never leave the gateway.
  * `check/2` verifies a credential without a device: a push to a made-up token is answered `BadDeviceToken` when the
    credential is accepted and `403` when it is not.
  """

  alias MetriOwl.PushGateway

  @fake_token String.duplicate("0", 64)

  @type notification :: %{title: String.t(), body: String.t(), data: map(), badge: non_neg_integer() | nil}
  @type result :: :ok | :unregistered | :rejected | {:retry, atom()} | :failed

  @doc "Sends a notification to a device token. `environment` is production or sandbox."
  @spec deliver(map(), String.t(), String.t(), notification()) :: result()
  def deliver(credential, token, environment, notification) do
    case PushGateway.APNs.deliver(gateway_credential(credential), token, environment, message(notification)) do
      :ok -> :ok
      {:error, :gone} -> :unregistered
      {:error, :rejected} -> :rejected
      {:error, :failed} -> :failed
      other -> retry(other)
    end
  end

  @doc """
  Checks the credential without a real device: `:ok` (Apple accepts the provider token), `:rejected` or
  `{:retry, reason}` (Apple unreachable).
  """
  @spec check(map(), String.t()) :: :ok | :rejected | {:retry, atom()}
  def check(credential, environment) do
    empty = %{title: "", body: "", data: %{}, badge: nil}

    case PushGateway.APNs.deliver(gateway_credential(credential), @fake_token, environment, message(empty)) do
      {:error, :rejected} -> :rejected
      {:error, reason} when reason in [:gone, :failed] -> :ok
      :ok -> :ok
      other -> retry(other)
    end
  end

  defp retry({:error, :unavailable, :transport}), do: {:retry, :transport}
  defp retry(_throttled_or_unavailable), do: {:retry, :provider_busy}

  defp gateway_credential(credential) do
    %{
      key_id: credential.key_id,
      team_id: credential.team_id,
      private_key: credential.private_key,
      bundle_id: credential.bundle_id,
      cache_key: {:apns, credential.tenant_id, credential.app_id}
    }
  end

  defp message(notification), do: %{payload: payload(notification), push_type: "alert", priority: 10}

  defp payload(%{title: title, body: body, data: data, badge: badge}) do
    aps = %{"alert" => %{"title" => title, "body" => body}, "sound" => "default"}
    aps = if is_integer(badge), do: Map.put(aps, "badge", badge), else: aps
    Map.merge(Map.new(data, fn {k, v} -> {to_string(k), v} end), %{"aps" => aps})
  end
end
