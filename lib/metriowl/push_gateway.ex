defmodule MetriOwl.PushGateway do
  @moduledoc """
  Transport to the push services of Apple (APNs) and Google (FCM), shared by the area `support` (push to the users of
  a customer's app, with the customer's credentials) and the push relay (`MetriOwl.PushRelay`, with the operator's
  credentials). Foundation module: it knows credentials, devices and finished messages, nothing about tenants,
  conversations or notifications.

  * `MetriOwl.PushGateway.APNs.deliver(credential, token, environment, message)`: token-based APNs over HTTP/2.
  * `MetriOwl.PushGateway.FCM.deliver(credential, token, message)`: FCM HTTP v1 over HTTP/2
    (`FCM.validate/3` asks FCM to validate a message without sending it).
  * Every request goes through `MetriOwl.ExternalHTTP.vendor_request/3`; tests stub it with
    `Req.Test.stub(MetriOwl.ExternalHTTP, …)`.
  * The short-lived provider tokens (APNs JWT, FCM OAuth access token) are cached in
    `MetriOwl.PushGateway.TokenCache`, bound to a fingerprint of the credential.

  ## Result

  Both `deliver` functions return the same result, never the text of the provider's answer:

  | Result | Meaning |
  |---|---|
  | `:ok` | accepted by the provider |
  | `{:error, :gone}` | the device token is no longer valid (APNs 410 / `BadDeviceToken` / `DeviceTokenNotForTopic`, FCM 404 / `UNREGISTERED`): remove it |
  | `{:error, :throttled}` | the provider limits the sender (429) |
  | `{:error, :unavailable}` | the provider answered with a server error (5xx) |
  | `{:error, :rejected}` | the credential was refused (APNs 401/403 or a rejected provider token, FCM 401/403 or a failed OAuth exchange) |
  | `{:error, :failed}` | any other answer (e.g. a malformed or too large message); repeating it does not help |

  `:failed` is an addition to the four outcomes of the change `add-mobile-app-foundation` (task 5.3), so `support`
  keeps telling "not worth repeating" apart from a temporary failure.

  Two outcomes may carry a detail as a third element, so callers that only need the reason match
  `{:error, reason}` and `{:error, reason, _}` (or use `reason/1`):

  * `{:error, :throttled, seconds}` when the provider sent a `Retry-After` header with a number of seconds
    (`retry_after/1`);
  * `{:error, :unavailable, :transport}` when no answer arrived at all (connection refused, timeout, TLS error).
  """

  @type reason :: :gone | :throttled | :unavailable | :rejected | :failed
  @type result ::
          :ok
          | {:error, reason()}
          | {:error, :throttled, pos_integer()}
          | {:error, :unavailable, :transport}

  @doc "The reason of a result without its detail: `:ok` or one of `t:reason/0`."
  @spec reason(result()) :: :ok | reason()
  def reason(:ok), do: :ok
  def reason({:error, reason}), do: reason
  def reason({:error, reason, _detail}), do: reason

  @doc "The seconds of the provider's `Retry-After` header of a throttled result, else nil."
  @spec retry_after(result()) :: pos_integer() | nil
  def retry_after({:error, :throttled, seconds}) when is_integer(seconds), do: seconds
  def retry_after(_result), do: nil

  @doc false
  # Result of a 429 answer: with the seconds of a numeric `Retry-After` header (capped at one hour) when present.
  @spec throttled([{String.t(), String.t()}]) :: result()
  def throttled(headers) do
    value =
      Enum.find_value(headers || [], fn {name, value} -> if String.downcase(name) == "retry-after", do: value end)

    case value && Integer.parse(String.trim(value)) do
      {seconds, ""} when seconds > 0 -> {:error, :throttled, min(seconds, 3600)}
      _ -> {:error, :throttled}
    end
  end
end
