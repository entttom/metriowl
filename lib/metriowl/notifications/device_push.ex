defmodule MetriOwl.Notifications.DevicePush do
  @moduledoc """
  Push to devices signed in with a MetriOwl app (`add-mobile-app-foundation`, design.md sections 9 and 10).

  * **Target**: one `push_subscriptions` row of `kind` "device" per device (`set_target/2`, `remove_target/1`), with
    the relay address of the device, its RFC 8291 keys and an optional second relay address for silent refresh
    signals. Both addresses must lie under the configured relay (`MetriOwl.Public.Meta.push_relay_url/0`).
  * **Sender key**: a P-256 pair per tenant (`device_push_keys`), created on first use, private part encrypted with
    the tenant key. It signs the VAPID header for the relay (`aud` = relay origin). Rotating the Web Push VAPID pair
    never touches it.
  * **Messages** go out from `MetriOwl.Notifications.WebPush.process_pending/2` next to browser subscriptions and
    follow the same channel rules. The plaintext (`payload/3`) carries ids for the app and the count for the app
    icon (`badge`), and is capped at
    #{2800} bytes; only `Urgency` (from the class) and an opaque `Topic` are visible to the relay.
  * **Signals** (`process_signals/2`): one empty request per device and 15 minutes when one of its topics was
    touched (`MetriOwl.Notifications.Signals.touch/3`).

  Nothing is sent in demo mode (`ExternalHTTP.vendor_request/3` refuses), and a device whose session ended never
  receives anything: every send checks `OAuth.device_active?/2`, and every end of a session removes
  the target (`remove_devices/2`).
  """

  require Ash.Query
  require Logger

  alias MetriOwl.Auth.OAuth
  alias MetriOwl.Auth.OAuth.Devices

  alias MetriOwl.Notifications.{
    Data,
    DevicePushKey,
    Inbox,
    NotificationPreference,
    Preferences,
    PushSubscription,
    Signals,
    WebPush
  }

  alias MetriOwl.{Actor, UserError}
  alias MetriOwl.Public.Meta

  @max_payload 2800
  @ttl 3600
  @action_ttl 86_400
  @signal_ttl 3600
  @signal_window_s 15 * 60
  @deadline_ms 15_000
  @max_response 16 * 1024
  @max_endpoint 2048

  @doc "Largest plaintext of a device message in bytes."
  def max_payload, do: @max_payload

  @doc "Minimum gap between two refresh signals to one device, in seconds."
  def signal_window_s, do: @signal_window_s

  # ------------------------------------------------------------------------------------------- sender key

  @doc "Public part (unpadded base64url) of the tenant's device sender key; created on first call."
  @spec public_key(String.t()) :: String.t()
  def public_key(tenant_id), do: key_row(tenant_id).public_key

  @doc false
  # `%{subject, public_key, private_key}` for `WebPush.vapid_authorization/2`, or nil when the key cannot be read.
  def sender(tenant_id) do
    row = key_row(tenant_id)

    case MetriOwl.Crypto.decrypt_secret(tenant_id, row.private_key_encrypted) do
      {:ok, private} -> %{subject: subject(), public_key: row.public_key, private_key: private}
      _ -> nil
    end
  end

  defp key_row(tenant_id) do
    case Data.get(DevicePushKey, tenant_id, 1) do
      nil -> create_key(tenant_id)
      row -> row
    end
  end

  defp create_key(tenant_id) do
    {public_key, private_key} = WebPush.generate_keys()

    DevicePushKey
    |> Ash.Changeset.for_create(:create, %{
      id: 1,
      public_key: public_key,
      private_key_encrypted: MetriOwl.Crypto.encrypt_secret(tenant_id, private_key)
    })
    |> Ash.create(Data.opts(tenant_id))
    |> case do
      {:ok, row} -> row
      # A concurrent first call won the insert: use its key.
      {:error, _} -> Data.get(DevicePushKey, tenant_id, 1) || raise "device push key missing"
    end
  end

  defp subject do
    case OAuth.Config.issuer() do
      "https://" <> _ = url -> url
      _ -> "https://metriowl.com"
    end
  end

  # ------------------------------------------------------------------------------------------- targets

  @doc """
  The push target of the signed-in device (`actor` is a device session), or nil. Never returns the keys.
  """
  def target(%Actor{tenant_id: tenant_id} = actor) do
    with device_id when is_binary(device_id) <- Devices.device_id(actor),
         %PushSubscription{} = row <- subscription(tenant_id, device_id) do
      %{endpoint: row.endpoint, signalEndpoint: row.signal_endpoint, signalTopics: row.signal_topics}
    else
      _ -> nil
    end
  end

  @doc """
  Stores (or replaces) the push target of the signed-in device. `params`: `endpoint`, `p256dh`, `auth`, optional
  `signalEndpoint` and `signalTopics`. The first target of a device turns the personal push switch on. An address
  that another person's signed-in device uses is refused with 409 `conflict` (the app asks the relay for a new
  one). Returns `{:ok, target}` or `{:error, error}`.
  """
  def set_target(%Actor{tenant_id: tenant_id, user_id: user_id} = actor, params) when is_map(params) do
    with device_id when is_binary(device_id) <- Devices.device_id(actor) || :not_device,
         {:ok, relay} <- relay(),
         {:ok, values} <- validate_target(params, relay),
         previous = subscription(tenant_id, device_id),
         :ok <- release(tenant_id, user_id, device_id, values.endpoint) do
      PushSubscription
      |> Ash.Changeset.for_create(
        :create,
        Map.merge(values, %{
          user_id: user_id,
          kind: "device",
          device_id: device_id,
          platform: device_platform(tenant_id, device_id),
          signal_pending: false
        })
      )
      |> Ash.create!(Data.opts(tenant_id))

      if previous == nil do
        enable_push(tenant_id, user_id)

        MetriOwl.Audit.log(tenant_id, "push.subscription_created",
          entity_type: "device",
          entity_id: device_id,
          actor: actor
        )
      end

      {:ok, target(actor)}
    else
      :not_device -> {:error, not_device_error()}
      {:error, _} = error -> error
    end
  end

  # One target per device, and an address belongs to one device: the device's old target goes, and so does any other
  # row with this address, unless another person's live session holds it (their device would lose its push). A row
  # an ended session left behind does not block and is removed with the rest.
  defp release(tenant_id, user_id, device_id, endpoint) do
    rows = holding(tenant_id, device_id, endpoint)
    foreign = Enum.filter(rows, &(&1.device_id != device_id and &1.user_id != user_id))

    cond do
      foreign == [] ->
        Enum.each(rows, &Ash.destroy!(&1, Data.opts(tenant_id)))

      Enum.any?(foreign, &(&1.kind != "device" or OAuth.device_active?(tenant_id, &1.device_id))) ->
        {:error,
         {:status, 409, "conflict",
          UserError.new(
            "Diese Push-Adresse gehört zu einem anderen angemeldeten Gerät. Fordere beim Push-Relay eine neue an.",
            "This push address belongs to another signed-in device. Request a new one from the push relay."
          )}}

      true ->
        tenant_id |> holding(device_id, endpoint) |> Enum.each(&Ash.destroy!(&1, Data.opts(tenant_id)))
    end
  end

  defp holding(tenant_id, device_id, endpoint) do
    PushSubscription
    |> Ash.Query.filter(device_id == ^device_id or endpoint == ^endpoint)
    |> Ash.read!(Data.opts(tenant_id))
  end

  @doc "Removes the push target of the signed-in device. Returns `:ok` (also when there was none)."
  def remove_target(%Actor{tenant_id: tenant_id} = actor) do
    case Devices.device_id(actor) do
      nil ->
        {:error, not_device_error()}

      device_id ->
        if remove_devices(tenant_id, [device_id]) > 0 do
          MetriOwl.Audit.log(tenant_id, "push.subscription_removed",
            entity_type: "device",
            entity_id: device_id,
            actor: actor
          )
        end

        :ok
    end
  end

  @doc "Removes the push targets of the given devices (every end of a device session). Returns the count."
  @spec remove_devices(String.t(), [String.t()]) :: non_neg_integer()
  def remove_devices(_tenant_id, []), do: 0

  def remove_devices(tenant_id, device_ids) when is_binary(tenant_id) and is_list(device_ids) do
    PushSubscription
    |> Ash.Query.filter(kind == "device" and device_id in ^device_ids)
    |> Ash.read!(Data.opts(tenant_id))
    |> Enum.map(&Ash.destroy!(&1, Data.opts(tenant_id)))
    |> length()
  end

  @doc "Device targets of a user, for the notification settings page (`[%{device_id, platform, created_at}]`)."
  def targets_of(tenant_id, user_id) do
    PushSubscription
    |> Ash.Query.filter(user_id == ^user_id and kind == "device")
    |> Ash.Query.sort(created_at: :asc)
    |> Ash.read!(Data.opts(tenant_id))
    |> Enum.map(&%{device_id: &1.device_id, platform: &1.platform, created_at: &1.created_at})
  end

  @doc "True when the tenant has at least one device target."
  def any_target?(tenant_id) do
    PushSubscription
    |> Ash.Query.filter(kind == "device")
    |> Ash.Query.limit(1)
    |> Ash.read!(Data.opts(tenant_id))
    |> Kernel.!=([])
  end

  defp subscription(tenant_id, device_id) do
    PushSubscription
    |> Ash.Query.filter(device_id == ^device_id and kind == "device")
    |> Ash.read_one!(Data.opts(tenant_id))
  end

  defp device_platform(tenant_id, device_id) do
    case Devices.get(tenant_id, device_id) do
      %{platform: platform} when platform in ["ios", "android"] -> platform
      _ -> nil
    end
  end

  defp enable_push(tenant_id, user_id) do
    case Preferences.row(tenant_id, user_id) do
      nil ->
        NotificationPreference
        |> Ash.Changeset.for_create(:save_own, %{user_id: user_id, push_enabled: true})
        |> Ash.create!(Data.opts(tenant_id))

      row ->
        Data.update!(tenant_id, row, %{push_enabled: true})
    end
  end

  defp relay do
    case Meta.push_relay_url() do
      nil ->
        {:error,
         {:status, 422, "validation_failed",
          UserError.new(
            "Auf dieser Instanz ist kein Push-Relay eingerichtet.",
            "No push relay is configured on this instance."
          )}}

      url ->
        {:ok, url}
    end
  end

  @doc false
  # Validates a target against the relay prefix; public for tests of the rule.
  def validate_target(params, relay) do
    endpoint = params["endpoint"]
    signal = blank_nil(params["signalEndpoint"])
    topics = params["signalTopics"] || []

    cond do
      not under_relay?(endpoint, relay) ->
        {:error,
         invalid(
           "endpoint",
           "Die Push-Adresse muss beim Push-Relay dieser Instanz liegen.",
           "The push address must belong to this instance's push relay."
         )}

      not WebPush.valid_keys?(params["p256dh"], params["auth"]) ->
        {:error, invalid("p256dh", "Die Schlüssel des Geräts sind ungültig.", "The device keys are invalid.")}

      signal != nil and not under_relay?(signal, relay) ->
        {:error,
         invalid(
           "signalEndpoint",
           "Die Signal-Adresse muss beim Push-Relay dieser Instanz liegen.",
           "The signal address must belong to this instance's push relay."
         )}

      not is_list(topics) or not Enum.all?(topics, &(&1 in Signals.topics())) ->
        {:error,
         invalid(
           "signalTopics",
           "Unbekanntes Thema. Erlaubt: #{Enum.join(Signals.topics(), ", ")}.",
           "Unknown topic. Allowed: #{Enum.join(Signals.topics(), ", ")}."
         )}

      true ->
        {:ok,
         %{
           endpoint: endpoint,
           p256dh: params["p256dh"],
           auth: params["auth"],
           signal_endpoint: signal,
           signal_topics: if(signal, do: Enum.uniq(topics), else: [])
         }}
    end
  end

  defp under_relay?(url, relay) when is_binary(url) do
    byte_size(url) <= @max_endpoint and String.starts_with?(url, relay <> "/") and
      not String.contains?(url, ["..", "#", "?", " ", "@"]) and match?(%URI{scheme: "https"}, URI.parse(url))
  end

  defp under_relay?(_url, _relay), do: false

  defp invalid(_field, de, en), do: {:status, 422, "validation_failed", UserError.new(de, en)}

  defp not_device_error,
    do:
      {:forbidden,
       UserError.new(
         "Diese Funktion steht nur angemeldeten Geräten zur Verfügung.",
         "Only signed-in devices can use this."
       )}

  # ------------------------------------------------------------------------------------------- messages

  @doc """
  Sends one notification row to a device target. Returns `:ok`, `{:gone, reason}` (target removed by the caller),
  `{:retry, message}` (relay busy or unreachable) or `{:error, message}`. `user` is the recipient.
  """
  def deliver(tenant_id, subscription, row, user, sender) do
    if OAuth.device_active?(tenant_id, subscription.device_id) do
      payload = payload(tenant_id, row, user)
      class = Preferences.class(row.type)
      send_encrypted(subscription, payload, sender, urgency(class), ttl(class), WebPush.push_tag(row))
    else
      {:gone, "Gerätesitzung beendet"}
    end
  end

  @doc "Sends a summary text (hourly budget) to a device target."
  def deliver_summary(tenant_id, subscription, title, body, sender) do
    if OAuth.device_active?(tenant_id, subscription.device_id) do
      badge = Inbox.action_badge(tenant_id, subscription.user_id)
      send_encrypted(subscription, summary_payload(title, body, badge), sender, "normal", @ttl, "metriowl-summary")
    else
      {:gone, "Gerätesitzung beendet"}
    end
  end

  @doc "Plaintext of a summary message (several notifications at once); same fields as `payload/3`."
  def summary_payload(title, body, badge) do
    fit(%{
      v: 1,
      id: nil,
      type: "summary",
      class: "info",
      title: title,
      body: body,
      url: "/notifications",
      tag: "metriowl-summary",
      appId: nil,
      reviewId: nil,
      draftId: nil,
      conversationId: nil,
      badge: badge,
      sentAt: DateTime.utc_now() |> DateTime.to_iso8601()
    })
  end

  @doc """
  Plaintext of a device message (JSON, at most #{@max_payload} bytes; text is shortened to fit). Amounts are
  withheld from users without financial access, like in the inbox. `badge` is the recipient's count of unread
  action notifications at sending time (`Inbox.action_badge/2`); the apps put it on the app icon.
  """
  def payload(tenant_id, row, user) do
    {body, link} = WebPush.link(row)
    withheld? = financial_text?(row) and not financial_user?(tenant_id, user)

    fit(%{
      v: 1,
      id: row.id,
      type: row.type,
      class: Atom.to_string(Preferences.class(row.type)),
      title: if(withheld?, do: withheld_title(tenant_id, row, user), else: row.title),
      body: if(withheld?, do: "", else: body),
      url: link,
      tag: WebPush.push_tag(row),
      appId: row.app_id,
      reviewId: row.review_id,
      draftId: draft_id(tenant_id, row),
      conversationId: conversation_id(link),
      badge: Inbox.action_badge(tenant_id, row.user_id),
      sentAt: DateTime.utc_now() |> DateTime.to_iso8601()
    })
  end

  @doc "True for rows whose text carries amounts (sales alerts, sales report announcements)."
  def financial_text?(%{type: "sales_alert"}), do: true
  def financial_text?(%{type: "report", group_key: key}) when is_binary(key), do: String.contains?(key, "report:sales:")
  def financial_text?(_), do: false

  defp financial_user?(_tenant_id, %{role: "admin"}), do: true
  defp financial_user?(tenant_id, %{id: id}), do: MetriOwl.Sales.Access.granted?(tenant_id, id)
  defp financial_user?(_, _), do: false

  defp withheld_title(tenant_id, row, user) do
    de? = MetriOwl.Notifications.UserLocale.get(tenant_id, user.id) != "en"

    case {row.type, de?} do
      {"sales_alert", true} -> "Verkaufs-Warnung (Finanzzugriff nötig)"
      {"sales_alert", false} -> "Sales alert (needs financial access)"
      {_, true} -> "Verkaufsbericht (Finanzzugriff nötig)"
      {_, false} -> "Sales report (needs financial access)"
    end
  end

  defp draft_id(tenant_id, %{type: "draft_ready", review_id: review_id, user_id: user_id}) when is_binary(review_id),
    do: Data.latest_draft_id(tenant_id, review_id, user_id)

  defp draft_id(_tenant_id, _row), do: nil

  defp conversation_id("/support/" <> id) when id != "", do: id |> String.split("/") |> hd()
  defp conversation_id(_), do: nil

  # Shortens body, then title, until the JSON fits; grapheme-safe. Every step makes the text at least one grapheme
  # shorter and a text with nothing left to give becomes empty, so this always ends (a long title empties the body
  # first, then is shortened itself).
  defp fit(map) do
    json = Jason.encode!(map)
    over = byte_size(json) - @max_payload

    cond do
      over <= 0 -> json
      map.body not in [nil, ""] -> fit(%{map | body: shorten(map.body, over)})
      map.title not in [nil, ""] -> fit(%{map | title: shorten(map.title, over)})
      true -> json
    end
  end

  defp shorten(text, over) do
    graphemes = String.graphemes(text)
    # Drop at least one grapheme per step and roughly as many bytes as needed (multi-byte characters or escapes may
    # need another step).
    keep = max(length(graphemes) - max(div(over, 2), 1) - 1, 0)
    if keep == 0, do: "", else: (graphemes |> Enum.take(keep) |> Enum.join()) <> "…"
  end

  defp urgency(:action), do: "high"
  defp urgency(:report), do: "low"
  defp urgency(_), do: "normal"

  defp ttl(:action), do: @action_ttl
  defp ttl(_), do: @ttl

  @doc "Urgency header value of a notification class."
  def urgency_for(class), do: urgency(class)

  # The Topic header replaces older messages of the same kind on the device, but must not reveal the kind: it is an
  # HMAC of the push tag with the device's own secret (32 base64url characters, the RFC 8030 limit).
  @doc false
  def topic(subscription, tag) do
    :crypto.mac(:hmac, :sha256, subscription.auth, tag) |> Base.url_encode64(padding: false) |> binary_part(0, 32)
  end

  defp send_encrypted(subscription, payload, sender, urgency, ttl, tag) do
    with {:keys, {:ok, body}} <- {:keys, WebPush.encrypt(payload, subscription.p256dh, subscription.auth)},
         {:ok, uri} <- relay_uri(subscription.endpoint) do
      headers = [
        {"content-type", "application/octet-stream"},
        {"content-encoding", "aes128gcm"},
        {"ttl", Integer.to_string(ttl)},
        {"urgency", urgency},
        {"topic", topic(subscription, tag)},
        {"authorization", WebPush.vapid_authorization(uri, sender)}
      ]

      post(subscription.endpoint, headers, body)
    else
      {:keys, _} -> {:gone, "ungültige Schlüssel"}
      {:error, :outside_relay} -> {:gone, "Adresse nicht mehr beim Push-Relay"}
    end
  end

  defp relay_uri(endpoint) do
    with url when is_binary(url) <- Meta.push_relay_url(),
         true <- under_relay?(endpoint, url) do
      {:ok, URI.parse(endpoint)}
    else
      _ -> {:error, :outside_relay}
    end
  end

  defp post(endpoint, headers, body) do
    host = URI.parse(endpoint).host

    case MetriOwl.ExternalHTTP.vendor_request(:post, endpoint,
           headers: headers,
           body: body,
           label: "Push-Relay",
           timeout: @deadline_ms,
           max_body: @max_response
         ) do
      {:ok, %{status: status}} when status in 200..299 ->
        :ok

      {:ok, %{status: status}} when status in [404, 410] ->
        Logger.warning("[worker] device push target gone: #{host} answered HTTP #{status}")
        {:gone, "#{host}: HTTP #{status}"}

      {:ok, %{status: status}} when status == 429 or status >= 500 ->
        Logger.warning("[worker] push relay busy: #{host} answered HTTP #{status}")
        {:retry, relay_message(status)}

      {:ok, %{status: status}} ->
        Logger.warning("[worker] push relay rejected: #{host} answered HTTP #{status}")
        {:error, relay_message(status)}

      {:error, error} ->
        Logger.warning("[worker] push relay unreachable: #{MetriOwl.Notifications.Feedback.raw_message(error)}")
        {:retry, relay_message(0)}
    end
  end

  @doc "German message stored for a failed device push (by HTTP status, 0 = no answer)."
  def relay_message(429), do: "Das Push-Relay begrenzt derzeit die Zustellung an Geräte."
  def relay_message(0), do: "Das Push-Relay ist nicht erreichbar."
  def relay_message(status) when status >= 500, do: "Das Push-Relay ist vorübergehend nicht erreichbar."
  def relay_message(_), do: "Das Push-Relay hat die Meldung für dieses Gerät abgelehnt."

  # ------------------------------------------------------------------------------------------- signals

  @doc """
  Sends due refresh signals: one empty request to the signal address of each device target that is marked pending
  and got its last signal at least 15 minutes ago. Returns `%{sent, failed, removed}`.
  """
  def process_signals(tenant_id, now \\ DateTime.utc_now()) do
    due = DateTime.add(now, -@signal_window_s, :second)

    rows =
      PushSubscription
      |> Ash.Query.filter(
        kind == "device" and signal_pending == true and not is_nil(signal_endpoint) and
          (is_nil(signal_sent_at) or signal_sent_at <= ^due)
      )
      |> Ash.Query.limit(200)
      |> Ash.read!(Data.opts(tenant_id))

    case rows != [] and sender(tenant_id) do
      false ->
        %{sent: 0, failed: 0, removed: 0}

      nil ->
        %{sent: 0, failed: length(rows), removed: 0}

      sender ->
        Enum.reduce(rows, %{sent: 0, failed: 0, removed: 0}, fn row, acc ->
          signal(tenant_id, row, sender, now, acc)
        end)
    end
  end

  defp signal(tenant_id, row, sender, now, acc) do
    if OAuth.device_active?(tenant_id, row.device_id) do
      result =
        case relay_uri(row.signal_endpoint) do
          {:ok, uri} ->
            post(
              row.signal_endpoint,
              [
                {"ttl", Integer.to_string(@signal_ttl)},
                {"urgency", "low"},
                {"topic", topic(row, "signal")},
                {"authorization", WebPush.vapid_authorization(uri, sender)}
              ],
              ""
            )

          {:error, :outside_relay} ->
            {:gone, "outside relay"}
        end

      case result do
        :ok ->
          Data.update!(tenant_id, row, %{signal_pending: false, signal_sent_at: now})
          %{acc | sent: acc.sent + 1}

        {:gone, _} ->
          Data.update!(tenant_id, row, %{signal_pending: false, signal_endpoint: nil, signal_topics: []})
          %{acc | removed: acc.removed + 1}

        # Busy or unreachable: stays pending, the next attempt follows after the window.
        {:retry, _} ->
          Data.update!(tenant_id, row, %{signal_sent_at: now})
          %{acc | failed: acc.failed + 1}

        {:error, _} ->
          Data.update!(tenant_id, row, %{signal_pending: false, signal_sent_at: now})
          %{acc | failed: acc.failed + 1}
      end
    else
      remove_devices(tenant_id, [row.device_id])
      %{acc | removed: acc.removed + 1}
    end
  end

  defp blank_nil(value) when value in [nil, ""], do: nil
  defp blank_nil(value) when is_binary(value), do: value
  defp blank_nil(_), do: :invalid
end
