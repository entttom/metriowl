defmodule MetriOwl.Notifications.WebPush do
  @moduledoc """
  Web Push per tenant (port of src/lib/web-push.ts).

  * VAPID keys per tenant (P-256; private key encrypted with the tenant key). They are passed per send, never set
    globally, so one tenant's push can never be signed with another tenant's keys.
  * Payload encryption: RFC 8291 (`Content-Encoding: aes128gcm`), VAPID: RFC 8292 (`Authorization: vapid t=…, k=…`).
  * Sending goes through `MetriOwl.ExternalHTTP.request/3` with `mode: :public` (HTTPS only, public addresses, pinned
    connection, no overrides), TTL 3600, 30 s deadline, response capped at 64 KB.
  * 404/410 or an invalid endpoint/keys remove the subscription; one successful browser marks the row sent.
  * Devices signed in with a MetriOwl app are further subscriptions of the same channel (`kind` "device", see
    `MetriOwl.Notifications.DevicePush`): same switches, matrix, quiet hours and budget; they need no VAPID setup
    and survive a VAPID rotation. A device answer of 429/5xx or no answer keeps the row pending for up to
    #{3} attempts (1 and 2 minutes apart) before it is marked as failed.
  * Hourly budget per user (`Notifications.Throttle`): hints and reports beyond it are skipped and replaced by one
    summary push. The push tag groups by type (`metriowl-<type>`), so a newer hint replaces an older one of the
    same type on the device; `:action` notifications keep their own tag.
  """

  require Ash.Query
  require Logger

  alias MetriOwl.Notifications.{
    Data,
    DevicePush,
    Notification,
    NotificationPreference,
    Preferences,
    PushSubscription,
    SalesLink,
    Throttle,
    UserLocale,
    WebPushSetting
  }

  alias MetriOwl.{Actor, Tenancy, UserError}

  @ttl 3600
  @deadline_ms 30_000
  @max_response 64 * 1024
  @record_size 4096
  @max_attempts 3

  @doc "The Web Push settings row (id 1) or nil."
  def settings(tenant_id), do: Data.get(WebPushSetting, tenant_id, 1)

  @doc "Public data for `/api/push/public-key`."
  def public_key(tenant_id) do
    case settings(tenant_id) do
      %{enabled: true, public_key: key} -> %{enabled: true, publicKey: key}
      _ -> %{enabled: false, publicKey: nil}
    end
  end

  @doc "New P-256 key pair as unpadded base64url `{public_key, private_key}`."
  def generate_keys do
    {public, private} = :crypto.generate_key(:ecdh, :prime256v1)
    # The private key comes without leading zero bytes. It is padded by bytes: the key is no text, and counting it as
    # text (`String.pad_leading/3`) miscounts and can even raise on some byte sequences.
    private = :binary.copy(<<0>>, max(32 - byte_size(private), 0)) <> private
    {b64(public), b64(private)}
  end

  @doc """
  Generates (or rotates) the VAPID keys and enables Web Push (admin). Rotation removes every subscription, turns
  off personal push and skips pending push deliveries, because browsers must subscribe again with the new key.
  """
  def generate(%Actor{tenant_id: tenant_id} = actor, subject) do
    subject = String.trim(to_string(subject))

    if not Regex.match?(~r/^mailto:[^\s@]+@[^\s@]+\.[^\s@]+$/, subject) and
         not Regex.match?(~r/^https:\/\//i, subject) do
      {:error,
       UserError.new(
         "Der VAPID-Kontakt muss eine mailto:-Adresse oder eine HTTPS-URL sein.",
         "VAPID subject must be a mailto: address or an HTTPS URL"
       )}
    else
      {public_key, private_key} = generate_keys()

      values = %{
        enabled: true,
        subject: subject,
        public_key: public_key,
        private_key_encrypted: MetriOwl.Crypto.encrypt_secret(tenant_id, private_key)
      }

      existing = settings(tenant_id)

      result =
        case existing do
          nil ->
            WebPushSetting
            |> Ash.Changeset.for_create(:save, Map.put(values, :id, 1))
            |> Ash.create(Tenancy.opts(actor))

          row ->
            row |> Ash.Changeset.for_update(:edit, values) |> Ash.update(Tenancy.opts(actor))
        end

      with {:ok, _} <- result do
        if existing, do: reset_after_rotation(tenant_id)

        MetriOwl.Audit.log(tenant_id, "push.keys_generated",
          entity_type: "web_push_settings",
          entity_id: "1",
          actor: actor,
          detail: %{rotated: existing != nil}
        )

        {:ok, public_key}
      end
    end
  end

  # Browser subscriptions only: device targets are signed with their own key and stay, and so does push for the
  # users who still have a device.
  defp reset_after_rotation(tenant_id) do
    opts = Data.opts(tenant_id)

    PushSubscription
    |> Ash.Query.filter(kind == "web")
    |> Ash.bulk_destroy!(:destroy, %{}, Keyword.merge(opts, strategy: [:atomic, :stream]))

    with_devices =
      PushSubscription
      |> Ash.Query.filter(kind == "device")
      |> Ash.read!(opts)
      |> Enum.map(& &1.user_id)
      |> Enum.uniq()

    NotificationPreference
    |> Ash.Query.filter(push_enabled == true and user_id not in ^with_devices)
    |> Ash.bulk_update!(:update, %{push_enabled: false}, Keyword.merge(opts, strategy: [:atomic, :stream]))

    Notification
    |> Ash.Query.filter(push_status == "pending" and user_id not in ^with_devices)
    |> Ash.bulk_update!(
      :update,
      %{
        push_status: "skipped",
        push_error: "Web-Push-Schlüssel wurden erneuert. Der Browser muss Push erneut aktivieren."
      },
      Keyword.merge(opts, strategy: [:atomic, :stream])
    )
  end

  @doc "Turns Web Push on/off (admin). Enabling requires generated keys."
  def set_enabled(%Actor{tenant_id: tenant_id} = actor, enabled) do
    case settings(tenant_id) do
      nil when enabled ->
        {:error, UserError.new("Web Push ist noch nicht eingerichtet.", "Web Push is not set up yet.")}

      nil ->
        :ok

      row ->
        with {:ok, _} <- row |> Ash.Changeset.for_update(:edit, %{enabled: enabled}) |> Ash.update(Tenancy.opts(actor)),
             do: :ok
    end
  end

  # ------------------------------------------------------------------------------------------- subscriptions

  @doc "Validates the keys of a subscription (base64url, plausible lengths)."
  def valid_keys?(p256dh, auth) do
    is_binary(p256dh) and is_binary(auth) and Regex.match?(~r/^[A-Za-z0-9_-]{40,220}$/, p256dh) and
      Regex.match?(~r/^[A-Za-z0-9_-]{12,120}$/, auth)
  end

  @doc "Endpoint check before saving: public HTTPS URL that resolves to public addresses only."
  def validate_endpoint(endpoint), do: MetriOwl.ExternalHTTP.assert_public_https_target(endpoint, "Push endpoint")

  @doc """
  Saves the subscription for the actor (upsert by endpoint, which moves an existing subscription to the actor) and
  turns personal push on. Returns `:ok` or `{:error, reason}`.
  """
  def subscribe(%Actor{tenant_id: tenant_id, user_id: user_id} = actor, %{endpoint: endpoint} = input) do
    cond do
      not is_binary(endpoint) or endpoint == "" or not is_binary(input[:p256dh]) or not is_binary(input[:auth]) ->
        {:error, :incomplete}

      String.length(endpoint) > 4096 ->
        {:error, :endpoint_too_long}

      not valid_keys?(input.p256dh, input.auth) ->
        {:error, :invalid_keys}

      true ->
        with {:ok, _uri} <- validate_endpoint(endpoint),
             {:ok, _} <-
               PushSubscription
               |> Ash.Changeset.for_create(:subscribe, %{
                 user_id: user_id,
                 endpoint: endpoint,
                 p256dh: input.p256dh,
                 auth: input.auth,
                 user_agent: input[:user_agent] && String.slice(input[:user_agent], 0, 500)
               })
               |> Ash.create(Tenancy.opts(actor)) do
          set_push_preference(tenant_id, actor, true)

          MetriOwl.Audit.log(tenant_id, "push.subscription_created",
            entity_type: "user",
            entity_id: user_id,
            actor: actor
          )

          :ok
        end
    end
  end

  @doc "Removes the actor's subscription(s) (all when `endpoint` is nil). Returns `{:ok, remaining}`."
  def unsubscribe(%Actor{tenant_id: tenant_id, user_id: user_id} = actor, endpoint) do
    PushSubscription
    |> Ash.Query.filter(user_id == ^user_id and kind == "web")
    |> Ash.read!(Tenancy.opts(actor))
    |> Enum.filter(&(endpoint in [nil, ""] or &1.endpoint == endpoint))
    |> Enum.each(&Ash.destroy!(&1, Tenancy.opts(actor, action: :unsubscribe)))

    remaining =
      PushSubscription |> Ash.Query.filter(user_id == ^user_id) |> Ash.count!(Tenancy.opts(actor))

    if remaining == 0, do: set_push_preference(tenant_id, actor, false, false)

    MetriOwl.Audit.log(tenant_id, "push.subscription_removed", entity_type: "user", entity_id: user_id, actor: actor)
    {:ok, remaining}
  end

  # The subscribe route creates the preference row when missing; unsubscribe only updates an existing row.
  defp set_push_preference(tenant_id, actor, enabled, create_missing \\ true) do
    case MetriOwl.Notifications.Preferences.row(tenant_id, actor.user_id) do
      nil when create_missing ->
        NotificationPreference
        |> Ash.Changeset.for_create(:save_own, %{user_id: actor.user_id, push_enabled: enabled})
        |> Ash.create!(Tenancy.opts(actor))

      nil ->
        :ok

      row ->
        Data.update!(tenant_id, row, %{push_enabled: enabled})
    end
  end

  # ------------------------------------------------------------------------------------------- delivery

  @doc "Delivers pending push notifications. Returns `%{sent, failed, skipped, deferred}`."
  def process_pending(tenant_id, limit \\ 30) do
    case %{web: vapid(tenant_id), device: device_sender(tenant_id)} do
      %{web: nil, device: nil} ->
        %{sent: 0, failed: 0, skipped: 0, deferred: 0}

      vapid ->
        budget = limit |> max(1) |> min(100)

        result =
          Notification
          |> Ash.Query.filter(push_status == "pending")
          |> Ash.Query.sort(created_at: :asc)
          |> Ash.Query.limit(budget * 10)
          |> Ash.read!(Data.opts(tenant_id))
          |> Enum.reduce_while(%{sent: 0, failed: 0, skipped: 0, deferred: 0, throttled: %{}}, fn row, acc ->
            if acc.sent + acc.failed >= budget,
              do: {:halt, acc},
              else: {:cont, deliver_row(tenant_id, vapid, row, acc)}
          end)

        send_summaries(tenant_id, vapid, result.throttled)
        Map.delete(result, :throttled)
    end
  end

  # One summary push per user whose first budget skips of the hour happened in this pass.
  defp send_summaries(tenant_id, keys, throttled) do
    now = DateTime.utc_now()

    Enum.each(throttled, fn {user_id, ids} ->
      if Throttle.first_skips?(tenant_id, user_id, "push", ids, now) do
        {title, body} = Throttle.summary(length(ids), UserLocale.get(tenant_id, user_id))
        payload = Jason.encode!(%{title: title, body: body, url: "/notifications", tag: "metriowl-summary"})

        tenant_id
        |> subscriptions(user_id, keys)
        |> Enum.each(fn subscription ->
          result =
            if subscription.kind == "device",
              do: DevicePush.deliver_summary(tenant_id, subscription, title, body, keys.device),
              else: push(subscription, payload, keys.web)

          with {:gone, _reason} <- result, do: Ash.destroy!(subscription, Data.opts(tenant_id))
        end)
      end
    end)
  end

  # The device sender key, only when device push is available here and the tenant has a device target.
  defp device_sender(tenant_id) do
    if MetriOwl.Public.Meta.device_push_available?() and DevicePush.any_target?(tenant_id),
      do: DevicePush.sender(tenant_id)
  end

  # The user's subscriptions that can be served with the keys at hand.
  defp subscriptions(tenant_id, user_id, keys) do
    PushSubscription
    |> Ash.Query.filter(user_id == ^user_id)
    |> Ash.read!(Data.opts(tenant_id))
    |> Enum.filter(fn
      %{kind: "device"} -> keys.device != nil
      _web -> keys.web != nil
    end)
  end

  # A row kept pending after a busy or unreachable relay waits 1, then 2 minutes before the next attempt.
  defp retry_wait?(%{push_attempts: attempts, updated_at: %DateTime{} = at}) when attempts > 0 do
    DateTime.diff(DateTime.utc_now(), at, :second) < 60 * Integer.pow(2, attempts - 1)
  end

  defp retry_wait?(_row), do: false

  defp vapid(tenant_id) do
    with %{enabled: true} = settings <- settings(tenant_id),
         {:ok, private} <- MetriOwl.Crypto.decrypt_secret(tenant_id, settings.private_key_encrypted) do
      %{subject: settings.subject, public_key: settings.public_key, private_key: private}
    else
      _ -> nil
    end
  end

  defp deliver_row(tenant_id, vapid, row, acc) do
    user = Data.user(tenant_id, row.user_id)
    ctx = user && Preferences.load(tenant_id, user.id)

    cond do
      user == nil or not user.enabled or not Preferences.channel_enabled?(ctx, row.type, "push") ->
        Data.update!(tenant_id, row, %{push_status: "skipped", push_error: nil})
        %{acc | skipped: acc.skipped + 1}

      Preferences.quiet_hours_block?(ctx.prefs, row.type) or retry_wait?(row) ->
        %{acc | deferred: acc.deferred + 1}

      Throttle.over_budget?(tenant_id, user.id, "push", row.type) ->
        Throttle.skip(tenant_id, row, "push")
        throttled = Map.update(acc.throttled, user.id, [row.id], &[row.id | &1])
        %{acc | skipped: acc.skipped + 1, throttled: throttled}

      true ->
        deliver_to_subscriptions(tenant_id, vapid, row, user, subscriptions(tenant_id, user.id, vapid), acc)
    end
  end

  @doc "Push tag of a row: one per type for hints and reports (newer replaces older), one per row for `:action`."
  def push_tag(row) do
    if Preferences.class(row.type) == :action, do: "metriowl-#{row.id}", else: "metriowl-#{row.type}"
  end

  @doc "`{text, url}` of a row: the body without its link line and the in-app path the push opens."
  def link(row) do
    {body, sales_path} = SalesLink.split(row.type, row.body)
    {body, push_url(row, sales_path)}
  end

  defp push_url(%{review_id: id}, _sales_path) when is_binary(id), do: "/reviews/#{URI.encode_www_form(id)}"
  defp push_url(_row, sales_path), do: sales_path || "/notifications"

  defp deliver_to_subscriptions(tenant_id, _keys, row, _user, [], acc) do
    Data.update!(tenant_id, row, %{push_status: "skipped", push_error: "Kein aktives Browser-Push-Abo vorhanden."})
    %{acc | skipped: acc.skipped + 1}
  end

  defp deliver_to_subscriptions(tenant_id, keys, row, user, subscriptions, acc) do
    {body, url} = link(row)
    payload = Jason.encode!(%{title: row.title, body: body, url: url, tag: push_tag(row)})

    {delivered, errors, gone, retries} =
      Enum.reduce(subscriptions, {0, [], [], []}, fn subscription, {delivered, errors, gone, retries} ->
        result =
          if subscription.kind == "device",
            do: DevicePush.deliver(tenant_id, subscription, row, user, keys.device),
            else: push(subscription, payload, keys.web)

        case result do
          :ok ->
            {delivered + 1, errors, gone, retries}

          {:gone, reason} ->
            Ash.destroy!(subscription, Data.opts(tenant_id))
            {delivered, errors, gone ++ [reason], retries}

          {:retry, message} ->
            {delivered, errors, gone, retries ++ [message]}

          {:error, message} ->
            {delivered, errors ++ [message], gone, retries}
        end
      end)

    text = (errors ++ retries) |> Enum.uniq() |> Enum.join(" ") |> String.slice(0, 1000)
    now = Data.now()
    attempts = (row.push_attempts || 0) + 1

    cond do
      delivered > 0 ->
        Data.update!(tenant_id, row, %{push_status: "sent", push_error: blank_nil(text), push_sent_at: now})
        %{acc | sent: acc.sent + 1}

      # Relay busy or unreachable: the row stays pending for a bounded number of attempts.
      retries != [] and attempts < @max_attempts ->
        Data.update!(tenant_id, row, %{push_error: text, push_attempts: attempts})
        %{acc | deferred: acc.deferred + 1}

      errors != [] or retries != [] ->
        Data.update!(tenant_id, row, %{push_status: "error", push_error: text, push_attempts: attempts})
        %{acc | failed: acc.failed + 1}

      true ->
        Data.update!(tenant_id, row, %{
          push_status: "skipped",
          push_error:
            "Das Browser-Push-Abo ist abgelaufen oder ungültig und wurde entfernt (#{gone |> Enum.uniq() |> Enum.join(", ")}). " <>
              "Bitte Push auf dem Gerät aus- und wieder einschalten."
        })

        %{acc | skipped: acc.skipped + 1}
    end
  end

  @doc """
  Sends one encrypted push message. Returns `:ok`, `:gone` (subscription must be removed: 404/410, invalid endpoint
  or keys) or `{:error, german_user_message}`.
  """
  def send_push(subscription, payload, vapid) do
    case push(subscription, payload, vapid) do
      {:gone, _reason} -> :gone
      other -> other
    end
  end

  # Like send_push/3, but a removal carries a short German reason (push service host and HTTP status, never the
  # token) so the stored error tells which service rejected the subscription.
  defp push(subscription, payload, vapid) do
    with {:keys, true} <- {:keys, valid_keys?(subscription.p256dh, subscription.auth)},
         {:endpoint, {:ok, uri}} <- {:endpoint, validate_endpoint(subscription.endpoint)},
         {:keys, {:ok, body}} <- {:keys, encrypt(payload, subscription.p256dh, subscription.auth)} do
      case MetriOwl.ExternalHTTP.request(:post, subscription.endpoint,
             headers: request_headers(uri, vapid),
             body: body,
             mode: :public,
             label: "Push endpoint",
             timeout: @deadline_ms,
             max_body: @max_response
           ) do
        {:ok, %{status: status}} when status in 200..299 ->
          :ok

        {:ok, %{status: status}} when status in [404, 410] ->
          Logger.warning("[worker] Web Push subscription gone: #{uri.host} answered HTTP #{status}")
          {:gone, "#{uri.host}: HTTP #{status}"}

        {:ok, %{status: status}} ->
          Logger.warning("[worker] Web Push rejected: #{uri.host} answered HTTP #{status}")
          {:error, user_message(status)}

        {:error, error} ->
          log_and_fail(error)
      end
    else
      {:keys, _} -> {:gone, "ungültige Schlüssel"}
      {:endpoint, _} -> {:gone, "Push-Adresse nicht öffentlich erreichbar"}
    end
  end

  @doc "Headers of a push request (aes128gcm body, TTL 3600, VAPID authorization)."
  def request_headers(%URI{} = uri, vapid) do
    [
      {"content-type", "application/octet-stream"},
      {"content-encoding", "aes128gcm"},
      {"ttl", Integer.to_string(@ttl)},
      {"urgency", "normal"},
      {"authorization", vapid_authorization(uri, vapid)}
    ]
  end

  defp log_and_fail(error) do
    Logger.warning("[worker] Web Push delivery failed: #{MetriOwl.Notifications.Feedback.raw_message(error)}")
    {:error, user_message(0)}
  end

  @doc "German message stored for a failed push (by HTTP status)."
  def user_message(status) when status in [401, 403],
    do:
      "Web Push wurde vom Push-Dienst abgelehnt. Bitte die VAPID-Konfiguration prüfen bzw. Push auf dem Gerät neu aktivieren."

  def user_message(429),
    do:
      "Der Push-Dienst begrenzt derzeit die Zustellung. MetriOwl versucht neue Benachrichtigungen bei späteren Ereignissen erneut."

  def user_message(status) when status >= 500, do: "Der Push-Dienst ist vorübergehend nicht erreichbar."
  def user_message(_), do: "Web Push konnte an diesen Browser nicht zugestellt werden."

  # ------------------------------------------------------------------------------------------- RFC 8291 / 8292

  @doc """
  Encrypts `payload` for a subscription (RFC 8291, aes128gcm, one record). `p256dh` and `auth` are the browser's
  base64url keys. Options: `:salt` and `:server_keys` (`{public, private}`) for tests.
  """
  def encrypt(payload, p256dh, auth, opts \\ []) do
    with {:ok, ua_public} <- decode64(p256dh),
         {:ok, auth_secret} <- decode64(auth),
         true <- byte_size(ua_public) == 65 and byte_size(auth_secret) >= 16 do
      {as_public, as_private} = Keyword.get_lazy(opts, :server_keys, fn -> :crypto.generate_key(:ecdh, :prime256v1) end)
      salt = Keyword.get_lazy(opts, :salt, fn -> :crypto.strong_rand_bytes(16) end)
      ecdh_secret = :crypto.compute_key(:ecdh, ua_public, as_private, :prime256v1)

      prk_key = hmac(auth_secret, ecdh_secret)
      ikm = hmac(prk_key, "WebPush: info" <> <<0>> <> ua_public <> as_public <> <<1>>)
      prk = hmac(salt, ikm)
      cek = binary_part(hmac(prk, "Content-Encoding: aes128gcm" <> <<0, 1>>), 0, 16)
      nonce = binary_part(hmac(prk, "Content-Encoding: nonce" <> <<0, 1>>), 0, 12)

      {ciphertext, tag} = :crypto.crypto_one_time_aead(:aes_128_gcm, cek, nonce, payload <> <<2>>, <<>>, true)

      {:ok,
       salt <> <<@record_size::unsigned-big-32, byte_size(as_public)::unsigned-8>> <> as_public <> ciphertext <> tag}
    else
      _ -> {:error, :invalid_keys}
    end
  rescue
    _ -> {:error, :invalid_keys}
  end

  @doc "`Authorization: vapid t=<JWT ES256>, k=<public key>` for the endpoint's origin (12 h expiry)."
  def vapid_authorization(%URI{} = uri, %{subject: subject, public_key: public_key, private_key: private_key}) do
    {:ok, public} = decode64(public_key)
    {:ok, private} = decode64(private_key)
    origin = "#{uri.scheme}://#{uri.host}" <> if(uri.port in [80, 443, nil], do: "", else: ":#{uri.port}")

    jwk = JOSE.JWK.from_key({:ECPrivateKey, 1, private, {:namedCurve, {1, 2, 840, 10_045, 3, 1, 7}}, public, nil})

    claims = %{"aud" => origin, "exp" => System.os_time(:second) + 12 * 3600, "sub" => subject}

    {_, token} = jwk |> JOSE.JWT.sign(%{"alg" => "ES256", "typ" => "JWT"}, claims) |> JOSE.JWS.compact()
    "vapid t=#{token}, k=#{public_key}"
  end

  defp hmac(key, data), do: :crypto.mac(:hmac, :sha256, key, data)
  defp b64(value), do: Base.url_encode64(value, padding: false)

  defp decode64(value) when is_binary(value) do
    case Base.url_decode64(String.trim_trailing(value, "="), padding: false) do
      {:ok, decoded} -> {:ok, decoded}
      :error -> {:error, :invalid}
    end
  end

  defp decode64(_), do: {:error, :invalid}

  defp blank_nil(""), do: nil
  defp blank_nil(value), do: value
end
