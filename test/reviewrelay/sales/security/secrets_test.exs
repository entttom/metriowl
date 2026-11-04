defmodule ReviewRelay.Sales.Security.SecretsTest do
  @moduledoc """
  QA: private key, JWT, signed download URLs, vendor number and upstream bodies never end up in `last_error`, audit
  details, logs or user messages; missing or broken credentials give friendly errors instead of crashes.
  """
  use ReviewRelay.DataCase, async: false

  import Ecto.Query, only: [from: 2]
  import ExUnit.CaptureLog
  import ReviewRelay.SalesAppleFixtures

  alias ReviewRelay.{Repo, SalesFixtures, Tenancy}
  alias ReviewRelay.Sales.Apple.Client
  alias ReviewRelay.Sales.{SalesSource, Sources, Sync}

  @today ~D[2026-11-04]
  @upstream_secret "UPSTREAM-BODY-SECRET-0xDEADBEEF"

  setup do
    tenant = TestTenants.a()
    Client.reset_rate()
    Map.put(setup_source(tenant, %{history_from: ~D[2026-11-01]}), :tenant, tenant)
  end

  defp sys(tenant), do: Tenancy.system_opts(tenant.id)

  defp everything_stored(tenant) do
    source = Ash.read!(SalesSource, sys(tenant))
    imports = Ash.read!(ReviewRelay.Sales.SalesImport, sys(tenant))
    audit = Ash.read!(ReviewRelay.Accounts.AuditLog, sys(tenant))
    inspect({source, imports, audit}, limit: :infinity, printable_limit: :infinity)
  end

  test "an Apple error body, the bearer token and the key never reach last_error, imports, audit or logs", %{
    tenant: tenant,
    source: source,
    connection: connection
  } do
    {:ok, pem} = ReviewRelay.Crypto.decrypt_secret(tenant.id, connection.private_key_encrypted)
    test_pid = self()

    stub_apple(fn %{auth: auth} ->
      send(test_pid, {:token, auth})
      {:json, 401, %{errors: [%{code: "NOT_AUTHORIZED", detail: @upstream_secret <> " " <> to_string(auth)}]}}
    end)

    log =
      capture_log(fn ->
        Sync.pass(tenant.id, today: @today, skip_analysis: true, force: true)
      end)

    assert_received {:token, "Bearer " <> jwt}
    stored = everything_stored(tenant)

    for text <- [log, stored] do
      refute text =~ @upstream_secret
      refute text =~ jwt
      refute text =~ "BEGIN PRIVATE KEY"
      refute text =~ String.slice(pem, 40, 60)
    end

    source = Ash.get!(SalesSource, source.id, sys(tenant))
    assert source.status == "attention"
    assert is_binary(source.last_error) and not (source.last_error =~ "Bearer")
  end

  test "a connection whose key cannot be used gives a friendly error and no request", %{
    tenant: tenant,
    source: source,
    connection: connection
  } do
    Ash.update!(
      Ash.Changeset.for_update(connection, :update, %{private_key_encrypted: "v2t.garbage"}, sys(tenant)),
      sys(tenant)
    )

    stub_apple(fn _ -> flunk("no request may be sent with a broken key") end)
    admin = SalesFixtures.actor_for(tenant, "admin")

    log = capture_log(fn -> assert {:error, %ReviewRelay.UserError{}} = Sources.check_access(admin, source.id) end)
    refute log =~ "garbage"
    Sync.pass(tenant.id, today: @today, skip_analysis: true, force: true)
    assert Ash.get!(SalesSource, source.id, sys(tenant)).status in ["attention", "error"]
    refute everything_stored(tenant) =~ "garbage"
  end

  test "missing, disabled and deleted connections are friendly on every admin action", %{
    tenant: tenant,
    source: source,
    connection: connection
  } do
    admin = SalesFixtures.actor_for(tenant, "admin")
    stub_apple(fn _ -> flunk("no request may be sent without a usable connection") end)

    # disabled connection
    Ash.update!(Ash.Changeset.for_update(connection, :update, %{enabled: false}, sys(tenant)), sys(tenant))

    assert {:error, %ReviewRelay.UserError{}} =
             Sources.connect(admin, %{connection_id: connection.id, vendor_number: "123"})

    Sync.pass(tenant.id, today: @today, skip_analysis: true, force: true)

    # deleted connection: the source is detached (FK nilify)
    Repo.query!("UPDATE #{Tenancy.prefix(tenant.id)}.apps SET connection_id = NULL")
    Ash.destroy!(connection, sys(tenant))
    assert Ash.get!(SalesSource, source.id, sys(tenant)).connection_id == nil

    for fun <- [
          fn -> Sources.check_access(admin, source.id) end,
          fn -> Sources.sync_now(admin, source.id) end,
          fn -> Sources.request_analytics(admin, source.id) end,
          fn -> Sources.request_resync(admin, source.id, ~D[2026-11-01], ~D[2026-11-02]) end
        ] do
      assert {:error, %ReviewRelay.UserError{de: de, en: en}} = fun.()
      assert is_binary(de) and is_binary(en)
    end

    assert Sync.pass(tenant.id, today: @today, skip_analysis: true, force: true).sources != nil
    # data stays readable after the connection is gone
    assert Ash.get!(SalesSource, source.id, sys(tenant))
  end

  test "the vendor number is validated (digits only) and a duplicate is refused", %{
    tenant: tenant,
    connection: connection
  } do
    admin = SalesFixtures.actor_for(tenant, "admin")

    for bad <- ["", "12ab", "1 2", "٣٤٥", String.duplicate("9", 40), "12345678; DROP", "-1"] do
      assert {:error, %ReviewRelay.UserError{}} =
               Sources.connect(admin, %{connection_id: connection.id, vendor_number: bad})
    end

    assert {:ok, _} = Sources.connect(admin, %{connection_id: connection.id, vendor_number: "99887766"})
    assert {:error, _} = Sources.connect(admin, %{connection_id: connection.id, vendor_number: "99887766"})

    assert Repo.aggregate(from(s in "sales_sources", where: s.vendor_number == "99887766"), :count,
             prefix: Tenancy.prefix(tenant.id)
           ) == 1
  end

  test "analytics download URLs: only https to Apple/AWS hosts, no credentials, no private hosts" do
    for url <- [
          "http://example.amazonaws.com/x",
          "https://evil.example.com/x",
          "https://169.254.169.254/latest/meta-data",
          "https://localhost/x",
          "https://amazonaws.com.evil.test/x",
          "https://evilamazonaws.com/x",
          "https://user:pw@x.amazonaws.com/x",
          "https://x.amazonaws.com:8443/x",
          "file:///etc/passwd",
          "//x.amazonaws.com/x"
        ] do
      assert {:error, :unexpected_host} = Client.download(url), url
    end
  end

  test "pagination links to other origins are refused before any request" do
    stub_apple(fn _ -> flunk("must not be requested") end)
    ctx = Client.ctx("a0000000-0000-0000-0000-000000000000", %ReviewRelay.Reviews.AppStoreConnection{id: "c"})

    for url <- [
          "https://evil.example.com/v1/apps",
          "http://api.appstoreconnect.apple.com/v1/apps",
          "https://api.appstoreconnect.apple.com.evil.test/v1/apps",
          "https://api.appstoreconnect.apple.com:444/v1/apps",
          "https://user@api.appstoreconnect.apple.com@evil.test/v1/apps"
        ] do
      assert {:error, :unexpected_host} = Client.get_json(ctx, url), url
    end
  end

  test "gzip bombs are capped and plain oversize data is refused" do
    bomb = :zlib.gzip(String.duplicate("0", 5_000_000))
    assert {:error, :too_large} = Client.gunzip(bomb, 1_000_000)
    assert {:ok, text} = Client.gunzip(bomb, 10_000_000)
    assert byte_size(text) == 5_000_000
    assert {:error, :invalid_response} = Client.gunzip(<<0x1F, 0x8B, 1, 2, 3, 4>>, 1000)
    assert {:error, :too_large} = Client.gunzip(String.duplicate("a", 2000), 1000)
  end
end
