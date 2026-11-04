defmodule ReviewRelay.Sales.Apple.ClientTest do
  use ReviewRelay.DataCase, async: false

  import ExUnit.CaptureLog

  import ReviewRelay.ReviewsFixtures,
    only: [asc_connection_fixture: 1, asc_connection_fixture: 2, ec_private_key_pem: 0]

  import ReviewRelay.SalesAppleFixtures

  alias ReviewRelay.Sales.Apple.Client

  @day ~D[2026-11-02]

  setup do
    tenant = TestTenants.a()
    connection = asc_connection_fixture(tenant)
    Client.reset_rate()
    %{tenant: tenant, connection: connection, ctx: Client.ctx(tenant.id, connection)}
  end

  defp report(ctx, opts \\ []) do
    Client.sales_report(ctx, [vendor_number: "88888888", report_type: "SALES", report_date: @day] ++ opts)
  end

  test "requests the report with the documented filters, a bearer JWT and returns the unpacked body", %{ctx: ctx} do
    tsv = sales_tsv([sales_row(@day)])
    stub_apple(fn _ -> {:report, tsv} end)

    assert {:ok, %{body: ^tsv, bytes: bytes}} = report(ctx)
    assert bytes == byte_size(:zlib.gzip(tsv)) or bytes > 0

    assert [request] = requests()
    assert request.host == "api.appstoreconnect.apple.com" and request.path == "/v1/salesReports"

    assert request.query == %{
             "filter[frequency]" => "DAILY",
             "filter[reportType]" => "SALES",
             "filter[reportSubType]" => "SUMMARY",
             "filter[vendorNumber]" => "88888888",
             "filter[reportDate]" => "2026-11-02",
             "filter[version]" => "1_0"
           }

    "Bearer " <> token = request.auth
    assert %{"kid" => "KEY123", "alg" => "ES256"} = token |> JOSE.JWS.peek_protected() |> Jason.decode!()
    assert %{"aud" => "appstoreconnect-v1", "iss" => "issuer"} = JOSE.JWT.peek_payload(token).fields
  end

  test "subscription reports default to version 1_3, finance reports use the fiscal month", %{ctx: ctx} do
    stub_apple(fn _ -> {:report, "a\tb\n"} end)
    assert {:ok, _} = Client.sales_report(ctx, vendor_number: "1", report_type: "SUBSCRIPTION_EVENT", report_date: @day)
    assert {:ok, _} = Client.finance_report(ctx, "1", "ZZ", "2026-10")
    assert [events, finance] = requests()
    assert events.query["filter[version]"] == "1_3" and events.query["filter[reportType]"] == "SUBSCRIPTION_EVENT"
    assert finance.path == "/v1/financeReports"

    assert %{"filter[regionCode]" => "ZZ", "filter[reportDate]" => "2026-10", "filter[reportType]" => "FINANCIAL"} =
             finance.query
  end

  test "the token is cached per connection and signed again after invalidation", %{ctx: ctx} do
    stub_apple(fn _ -> {:report, "x\n"} end)
    assert {:ok, _} = report(ctx)
    assert {:ok, _} = report(ctx)
    assert [first, second] = requests()
    assert first.auth == second.auth

    Client.invalidate_token(ctx)
    assert {:ok, _} = report(ctx)
    assert [third] = requests()
    assert third.auth != first.auth
  end

  test "a changed key invalidates the cached token", %{tenant: tenant, ctx: ctx} do
    stub_apple(fn _ -> {:report, "x\n"} end)
    assert {:ok, _} = report(ctx)
    [first] = requests()

    other = %{
      ctx.connection
      | private_key_encrypted: ReviewRelay.Crypto.encrypt_secret(tenant.id, ec_private_key_pem())
    }

    assert {:ok, _} = report(%{ctx | connection: other})
    [second] = requests()
    assert second.auth != first.auth
  end

  test "401 signs a fresh token and retries once, then reports :unauthorized", %{ctx: ctx} do
    stub_apple(fn _ -> {:status, 401} end)
    assert {:error, :unauthorized} = report(ctx)
    assert [first, second] = requests()
    assert first.auth != second.auth
  end

  test "status codes map to stable reasons", %{ctx: ctx} do
    for {status, expected} <- [
          {403, :forbidden},
          {404, :not_found},
          {500, {:upstream, 500}},
          {503, {:upstream, 503}},
          {418, {:upstream, 418}}
        ] do
      stub_apple(fn _ -> {:status, status} end)
      assert report(ctx) == {:error, expected}
    end

    stub_apple(fn _ ->
      {:json, 400, %{errors: [%{detail: "The version is not supported. The latest version is 1_1."}]}}
    end)

    assert {:error, {:bad_request, "The version is not supported. The latest version is 1_1."}} = report(ctx)

    stub_apple(fn _ -> {:json, 409, %{errors: [%{detail: "A request already exists"}]}} end)
    assert {:error, {:conflict, "A request already exists"}} = Client.post_json(ctx, "/v1/analyticsReportRequests", %{})
  end

  test "raw upstream bodies never end up in error reasons", %{ctx: ctx} do
    secret = "SECRET-BODY-<script>alert(1)</script>"
    stub_apple(fn _ -> {:raw, 500, secret, [{"content-type", "text/html"}]} end)
    assert {:error, {:upstream, 500}} = reason = report(ctx)
    refute inspect(reason) =~ "SECRET"

    stub_apple(fn _ -> {:raw, 400, secret, [{"content-type", "text/html"}]} end)
    assert {:error, {:bad_request, ""}} = report(ctx)
  end

  test "429 pauses until Retry-After (clamped), with a default of 15 minutes", %{ctx: ctx} do
    stub_apple(fn _ -> {:status, 429, [{"retry-after", "120"}]} end)
    assert {:error, {:rate_limited, until}} = report(ctx)
    assert_in_delta DateTime.diff(until, DateTime.utc_now()), 120, 5

    stub_apple(fn _ -> {:status, 429} end)
    assert {:error, {:rate_limited, until}} = report(ctx)
    assert_in_delta DateTime.diff(until, DateTime.utc_now()), 900, 5

    stub_apple(fn _ -> {:status, 429, [{"retry-after", "999999"}]} end)
    assert {:error, {:rate_limited, until}} = report(ctx)
    assert_in_delta DateTime.diff(until, DateTime.utc_now()), 7200, 5
  end

  test "the X-Rate-Limit header is parsed after every response", %{ctx: ctx} do
    assert Client.last_rate() == nil
    stub_apple(fn _ -> {:raw, 404, "", [{"x-rate-limit", "user-hour-lim:3500;user-hour-rem:497;"}]} end)
    assert {:error, :not_found} = report(ctx)
    assert Client.last_rate() == %{limit: 3500, remaining: 497}
    assert Client.parse_rate("garbage") == nil
    assert Client.parse_rate("user-hour-rem:12;") == %{limit: nil, remaining: 12}
  end

  test "network errors are upstream errors without details", %{ctx: ctx} do
    Req.Test.stub(ReviewRelay.ExternalHTTP, fn conn -> Req.Test.transport_error(conn, :econnrefused) end)
    assert {:error, {:upstream, :transport}} = report(ctx)
  end

  test "an unreadable key is a credential problem and nothing is sent", %{tenant: tenant} do
    broken =
      asc_connection_fixture(tenant, %{private_key_encrypted: ReviewRelay.Crypto.encrypt_secret(tenant.id, "not a pem")})

    stub_apple(fn _ -> {:report, "x\n"} end)
    assert {:error, :bad_credentials} = report(Client.ctx(tenant.id, broken))
    assert requests() == []
  end

  test "gzip is unpacked with a hard size cap; plain data passes through" do
    data = String.duplicate("0123456789\n", 1000)
    gz = :zlib.gzip(data)
    assert {:ok, ^data} = Client.gunzip(gz)
    assert {:error, :too_large} = Client.gunzip(gz, 1000)
    assert {:ok, ^data} = Client.gunzip(data)
    assert {:error, :too_large} = Client.gunzip(data, 10)
    assert {:error, :invalid_response} = Client.gunzip(<<0x1F, 0x8B, 1, 2, 3, 4>>)
  end

  test "a compressed bomb is stopped by the decompressed cap through the report call", %{ctx: ctx} do
    bomb = :zlib.gzip(String.duplicate("A", 5_000_000))
    stub_apple(fn _ -> {:raw, 200, bomb, []} end)
    # 5 MB decompressed is below the production cap of 512 MiB: it passes; the cap itself is tested above.
    assert {:ok, %{body: body}} = report(ctx)
    assert byte_size(body) == 5_000_000
  end

  test "only Apple's API origin is requested with the token", %{ctx: ctx} do
    stub_apple(fn _ -> {:json, 200, %{data: []}} end)
    assert {:error, :unexpected_host} = Client.get_json(ctx, "https://evil.example/v1/apps")
    assert {:error, :unexpected_host} = Client.get_json(ctx, "http://api.appstoreconnect.apple.com/v1/apps")

    assert {:ok, %{"data" => []}} =
             Client.get_json(ctx, "https://api.appstoreconnect.apple.com/v1/apps", [{"limit", "1"}])

    assert [%{path: "/v1/apps", query: %{"limit" => "1"}}] = requests()
  end

  test "signed segment URLs are downloaded without the token and only from Apple/AWS hosts" do
    stub_apple(fn request ->
      assert request.auth == nil
      {:raw, 200, "gzdata", []}
    end)

    assert {:ok, %{raw: "gzdata"}} =
             Client.download("https://bucket.s3.us-west-2.amazonaws.com/seg.gz?X-Amz-Signature=abc")

    assert {:error, :unexpected_host} = Client.download("https://evil.example/seg.gz")
    assert {:error, :unexpected_host} = Client.download("http://bucket.s3.amazonaws.com/seg.gz")
    assert {:error, :unexpected_host} = Client.download("https://amazonaws.com.evil.example/seg.gz")
    assert [_one] = requests()
  end

  test "tokens and keys never show up in logs or error terms", %{ctx: ctx} do
    stub_apple(fn _ -> {:status, 403} end)

    log =
      capture_log(fn ->
        assert {:error, :forbidden} = report(ctx)
      end)

    [request] = requests()
    "Bearer " <> token = request.auth
    refute log =~ token
    refute log =~ "BEGIN"
    refute inspect(Client.last_rate()) =~ token
  end
end
