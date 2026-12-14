defmodule MetriOwl.PushRelay.Forward do
  @moduledoc """
  Builds the provider messages of the push relay (design.md, section 11) and hands them to `MetriOwl.PushGateway`.

  The encrypted body of the instance (RFC 8291, `aes128gcm`) is passed on unchanged as unpadded base64url in the
  field `e`. The relay adds only a neutral placeholder text and the delivery hints derived from `Urgency`, `Topic` and
  `TTL`.

  **Apple**

  * `alert`: `apns-push-type: alert`, payload
    `{"aps": {"alert": {"loc-key": "METRIOWL_NEW_NOTIFICATION"}, "mutable-content": 1, "interruption-level": …,
    "sound": "default"}, "e": "<body>"}`; `interruption-level` from `Urgency` (`high` → `time-sensitive`,
    `normal` → `active`, `low` → `passive`; `low` has no sound); `apns-priority` 10, for `low` 5.
  * `signal`: `apns-push-type: widgets`, topic `<bundle>.push-type.widgets`, payload `{"aps": {"content-changed":
    true}}`, `apns-priority` 5 (10 for `Urgency: high`).
  * `Topic` → `apns-collapse-id`, `TTL` → `apns-expiration` (`0` stays `0`: deliver now or never).

  **Google**

  * `alert`: data message `{"k": "alert", "e": "<body>"}`, `android.priority` `HIGH` only for `Urgency: high`.
  * `signal`: data message `{"k": "signal"}` with normal priority.
  * `Topic` → `android.collapse_key`, `TTL` → `android.ttl`.

  Apple and Google accept at most 4096 bytes of payload; a body that does not fit is refused (`:too_large`) before
  anything is sent.
  """

  alias MetriOwl.PushGateway
  alias MetriOwl.PushRelay.Config

  @placeholder "METRIOWL_NEW_NOTIFICATION"
  @max_payload 4096

  @type request :: %{
          kind: String.t(),
          body: binary(),
          urgency: String.t(),
          topic: String.t() | nil,
          ttl: non_neg_integer()
        }

  @doc "The neutral placeholder text key the apps show when they cannot decrypt a notification."
  @spec placeholder() :: String.t()
  def placeholder, do: @placeholder

  @doc """
  Delivers a request to the device of an address. Returns the gateway result, `{:error, :not_configured}` when the
  platform has no credentials, or `{:error, :too_large}` when the message does not fit the provider's limit.
  """
  @spec deliver(map(), request(), integer()) ::
          PushGateway.result() | {:error, :not_configured} | {:error, :too_large}
  def deliver(address, request, now \\ System.os_time(:second))

  def deliver(%{platform: "ios"} = address, request, now) do
    case Config.apns() do
      %{key_id: _, team_id: _, private_key: _} = apns ->
        message = apns_message(request, now)

        if byte_size(Jason.encode!(message.payload)) > @max_payload do
          {:error, :too_large}
        else
          credential = Map.put(apns, :bundle_id, address.app)
          PushGateway.APNs.deliver(credential, address.token, address.environment, message)
        end

      _ ->
        {:error, :not_configured}
    end
  end

  def deliver(%{platform: "android"} = address, request, _now) do
    case Config.fcm() do
      %{project_id: _, client_email: _, private_key: _} = fcm ->
        message = fcm_message(request)

        if Enum.reduce(message.data, 0, fn {k, v}, acc -> acc + byte_size(k) + byte_size(v) end) > @max_payload,
          do: {:error, :too_large},
          else: PushGateway.FCM.deliver(fcm, address.token, message)

      _ ->
        {:error, :not_configured}
    end
  end

  @doc "The APNs message (`t:MetriOwl.PushGateway.APNs.message/0`) of a request."
  @spec apns_message(request(), integer()) :: PushGateway.APNs.message()
  def apns_message(%{kind: "signal"} = request, now) do
    %{
      payload: %{"aps" => %{"content-changed" => true}},
      push_type: "widgets",
      priority: if(request.urgency == "high", do: 10, else: 5),
      collapse_id: request.topic,
      expiration: expiration(request.ttl, now)
    }
  end

  def apns_message(%{kind: "alert"} = request, now) do
    aps =
      %{
        "alert" => %{"loc-key" => @placeholder},
        "mutable-content" => 1,
        "interruption-level" => interruption_level(request.urgency)
      }
      |> then(&if(request.urgency == "low", do: &1, else: Map.put(&1, "sound", "default")))

    %{
      payload: %{"aps" => aps, "e" => Base.url_encode64(request.body, padding: false)},
      push_type: "alert",
      priority: if(request.urgency == "low", do: 5, else: 10),
      collapse_id: request.topic,
      expiration: expiration(request.ttl, now)
    }
  end

  @doc "The FCM message (`t:MetriOwl.PushGateway.FCM.message/0`) of a request."
  @spec fcm_message(request()) :: PushGateway.FCM.message()
  def fcm_message(%{kind: "signal"} = request),
    do: %{data: %{"k" => "signal"}, priority: :normal, collapse_key: request.topic, ttl: request.ttl}

  def fcm_message(%{kind: "alert"} = request) do
    %{
      data: %{"k" => "alert", "e" => Base.url_encode64(request.body, padding: false)},
      priority: if(request.urgency == "high", do: :high, else: :normal),
      collapse_key: request.topic,
      ttl: request.ttl
    }
  end

  defp interruption_level("high"), do: "time-sensitive"
  defp interruption_level("low"), do: "passive"
  defp interruption_level(_normal), do: "active"

  defp expiration(0, _now), do: 0
  defp expiration(ttl, now), do: now + ttl
end
