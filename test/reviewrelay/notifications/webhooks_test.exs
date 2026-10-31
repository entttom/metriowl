defmodule ReviewRelay.Notifications.WebhooksTest do
  use ReviewRelay.DataCase, async: false

  require Ash.Query
  alias ReviewRelay.Notifications.{WebhookDelivery, WebhookEndpoint, Webhooks}

  setup do
    ReviewRelay.TestDNS.reset()
    tenant = TestTenants.a()
    admin = TestTenants.admin(tenant)
    %{tenant: tenant, admin: admin, actor: actor(tenant, admin)}
  end

  defp deliveries(tenant),
    do: WebhookDelivery |> Ash.Query.sort(created_at: :asc) |> Ash.read!(ReviewRelay.Tenancy.system_opts(tenant.id))

  defp denied?({:ok, []}), do: true
  defp denied?({:error, %Ash.Error.Forbidden{}}), do: true
  defp denied?(_), do: false

  defp audit_events(tenant, event) do
    ReviewRelay.Accounts.AuditLog
    |> Ash.Query.filter(event == ^event)
    |> Ash.read!(ReviewRelay.Tenancy.system_opts(tenant.id))
  end

  test "saveWebhookEndpoint: required fields, known events, generated secret shown once, encrypted storage", %{
    tenant: tenant,
    actor: actor
  } do
    assert {:error, %{de: "Name und Webhook-URL sind erforderlich."}} =
             Webhooks.save_endpoint(actor, %{name: "", url: "https://hooks.example.com/x", events: ["*"]})

    assert {:error, %{de: "Bitte mindestens ein Ereignis auswählen."}} =
             Webhooks.save_endpoint(actor, %{name: "Hook", url: "https://hooks.example.com/x", events: ["nope"]})

    assert {:error, _} =
             Webhooks.save_endpoint(actor, %{name: "Hook", url: "https://localhost/x", events: ["review.created"]})

    assert {:ok, %{id: id, secret: secret}} =
             Webhooks.save_endpoint(actor, %{
               name: " Hook ",
               url: "https://hooks.example.com/x",
               events: ["review.created", "review.created", "bogus"]
             })

    assert is_binary(secret) and byte_size(secret) >= 40
    endpoint = Ash.get!(WebhookEndpoint, id, ReviewRelay.Tenancy.system_opts(tenant.id))
    assert endpoint.name == "Hook"
    assert Jason.decode!(endpoint.events_json) == ["review.created"]
    assert String.starts_with?(endpoint.url_encrypted, "v2t.")
    assert {:ok, ^secret} = ReviewRelay.Crypto.decrypt_secret(tenant.id, endpoint.secret_encrypted)
    assert [_] = audit_events(tenant, "webhook.created")

    # Update with a blank secret keeps it; an explicit secret replaces it and is returned.
    assert {:ok, %{secret: nil}} =
             Webhooks.save_endpoint(actor, %{
               id: id,
               name: "Hook",
               url: "https://hooks.example.com/y",
               events: ["*"],
               secret: ""
             })

    endpoint = Ash.get!(WebhookEndpoint, id, ReviewRelay.Tenancy.system_opts(tenant.id))
    assert {:ok, ^secret} = ReviewRelay.Crypto.decrypt_secret(tenant.id, endpoint.secret_encrypted)
    assert [_] = audit_events(tenant, "webhook.updated")

    assert :ok = Webhooks.delete_endpoint(actor, id)
    assert [_] = audit_events(tenant, "webhook.deleted")
  end

  test "webhook endpoints are admin-only and tenant-scoped", %{tenant: tenant} do
    editor = user_fixture(tenant, %{role: "editor"})

    assert {:error, %Ash.Error.Forbidden{}} =
             WebhookEndpoint
             |> Ash.Changeset.for_create(
               :save,
               %{name: "Hook", url: "https://hooks.example.com/x", events: ["*"]},
               ReviewRelay.Tenancy.opts(actor(tenant, editor))
             )
             |> Ash.create()

    {:ok, %{id: id}} =
      Webhooks.save_endpoint(actor(tenant, TestTenants.admin(tenant)), %{
        name: "Hook",
        url: "https://hooks.example.com/x",
        events: ["*"]
      })

    other = TestTenants.b()
    admin_b = actor(other, TestTenants.admin(other))

    # An admin of tenant B querying tenant A's schema sees nothing (policies filter), nor does an editor of A.
    assert denied?(Ash.read(WebhookEndpoint, actor: admin_b, tenant: ReviewRelay.Tenancy.prefix(tenant.id)))
    assert {:ok, []} = Ash.read(WebhookEndpoint, ReviewRelay.Tenancy.opts(admin_b))
    assert denied?(Ash.read(WebhookEndpoint, ReviewRelay.Tenancy.opts(actor(tenant, editor))))
    assert id
  end

  test "processWebhookDeliveries: signed POST with event headers; failures back off and die after 5 attempts", %{
    tenant: tenant,
    actor: actor
  } do
    {:ok, %{secret: secret}} =
      Webhooks.save_endpoint(actor, %{name: "Hook", url: "https://hooks.example.com/x", events: ["review.created"]})

    assert Webhooks.emit(tenant.id, "review.created", %{id: "r1"}, entity_type: "review", entity_id: "r1") == 1
    assert Webhooks.emit(tenant.id, "incident.created", %{id: "i1"}) == 0

    test_pid = self()

    Req.Test.stub(ReviewRelay.ExternalHTTP, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      send(test_pid, {:webhook, conn.req_headers, body})
      Plug.Conn.send_resp(conn, 200, "ok")
    end)

    assert %{sent: 1, failed: 0, dead: 0} = Webhooks.process_deliveries(tenant.id, 25)
    assert_receive {:webhook, headers, body}
    headers = Map.new(headers)
    assert headers["x-reviewrelay-event"] == "review.created"
    assert headers["x-reviewrelay-signature"] == Webhooks.signature(secret, body)
    assert headers["user-agent"] == "ReviewRelay-Webhooks/1"
    assert %{"event" => "review.created", "occurredAt" => _, "data" => %{"id" => "r1"}} = Jason.decode!(body)
    [delivery] = deliveries(tenant)
    assert headers["x-reviewrelay-delivery"] == delivery.id
    assert delivery.status == "sent" and delivery.attempts == 1

    Webhooks.emit(tenant.id, "review.created", %{id: "r2"})
    Req.Test.stub(ReviewRelay.ExternalHTTP, fn conn -> Plug.Conn.send_resp(conn, 500, "boom <b>") end)
    assert %{failed: 1} = Webhooks.process_deliveries(tenant.id, 25)
    failed = tenant |> deliveries() |> Enum.find(&(&1.status == "error"))
    assert failed.attempts == 1
    assert failed.error =~ "HTTP 500"
    delay = DateTime.diff(failed.next_attempt_at, DateTime.utc_now(), :second)
    assert delay > 100 and delay <= 120

    # Not due yet: nothing is sent.
    assert %{sent: 0, failed: 0, dead: 0} = Webhooks.process_deliveries(tenant.id, 25)

    failed
    |> Ash.Changeset.for_update(:update, %{attempts: 4, next_attempt_at: DateTime.add(DateTime.utc_now(), -1)})
    |> Ash.update!(ReviewRelay.Tenancy.system_opts(tenant.id))

    assert %{dead: 1} = Webhooks.process_deliveries(tenant.id, 25)
    dead = tenant |> deliveries() |> Enum.find(&(&1.id == failed.id))
    assert dead.status == "dead" and dead.attempts == 5 and is_nil(dead.next_attempt_at)

    endpoint = WebhookEndpoint |> Ash.read_one!(ReviewRelay.Tenancy.system_opts(tenant.id))
    assert endpoint.failure_count == 2
  end

  test "processWebhookEventBridge queues review.created once per endpoint (imported reviews skipped)", %{
    tenant: tenant,
    actor: actor
  } do
    app = app_fixture(tenant)
    review = review_fixture(tenant, app)
    _imported = review_fixture(tenant, app, %{status: "imported"})

    {:ok, _} =
      Webhooks.save_endpoint(actor, %{name: "All", url: "https://hooks.example.com/x", events: ["*"]})

    {:ok, _} =
      Webhooks.save_endpoint(actor, %{
        name: "Other app",
        url: "https://hooks.example.com/y",
        events: ["*"],
        app_id: app_fixture(tenant).id
      })

    assert %{queued: 1} = Webhooks.process_bridge(tenant.id)
    assert %{queued: 0} = Webhooks.process_bridge(tenant.id)
    [delivery] = deliveries(tenant)
    assert delivery.event == "review.created"
    assert delivery.entity_id == review.id
    assert %{"data" => %{"id" => id, "rating" => 2}} = Jason.decode!(delivery.payload_json)
    assert id == review.id
  end
end
