defmodule MetriOwlWeb.Support.RateLimitTest do
  # Task 4.4: buckets per installation and per app key, 429 with Retry-After; every limit of design.md section 5.
  use MetriOwlWeb.ConnCase, async: false

  import MetriOwl.ProductAnalyticsFixtures, only: [key_fixture: 2]
  import MetriOwl.SupportAPI
  import MetriOwl.SupportFixtures

  alias MetriOwl.Support.{Attachment, Conversation, Message, RateLimit, Storage}
  alias MetriOwl.Tenancy

  @base "/api/v0/support/conversations"

  setup do
    tenant = TestTenants.a()
    app = app_fixture(tenant)
    key = key_fixture(tenant, app).key
    on_exit(fn -> File.rm_rf(Storage.root(tenant.id)) end)
    %{tenant: tenant, app: app, key: key, creds: register(key)}
  end

  defp with_limits(overrides) do
    previous = Application.get_env(:metriowl, RateLimit)
    Application.put_env(:metriowl, RateLimit, overrides)

    on_exit(fn ->
      if previous,
        do: Application.put_env(:metriowl, RateLimit, previous),
        else: Application.delete_env(:metriowl, RateLimit)
    end)
  end

  defp assert_limited(conn) do
    assert %{"error" => "rate_limited", "detail" => _} = json_response(conn, 429)
    assert [retry_after] = get_resp_header(conn, "retry-after")
    assert String.to_integer(retry_after) >= 1
    assert get_resp_header(conn, "cache-control") == ["no-store"]
  end

  test "the limits are those of design.md section 5" do
    assert RateLimit.limit(:conversations) == {5, 86_400_000}
    assert RateLimit.limit(:messages) == {30, 3_600_000}
    assert RateLimit.limit(:attachments) == {20, 86_400_000}
    assert RateLimit.limit(:register) == {600, 60_000}
    assert RateLimit.limit(:state) == {120, 3_600_000}
    assert RateLimit.max_images() == 5
    assert RateLimit.max_image_bytes() == 8_000_000
  end

  test "5 new conversations per day and installation", %{creds: creds, tenant: t, key: key} do
    for _ <- 1..5, do: create_conversation(creds)

    conn = call(:post, @base, creds, %{category: "bug", body: "one too many"})
    assert_limited(conn)
    assert length(Ash.read!(Conversation, Tenancy.system_opts(t.id))) == 5

    # another installation has its own bucket; reading is not limited by this bucket
    assert %{"id" => _} = create_conversation(register(key))
    assert call(:get, @base, creds).status == 200
  end

  test "30 messages per hour and installation: the surplus is not stored", %{creds: creds, tenant: t} do
    id = create_conversation(creds)["id"]

    for n <- 1..30, do: assert(call(:post, "#{@base}/#{id}/messages", creds, %{body: "m#{n}"}).status == 201)

    assert_limited(call(:post, "#{@base}/#{id}/messages", creds, %{body: "m31"}))
    assert length(Ash.read!(Message, Tenancy.system_opts(t.id))) == 31
  end

  test "20 images per day and installation", %{creds: creds, tenant: t} do
    files = fn n -> for _ <- 1..n, do: {"images[]", "a.jpg", "image/jpeg", jpeg_fixture()} end
    id = create_conversation(creds)["id"]
    send = fn n -> call(:post, "#{@base}/#{id}/messages", creds, multipart_body(%{body: "pics"}, files.(n))) end

    for _ <- 1..4, do: assert(send.(5).status == 201)
    assert length(Ash.read!(Attachment, Tenancy.system_opts(t.id))) == 20

    assert_limited(send.(1))
    assert length(Ash.read!(Attachment, Tenancy.system_opts(t.id))) == 20
    # no file of the refused message was written
    assert length(Path.wildcard(Path.join(Storage.root(t.id), "*/*"))) == 20
    # text messages still pass (their own bucket)
    assert call(:post, "#{@base}/#{id}/messages", creds, %{body: "text only"}).status == 201
  end

  test "registrations per app key", %{key: key, tenant: t} do
    # the setup registered one installation already
    with_limits(register: {4, 60_000})

    for n <- 1..3, do: register(key, "bucket-install-0#{n}")
    conn = call(:post, "/api/v0/support/register", %{key: key}, %{installation_id: "bucket-install-04"})
    assert_limited(conn)
    assert [_, _, _, _] = Ash.read!(MetriOwl.Support.SupportInstallation, Tenancy.system_opts(t.id))

    # the bucket belongs to the key: another app's key is not affected
    other = key_fixture(t, app_fixture(t)).key
    assert %{key: ^other} = register(other, "bucket-install-05")
  end

  test "state bucket per installation (used by GET /state)", %{creds: creds} do
    with_limits(state: {2, 3_600_000})
    assert :ok = RateLimit.check(:state, creds.id)
    assert :ok = RateLimit.check(:state, creds.id)
    assert {:error, seconds} = RateLimit.check(:state, creds.id)
    assert seconds >= 1
    assert :ok = RateLimit.check(:state, "someone-else-0001")
  end

  test "a refused call counts nothing and buckets are separate" do
    with_limits(conversations: {2, 60_000}, messages: {2, 60_000})
    key = "bucket-test-#{System.unique_integer([:positive])}"

    assert :ok = RateLimit.check(:conversations, key, 2)
    assert {:error, _} = RateLimit.check(:conversations, key, 1)
    assert :ok = RateLimit.check(:messages, key, 1)
    assert {:error, _} = RateLimit.check(:messages, key, 2)
    assert :ok = RateLimit.check(:messages, key, 1)
  end

  test "blocked installations pass the same limits", %{creds: creds, tenant: t, app: app} do
    inst = MetriOwl.Support.Installations.find(t.id, app.id, creds.id)

    inst
    |> Ash.Changeset.for_update(:update, %{blocked_at: DateTime.utc_now()}, Tenancy.system_opts(t.id))
    |> Ash.update!()

    for _ <- 1..5, do: assert(call(:post, @base, creds, %{category: "bug", body: "x"}).status == 201)
    assert_limited(call(:post, @base, creds, %{category: "bug", body: "x"}))
  end
end
