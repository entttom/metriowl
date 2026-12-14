defmodule MetriOwl.Support.Push.FCM do
  @moduledoc """
  Google push of the area `support`: builds the message of a reply or announcement and hands it to the foundation
  transport `MetriOwl.PushGateway.FCM` (FCM HTTP v1 over HTTP/2 through `MetriOwl.ExternalHTTP.vendor_request/3`).

  * Credential: `%{project_id, client_email, private_key, tenant_id, app_id}` (the service account; `private_key` is
    decrypted). The OAuth access token is cached per app (`MetriOwl.Support.Push.TokenCache`, key
    `{:fcm, tenant_id, app_id}`); a 401 drops it and the send is repeated once (both in the gateway).
  * `deliver/3` returns `:ok`, `:unregistered` (404 / `UNREGISTERED`: remove the token), `:rejected` (the service
    account was refused: the token request fails or the API answers 401/403), `{:retry, reason}` (429, 5xx:
    `:provider_busy`; no answer: `:transport`) or `:failed` (anything else, e.g. a malformed request; not worth
    repeating).
  * `check/1` verifies the service account: it fetches an access token and asks FCM to validate (not send) a message
    for a made-up token; a 400 answer means the credential is accepted.

  The text of Google's answers, the private key and the tokens are never returned, logged or stored.
  """

  alias MetriOwl.PushGateway

  @fake_token String.duplicate("x", 40)

  @type notification :: %{title: String.t(), body: String.t(), data: map(), badge: non_neg_integer() | nil}
  @type result :: :ok | :unregistered | :rejected | {:retry, atom()} | :failed

  @doc "Sends a notification to a registration token."
  @spec deliver(map(), String.t(), notification()) :: result()
  def deliver(credential, token, notification) do
    case PushGateway.FCM.deliver(gateway_credential(credential), token, message(notification)) do
      :ok -> :ok
      {:error, :gone} -> :unregistered
      {:error, :rejected} -> :rejected
      {:error, :failed} -> :failed
      other -> retry(other)
    end
  end

  @doc "Checks the service account: `:ok`, `:rejected` or `{:retry, reason}` (Google unreachable)."
  @spec check(map()) :: :ok | :rejected | {:retry, atom()}
  def check(credential) do
    empty = %{title: "", body: "", data: %{}, badge: nil}

    case PushGateway.FCM.validate(gateway_credential(credential), @fake_token, message(empty)) do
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
      project_id: credential.project_id,
      client_email: credential.client_email,
      private_key: credential.private_key,
      cache_key: {:fcm, credential.tenant_id, credential.app_id}
    }
  end

  defp message(%{title: title, body: body, data: data, badge: badge}) do
    data = Map.new(data, fn {k, v} -> {to_string(k), to_string(v)} end)
    data = if is_integer(badge), do: Map.put(data, "unread", Integer.to_string(badge)), else: data
    %{notification: %{title: title, body: body}, data: data, priority: :high}
  end
end
