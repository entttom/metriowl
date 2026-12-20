defmodule MetriOwl.Notifications.DevicePushTest do
  @moduledoc """
  Push to devices of the MetriOwl apps (`add-mobile-app-foundation`, spec `mobile/device-push`): the push target of a
  device, the sender key of the workspace, messages after the personal settings, encryption for the device only,
  urgency as the only open hint, amounts only with financial access, refresh signals and their bundling, error
  handling, the end of a session and the separation of workspaces. HTTP is stubbed; the tests decrypt what the relay
  would receive with the device's own key.
  """
  use MetriOwlWeb.ConnCase, async: false

  require Ash.Query

  import MetriOwl.Fixtures.AuthDevices
  import MetriOwl.Fixtures.Notifications

  alias MetriOwl.Auth.OAuth.Devices

  alias MetriOwl.Notifications.{
    DevicePush,
    Notification,
    NotificationPreference,
    PushSubscription,
    Signals,
    WebPush
  }

  @relay "https://push.metriowl.com"

  setup do
    tenant = TestTenants.a()
    editor = user_fixture(tenant, role: "editor")
    {:ok, recorder} = Agent.start_link(fn -> [] end)
    %{tenant: tenant, other: TestTenants.b(), admin: TestTenants.admin(tenant), editor: editor, recorder: recorder}
  end

  # A device key pair as the app would create it.
  defp device_keys do
    {public, private} = :crypto.generate_key(:ecdh, :prime256v1)
    auth = :crypto.strong_rand_bytes(16)

    %{
      p256dh: Base.url_encode64(public, padding: false),
      auth: Base.url_encode64(auth, padding: false),
      public: public,
      private: private,
      secret: auth
    }
  end

  defp address, do: "#{@relay}/v1/push/v1.k1.#{Base.url_encode64(:crypto.strong_rand_bytes(24), padding: false)}"

  defp register(tenant, user, opts \\ []) do
    device = sign_in_device(tenant, user, Keyword.take(opts, [:name]))
    keys = device_keys()
    endpoint = address()
    signal = if opts[:topics], do: address()

    {:ok, _} =
      DevicePush.set_target(device.actor, %{
        "endpoint" => endpoint,
        "p256dh" => keys.p256dh,
        "auth" => keys.auth,
        "signalEndpoint" => signal,
        "signalTopics" => opts[:topics] || []
      })

    Map.merge(device, %{keys: keys, endpoint: endpoint, signal: signal})
  end

  # Records every request to the relay and answers with `status`.
  defp stub_relay(recorder, status \\ 201) do
    Req.Test.stub(MetriOwl.ExternalHTTP, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      url = "#{conn.scheme}://#{conn.host}#{conn.request_path}"
      Agent.update(recorder, &(&1 ++ [%{url: url, headers: conn.req_headers, body: body}]))
      Plug.Conn.send_resp(conn, status, "")
    end)
  end

  defp requests(recorder), do: Agent.get(recorder, & &1)
  defp header(request, name), do: request.headers |> List.keyfind(name, 0) |> elem(1)

  # RFC 8291 decryption with the device's private key and auth secret.
  defp decrypt(body, keys) do
    <<salt::binary-16, _rs::unsigned-big-32, idlen::unsigned-8, rest::binary>> = body
    <<as_public::binary-size(^idlen), ciphertext::binary>> = rest
    ecdh = :crypto.compute_key(:ecdh, as_public, keys.private, :prime256v1)
    hmac = fn key, data -> :crypto.mac(:hmac, :sha256, key, data) end
    prk_key = hmac.(keys.secret, ecdh)
    ikm = hmac.(prk_key, "WebPush: info" <> <<0>> <> keys.public <> as_public <> <<1>>)
    prk = hmac.(salt, ikm)
    cek = binary_part(hmac.(prk, "Content-Encoding: aes128gcm" <> <<0, 1>>), 0, 16)
    nonce = binary_part(hmac.(prk, "Content-Encoding: nonce" <> <<0, 1>>), 0, 12)
    size = byte_size(ciphertext) - 16
    <<data::binary-size(^size), tag::binary-16>> = ciphertext
    plain = :crypto.crypto_one_time_aead(:aes_128_gcm, cek, nonce, data, <<>>, tag, false)
    trimmed = String.trim_trailing(plain, <<0>>)
    trimmed |> binary_part(0, byte_size(trimmed) - 1) |> Jason.decode!()
  end

  defp reload(tenant, row), do: Ash.get!(Notification, row.id, MetriOwl.Tenancy.system_opts(tenant.id))

  defp subscriptions(tenant),
    do: PushSubscription |> Ash.Query.filter(kind == "device") |> Ash.read!(MetriOwl.Tenancy.system_opts(tenant.id))

  defp push_enabled?(tenant, user) do
    NotificationPreference
    |> Ash.Query.filter(user_id == ^user.id)
    |> Ash.read_one!(MetriOwl.Tenancy.system_opts(tenant.id))
    |> Map.get(:push_enabled)
  end

  # ------------------------------------------------------------------------------------------- target

  describe "push target of a device" do
    test "registering over REST stores it and turns personal push on", %{tenant: t, editor: editor} do
      device = sign_in_device(t, editor)
      keys = device_keys()

      body =
        build_conn()
        |> device_headers(device.access_token)
        |> put_req_header("content-type", "application/json")
        |> put(
          "/api/v1/devices/self/push",
          Jason.encode!(%{endpoint: address(), p256dh: keys.p256dh, auth: keys.auth, signalTopics: []})
        )
        |> json_response(200)

      assert String.starts_with?(body["data"]["endpoint"], @relay)
      assert [%{kind: "device", platform: "ios"}] = subscriptions(t)
      assert push_enabled?(t, editor)
    end

    test "an address outside the relay is a 422 and nothing is stored", %{tenant: t, editor: editor} do
      device = sign_in_device(t, editor)
      keys = device_keys()

      for endpoint <- ["https://evil.example.com/v1/push/x", "#{@relay}.evil.com/x", "http://push.metriowl.com/v1/x"] do
        assert %{"error" => "validation_failed"} =
                 build_conn()
                 |> device_headers(device.access_token)
                 |> put_req_header("content-type", "application/json")
                 |> put(
                   "/api/v1/devices/self/push",
                   Jason.encode!(%{endpoint: endpoint, p256dh: keys.p256dh, auth: keys.auth})
                 )
                 |> json_response(422)
      end

      assert subscriptions(t) == []
    end

    test "a new target replaces the old one", %{tenant: t, editor: editor} do
      device = register(t, editor)
      keys = device_keys()
      endpoint = address()

      {:ok, _} =
        DevicePush.set_target(device.actor, %{"endpoint" => endpoint, "p256dh" => keys.p256dh, "auth" => keys.auth})

      assert [%{endpoint: ^endpoint}] = subscriptions(t)
    end

    test "an address of another person's signed-in device cannot be taken over", %{
      tenant: t,
      editor: editor,
      admin: admin
    } do
      mine = register(t, editor)
      other = sign_in_device(t, admin, name: "Other phone")
      keys = device_keys()
      takeover = %{"endpoint" => mine.endpoint, "p256dh" => keys.p256dh, "auth" => keys.auth}

      assert {:error, {:status, 409, "conflict", %MetriOwl.UserError{}}} = DevicePush.set_target(other.actor, takeover)

      assert %{"error" => "conflict"} =
               build_conn()
               |> device_headers(other.access_token)
               |> put_req_header("content-type", "application/json")
               |> put("/api/v1/devices/self/push", Jason.encode!(takeover))
               |> json_response(409)

      assert [%{device_id: device_id, p256dh: p256dh}] = subscriptions(t)
      assert device_id == mine.device_id and p256dh == mine.keys.p256dh

      # The same person's second device may reuse the address: it replaces the first target.
      second = sign_in_device(t, editor, name: "Second phone")
      assert {:ok, _} = DevicePush.set_target(second.actor, takeover)
      assert [%{device_id: device_id}] = subscriptions(t)
      assert device_id == second.device_id

      # A row left behind by an ended session does not block the other person.
      MetriOwl.Repo.query!(
        "UPDATE oauth_grants SET revoked_at = now() AT TIME ZONE 'utc' WHERE tenant_id = $1 AND user_id = $2",
        [t.id, editor.id]
      )

      assert {:ok, _} = DevicePush.set_target(other.actor, takeover)
      assert [%{device_id: device_id}] = subscriptions(t)
      assert device_id == other.device_id
    end

    test "an API token cannot register a target", %{tenant: t, admin: admin} do
      token = MetriOwl.PublicFixtures.full_token(t, admin)
      keys = device_keys()

      assert %{"error" => "forbidden"} =
               build_conn()
               |> MetriOwl.PublicFixtures.api_headers(t, token)
               |> put_req_header("content-type", "application/json")
               |> put(
                 "/api/v1/devices/self/push",
                 Jason.encode!(%{endpoint: address(), p256dh: keys.p256dh, auth: keys.auth})
               )
               |> json_response(403)
    end
  end

  describe "sender key of the workspace" do
    test "created on first use, the same for every device, private part never returned", %{tenant: t, editor: editor} do
      first = DevicePush.public_key(t.id)
      assert first == DevicePush.public_key(t.id)
      assert first != DevicePush.public_key(TestTenants.b().id)

      device = sign_in_device(t, editor)
      body = build_conn() |> device_headers(device.access_token) |> get("/api/v1/devices/self") |> json_response(200)
      assert body["data"]["push"]["senderKey"] == first
      refute Jason.encode!(body) =~ "private"
    end

    test "rotating the Web Push keys keeps the device targets", %{tenant: t, admin: admin, editor: editor} do
      register(t, editor)
      {:ok, _} = WebPush.generate(MetriOwl.Fixtures.actor(t, admin), "mailto:ops@example.com")
      {:ok, _} = WebPush.generate(MetriOwl.Fixtures.actor(t, admin), "mailto:ops@example.com")
      assert [_] = subscriptions(t)
      assert push_enabled?(t, editor)
    end
  end

  # ------------------------------------------------------------------------------------------- messages

  describe "messages" do
    test "an assignment reaches the device encrypted, with ids, urgency high and an opaque topic",
         %{tenant: t, editor: editor, recorder: recorder} do
      app = app_fixture(t)
      review = review_fixture(t, app)
      device = register(t, editor)
      stub_relay(recorder)

      row =
        notification_fixture(t, editor, %{
          type: "assigned",
          review_id: review.id,
          app_id: app.id,
          push_status: "pending"
        })

      assert %{sent: 1} = WebPush.process_pending(t.id)
      assert reload(t, row).push_status == "sent"

      [request] = requests(recorder)
      assert request.url == device.endpoint
      assert header(request, "urgency") == "high"
      assert header(request, "ttl") == "86400"
      # The plug adapter of Req.Test drops Content-Encoding; the body itself proves aes128gcm (decrypted below).
      assert header(request, "authorization") =~ "vapid t="
      assert header(request, "authorization") =~ "k=#{DevicePush.public_key(t.id)}"
      refute header(request, "topic") =~ "assigned"
      assert byte_size(header(request, "topic")) == 32
      refute request.body =~ "Title"

      payload = decrypt(request.body, device.keys)
      assert %{"reviewId" => review_id, "appId" => app_id, "type" => "assigned", "class" => "action"} = payload
      assert review_id == review.id and app_id == app.id
      assert payload["title"] == "Title" and payload["id"] == row.id
    end

    test "a report goes out with urgency low", %{tenant: t, editor: editor, recorder: recorder} do
      register(t, editor)
      matrix_cell(t, editor, "report", "push", true)
      stub_relay(recorder)
      notification_fixture(t, editor, %{type: "report", push_status: "pending"})
      WebPush.process_pending(t.id)
      assert [request] = requests(recorder)
      assert header(request, "urgency") == "low"
      assert header(request, "ttl") == "3600"
    end

    test "a long text is shortened and stays readable", %{tenant: t, editor: editor, recorder: recorder} do
      device = register(t, editor)
      stub_relay(recorder)

      notification_fixture(t, editor, %{
        type: "mention",
        body: String.duplicate("ä long text ", 1000),
        push_status: "pending"
      })

      WebPush.process_pending(t.id)

      [request] = requests(recorder)
      payload = decrypt(request.body, device.keys)
      assert byte_size(Jason.encode!(payload)) <= DevicePush.max_payload()
      assert String.ends_with?(payload["body"], "…")
    end

    test "a very long title is shortened too and the message still goes out", %{
      tenant: t,
      editor: editor,
      recorder: recorder
    } do
      device = register(t, editor)
      stub_relay(recorder)

      row =
        notification_fixture(t, editor, %{
          type: "mention",
          title: String.duplicate("Überlanger Titel ", 400),
          body: "Short text",
          push_status: "pending"
        })

      assert %{sent: 1} = WebPush.process_pending(t.id)
      assert reload(t, row).push_status == "sent"

      [request] = requests(recorder)
      payload = decrypt(request.body, device.keys)
      assert byte_size(Jason.encode!(payload)) <= DevicePush.max_payload()
      assert String.starts_with?(payload["title"], "Überlanger Titel")
      assert String.ends_with?(payload["title"], "…")
      assert payload["body"] == ""
    end

    test "push switched off for the event: nothing to the device, the entry stays", %{
      tenant: t,
      editor: editor,
      recorder: recorder
    } do
      register(t, editor)
      matrix_cell(t, editor, "assigned", "push", false)
      stub_relay(recorder)
      row = notification_fixture(t, editor, %{type: "assigned", push_status: "pending"})

      WebPush.process_pending(t.id)
      assert requests(recorder) == []
      assert reload(t, row).push_status == "skipped"
    end

    test "quiet hours hold a hint back", %{tenant: t, editor: editor, recorder: recorder} do
      register(t, editor)

      NotificationPreference
      |> Ash.Query.filter(user_id == ^editor.id)
      |> Ash.read_one!(MetriOwl.Tenancy.system_opts(t.id))
      |> Ash.Changeset.for_update(:update, %{
        quiet_hours_enabled: true,
        quiet_start: "00:00",
        quiet_end: "23:59",
        timezone: "Etc/UTC"
      })
      |> Ash.update!(MetriOwl.Tenancy.system_opts(t.id))

      stub_relay(recorder)
      row = notification_fixture(t, editor, %{type: "mention", push_status: "pending"})

      assert %{deferred: 1} = WebPush.process_pending(t.id, 30)
      assert requests(recorder) == []
      assert reload(t, row).push_status == "pending"
    end

    test "over the hourly budget the device gets one summary", %{tenant: t, editor: editor, recorder: recorder} do
      device = register(t, editor)
      stub_relay(recorder)

      matrix_cell(t, editor, "new_review", "push", true)

      for _ <- 1..(MetriOwl.Notifications.Throttle.hourly_budget() + 3),
          do: notification_fixture(t, editor, %{type: "new_review", push_status: "pending"})

      WebPush.process_pending(t.id, 100)

      payloads = Enum.map(requests(recorder), &decrypt(&1.body, device.keys))
      assert Enum.count(payloads, &(&1["type"] == "new_review")) == MetriOwl.Notifications.Throttle.hourly_budget()
      assert [%{"type" => "summary", "badge" => 0}] = Enum.filter(payloads, &(&1["type"] == "summary"))
    end

    test "every message carries the count of unread action notifications for the app icon",
         %{tenant: t, editor: editor, recorder: recorder} do
      device = register(t, editor)
      stub_relay(recorder)
      # Counted: unread actions. Not counted: a read action and an unread hint.
      notification_fixture(t, editor, %{type: "mention"})
      notification_fixture(t, editor, %{type: "mention", read_at: DateTime.utc_now()})
      notification_fixture(t, editor, %{type: "new_review"})
      notification_fixture(t, editor, %{type: "assigned", push_status: "pending"})

      assert %{sent: 1} = WebPush.process_pending(t.id)
      [request] = requests(recorder)
      assert %{"type" => "assigned", "badge" => 2} = decrypt(request.body, device.keys)
    end

    test "an action whose inbox entry is switched off does not count", %{tenant: t, editor: editor, recorder: recorder} do
      device = register(t, editor)
      matrix_cell(t, editor, "mention", "web", false)
      stub_relay(recorder)
      notification_fixture(t, editor, %{type: "mention"})
      notification_fixture(t, editor, %{type: "assigned", push_status: "pending"})

      WebPush.process_pending(t.id)
      [request] = requests(recorder)
      assert decrypt(request.body, device.keys)["badge"] == 1
    end

    test "with the inbox switched off the count is 0", %{tenant: t, editor: editor, recorder: recorder} do
      preferences_fixture(t, editor, %{web_enabled: false})
      device = register(t, editor)
      stub_relay(recorder)
      notification_fixture(t, editor, %{type: "assigned", push_status: "pending"})

      WebPush.process_pending(t.id)
      [request] = requests(recorder)
      assert decrypt(request.body, device.keys)["badge"] == 0
    end

    test "the count belongs to the recipient", %{tenant: t, editor: editor, admin: admin, recorder: recorder} do
      device = register(t, editor)
      stub_relay(recorder)
      notification_fixture(t, admin, %{type: "mention"})
      notification_fixture(t, editor, %{type: "assigned", push_status: "pending"})

      WebPush.process_pending(t.id)
      [request] = requests(recorder)
      assert decrypt(request.body, device.keys)["badge"] == 1
    end

    test "a sales alert without financial access carries no amounts", %{tenant: t, editor: editor, recorder: recorder} do
      device = register(t, editor)
      matrix_cell(t, editor, "sales_alert", "push", true)
      stub_relay(recorder)

      notification_fixture(t, editor, %{
        type: "sales_alert",
        title: "Umsatz 1.234 €",
        body: "Minus 567 €",
        push_status: "pending"
      })

      WebPush.process_pending(t.id)
      [request] = requests(recorder)
      payload = decrypt(request.body, device.keys)
      refute payload["title"] =~ "1.234"
      assert payload["body"] == ""
    end
  end

  describe "error handling" do
    test "410 removes the target and does not try again", %{tenant: t, editor: editor, recorder: recorder} do
      register(t, editor)
      stub_relay(recorder, 410)
      row = notification_fixture(t, editor, %{type: "mention", push_status: "pending"})

      assert %{skipped: 1} = WebPush.process_pending(t.id)
      assert subscriptions(t) == []
      assert reload(t, row).push_status == "skipped"
    end

    test "an unreachable relay is retried, then the error shows at the entry", %{
      tenant: t,
      editor: editor,
      recorder: recorder
    } do
      register(t, editor)
      stub_relay(recorder, 503)
      row = notification_fixture(t, editor, %{type: "mention", push_status: "pending"})

      assert %{deferred: 1} = WebPush.process_pending(t.id)
      assert %{push_status: "pending", push_attempts: 1} = reload(t, row)

      # Waits before the next attempt.
      assert %{deferred: 1} = WebPush.process_pending(t.id)
      assert length(requests(recorder)) == 1

      for minutes <- [2, 3] do
        Notification
        |> Ash.Query.filter(id == ^row.id)
        |> Ash.bulk_update!(
          :update,
          %{updated_at: DateTime.add(DateTime.utc_now(), -minutes * 60, :second)},
          MetriOwl.Tenancy.system_opts(t.id) ++ [strategy: [:atomic, :stream]]
        )

        WebPush.process_pending(t.id)
      end

      assert %{push_status: "error", push_attempts: 3, push_error: error} = reload(t, row)
      assert error =~ "Push-Relay"
      assert length(requests(recorder)) == 3
      assert [_] = subscriptions(t)
    end

    test "a removed device gets nothing any more", %{tenant: t, admin: admin, editor: editor, recorder: recorder} do
      device = register(t, editor, topics: ["reviews"])
      :ok = Devices.remove(MetriOwl.Fixtures.actor(t, admin), device.device_id)
      assert subscriptions(t) == []

      stub_relay(recorder)
      notification_fixture(t, editor, %{type: "mention", push_status: "pending"})
      Signals.touch(t.id, "reviews")
      WebPush.process_pending(t.id)
      DevicePush.process_signals(t.id)
      assert requests(recorder) == []
    end

    test "every end of a session removes the target", %{tenant: t, admin: admin, editor: editor} do
      device = register(t, editor)
      :ok = Devices.sign_out(device.actor)
      assert subscriptions(t) == []

      register(t, editor)
      :ok = Devices.set_enabled(MetriOwl.Fixtures.actor(t, admin), false)
      assert subscriptions(t) == []
    end
  end

  describe "separation and demo" do
    test "an event in workspace B reaches no device of workspace A", %{
      tenant: t,
      other: other,
      editor: editor,
      recorder: recorder
    } do
      register(t, editor, topics: ["reviews"])
      b_user = user_fixture(other, role: "editor")
      stub_relay(recorder)

      notification_fixture(other, b_user, %{type: "mention", push_status: "pending"})
      Signals.touch(other.id, "reviews")
      WebPush.process_pending(other.id)
      DevicePush.process_signals(other.id)
      WebPush.process_pending(t.id)
      DevicePush.process_signals(t.id)

      assert requests(recorder) == []
    end

    test "demo mode sends nothing to the relay", %{tenant: t, editor: editor, recorder: recorder} do
      register(t, editor, topics: ["reviews"])
      Application.put_env(:metriowl, :demo_mode, true)
      on_exit(fn -> Application.put_env(:metriowl, :demo_mode, false) end)
      stub_relay(recorder)

      notification_fixture(t, editor, %{type: "mention", push_status: "pending"})
      Signals.touch(t.id, "reviews")
      MetriOwl.Notifications.Delivery.run_tenant(t.id)
      WebPush.process_pending(t.id)
      DevicePush.process_signals(t.id)

      assert requests(recorder) == []
      refute "device-push" in MetriOwl.Public.Meta.capabilities()
    end
  end

  describe "notification settings page" do
    test "lists the devices with push next to the browser controls", %{tenant: t, editor: editor, other: other} do
      device = register(t, editor, name: "Editor Phone")
      {:ok, view, html} = Phoenix.LiveViewTest.live(log_in_user(build_conn(), t, editor), "/notification-settings")
      assert html =~ "Editor Phone"
      assert Phoenix.LiveViewTest.has_element?(view, "#push-device-#{device.device_id}")

      other_user = user_fixture(other, role: "editor")

      {:ok, _view, html} =
        Phoenix.LiveViewTest.live(log_in_user(build_conn(), other, other_user), "/notification-settings")

      refute html =~ "Editor Phone"
    end
  end

  # ------------------------------------------------------------------------------------------- signals

  describe "refresh signals" do
    test "a touched topic sends one empty request to the signal address", %{tenant: t, admin: admin, recorder: recorder} do
      device = register(t, admin, topics: ["sales", "reviews"])
      stub_relay(recorder)

      :ok = Signals.touch(t.id, "sales")
      assert %{sent: 1} = DevicePush.process_signals(t.id)

      assert [request] = requests(recorder)
      assert request.url == device.signal
      assert request.body == ""
      assert header(request, "authorization") =~ "vapid t="
    end

    test "a topic the device did not subscribe sends nothing", %{tenant: t, admin: admin, recorder: recorder} do
      register(t, admin, topics: ["sales"])
      stub_relay(recorder)
      :ok = Signals.touch(t.id, "support")
      assert %{sent: 0} = DevicePush.process_signals(t.id)
      assert requests(recorder) == []
    end

    test "no signal for an app without access, sales only with financial access", %{tenant: t, recorder: recorder} do
      viewer = user_fixture(t, role: "viewer", access_all_apps: false)
      app = app_fixture(t)
      register(t, viewer, topics: ["reviews", "sales"])
      stub_relay(recorder)

      :ok = Signals.touch(t.id, "reviews", app_id: app.id)
      :ok = Signals.touch(t.id, "sales")
      assert %{sent: 0} = DevicePush.process_signals(t.id)
    end

    test "many changes within 15 minutes make one signal, the next comes after the window", %{
      tenant: t,
      admin: admin,
      recorder: recorder
    } do
      register(t, admin, topics: ["reviews"])
      stub_relay(recorder)
      now = DateTime.utc_now()

      for _ <- 1..20, do: Signals.touch(t.id, "reviews")
      assert %{sent: 1} = DevicePush.process_signals(t.id, now)

      Signals.touch(t.id, "reviews")
      assert %{sent: 0} = DevicePush.process_signals(t.id, DateTime.add(now, 10 * 60, :second))
      assert %{sent: 1} = DevicePush.process_signals(t.id, DateTime.add(now, 15 * 60, :second))
      assert length(requests(recorder)) == 2
    end

    test "signals ignore quiet hours and budget and leave the inbox alone", %{
      tenant: t,
      admin: admin,
      recorder: recorder
    } do
      register(t, admin, topics: ["reviews"])

      NotificationPreference
      |> Ash.Query.filter(user_id == ^admin.id)
      |> Ash.read_one!(MetriOwl.Tenancy.system_opts(t.id))
      |> Ash.Changeset.for_update(:update, %{
        push_enabled: false,
        quiet_hours_enabled: true,
        quiet_start: "00:00",
        quiet_end: "23:59"
      })
      |> Ash.update!(MetriOwl.Tenancy.system_opts(t.id))

      before = Notification |> Ash.read!(MetriOwl.Tenancy.system_opts(t.id)) |> length()
      stub_relay(recorder)
      Signals.touch(t.id, "reviews")
      assert %{sent: 1} = DevicePush.process_signals(t.id)
      assert Notification |> Ash.read!(MetriOwl.Tenancy.system_opts(t.id)) |> length() == before
    end
  end
end
