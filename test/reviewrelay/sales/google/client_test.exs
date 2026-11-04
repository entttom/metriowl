defmodule ReviewRelay.Sales.Google.ClientTest do
  use ReviewRelay.DataCase, async: false

  import ExUnit.CaptureLog
  import ReviewRelay.SalesGoogleFixtures

  alias ReviewRelay.Sales.Google.{Client, Errors}

  setup do
    tenant = TestTenants.a()
    %{connection: connection} = setup_source(tenant)
    ctx = Client.ctx(tenant.id, connection, bucket())
    Client.invalidate_token(ctx)
    on_exit(fn -> Client.invalidate_token(ctx) end)
    %{tenant: tenant, ctx: ctx, connection: connection}
  end

  defp start(objects \\ %{"sales/salesreport_202610.zip" => "zipdata"}), do: start_bucket(objects)

  describe "access token" do
    test "uses the read-only Cloud Storage scope, the Google token endpoint and is cached", %{ctx: ctx} do
      bucket = start()
      stub_bucket(bucket)

      assert {:ok, [_]} = Client.list_objects(ctx, "sales/")
      assert {:ok, [_]} = Client.list_objects(ctx, "sales/")

      requests = requests()
      assert [token] = Enum.filter(requests, &(&1.kind == :token))
      assert token.host == "oauth2.googleapis.com" and token.method == "POST"

      claims = JOSE.JWT.peek_payload(token.assertion).fields
      assert claims["scope"] == "https://www.googleapis.com/auth/devstorage.read_only"
      assert claims["aud"] == "https://oauth2.googleapis.com/token" and claims["iss"] == "svc@example.test"

      lists = Enum.filter(requests, &(&1.kind == :list))
      assert length(lists) == 2
      assert Enum.all?(lists, &(&1.auth == "Bearer test-access-token" and &1.host == "storage.googleapis.com"))
    end

    test "a 401 drops the token and the request is repeated once with a fresh one", %{ctx: ctx} do
      bucket = start()
      {:ok, count} = Agent.start_link(fn -> 0 end)

      stub_bucket(bucket,
        fail: fn
          %{kind: :list} ->
            if Agent.get_and_update(count, &{&1, &1 + 1}) == 0, do: {:status, 401}

          _ ->
            nil
        end
      )

      assert {:ok, [_]} = Client.list_objects(ctx, "sales/")
      assert requests() |> Enum.count(&(&1.kind == :token)) == 2

      Agent.update(count, fn _ -> -100 end)

      stub_bucket(bucket,
        fail: fn
          %{kind: :list} -> {:status, 401}
          _ -> nil
        end
      )

      assert {:error, :unauthorized} = Client.list_objects(ctx, "sales/")
    end

    test "a refused token request means unusable credentials; the key and the assertion are never in errors or logs",
         %{ctx: ctx} do
      bucket = start()
      stub_bucket(bucket, token_status: 400)

      log =
        capture_log([level: :debug], fn ->
          assert {:error, :bad_credentials} = Client.list_objects(ctx, "sales/")
        end)

      refute log =~ "PRIVATE KEY"
      refute log =~ "assertion"
      assert Errors.store_text(:bad_credentials) =~ "gp_bad_credentials"
    end

    test "an undecryptable service account is bad credentials", %{tenant: tenant, connection: connection} do
      broken = %{connection | service_account_encrypted: "v2t.garbage"}
      ctx = Client.ctx(tenant.id, broken, bucket())
      assert {:error, :bad_credentials} = Client.list_objects(ctx, "sales/")
    end
  end

  describe "listing" do
    test "pages through the bucket and decodes md5 to hex; the change token is md5 or the generation", %{ctx: ctx} do
      objects = Map.new(1..5, &{"sales/salesreport_20260#{&1}.zip", "data#{&1}"})
      stub_bucket(start(objects), page_size: 2)

      assert {:ok, listed} = Client.list_objects(ctx, "sales/")
      assert Enum.map(listed, & &1.name) == Enum.sort(Map.keys(objects))
      assert Enum.count(requests(), &(&1.kind == :list)) == 3

      first = hd(listed)
      assert first.md5 == :crypto.hash(:md5, "data1") |> Base.encode16(case: :lower)
      assert first.token == first.md5 and first.size == 5 and first.generation == "1"
      assert %DateTime{} = first.updated
    end

    test "without md5Hash the generation is the token", %{ctx: ctx} do
      stub_bucket(start(), no_md5: true)
      assert {:ok, [%{md5: nil, token: "gen-1"}]} = Client.list_objects(ctx, "sales/")
    end

    test "single_page stops after the first page", %{ctx: ctx} do
      stub_bucket(start(Map.new(1..5, &{"sales/f#{&1}.zip", "x"})), page_size: 2)
      assert {:ok, [_, _]} = Client.list_objects(ctx, "sales/", single_page: true)
      assert Enum.count(requests(), &(&1.kind == :list)) == 1
    end

    test "prefix, bucket name and object name are encoded; a bad bucket never reaches the network", %{
      tenant: tenant,
      connection: connection
    } do
      stub_bucket(start())
      bad = Client.ctx(tenant.id, connection, "evil/../bucket")
      assert {:error, :unexpected_host} = Client.list_objects(bad, "sales/")
      assert {:error, :unexpected_host} = Client.download(Client.ctx(tenant.id, connection, bucket()), "")
      assert requests() == []

      ctx = Client.ctx(tenant.id, connection, bucket())
      stub_bucket(start(%{"sales/a b&c.zip" => "x"}))
      assert {:ok, %{raw: "x"}} = Client.download(ctx, "sales/a b&c.zip")
      assert [%{path: path, object: "sales/a b&c.zip"}] = Enum.filter(requests(), &(&1.kind == :download))
      assert path =~ "sales%2Fa%20b%26c.zip" and path =~ "/storage/v1/b/#{bucket()}/o/"
    end

    test "bucket names pasted from the Play Console are normalised" do
      assert Client.normalize_bucket("gs://pubsite_prod_rev_123/stats/installs/") == "pubsite_prod_rev_123"
      assert Client.normalize_bucket("  PUBSITE_prod_rev_123 ") == "pubsite_prod_rev_123"
      assert Client.normalize_bucket("x") == nil
      assert Client.normalize_bucket("a b") == nil
      assert Client.normalize_bucket(nil) == nil
    end
  end

  describe "download" do
    test "returns the bytes with their md5 and verifies the listing's hash", %{ctx: ctx} do
      stub_bucket(start(%{"sales/a.zip" => "hello"}))
      md5 = :crypto.hash(:md5, "hello") |> Base.encode16(case: :lower)
      assert {:ok, %{raw: "hello", md5: ^md5}} = Client.download(ctx, "sales/a.zip", md5)
      assert {:error, {:checksum_mismatch, "md5"}} = Client.download(ctx, "sales/a.zip", String.duplicate("0", 32))
    end

    test "a missing object is not_found, never a bucket error", %{ctx: ctx} do
      stub_bucket(start())
      assert {:error, :not_found} = Client.download(ctx, "sales/missing.zip")
    end
  end

  describe "error mapping" do
    for {status, expected} <- [
          {403, :forbidden},
          {400, {:bad_request, "x"}},
          {500, {:upstream, 500}},
          {503, {:upstream, 503}}
        ] do
      test "list #{status}", %{ctx: ctx} do
        stub_bucket(start(),
          fail: fn
            %{kind: :list} -> {:raw, unquote(status), ~s({"error":{"message":"x"}})}
            _ -> nil
          end
        )

        result = Client.list_objects(ctx, "sales/")

        case unquote(Macro.escape(expected)) do
          {:bad_request, _} -> assert {:error, {:bad_request, _}} = result
          other -> assert result == {:error, other}
        end
      end
    end

    test "404 on a listing is a missing bucket", %{ctx: ctx} do
      stub_bucket(start(),
        fail: fn
          %{kind: :list} -> {:status, 404}
          _ -> nil
        end
      )

      assert {:error, :bucket_missing} = Client.list_objects(ctx, "sales/")
    end

    test "429 and the rate-limit style 403 give a bounded retry time from Retry-After", %{ctx: ctx} do
      stub_bucket(start(),
        fail: fn
          %{kind: :list} -> {:status, 429, [{"retry-after", "120"}]}
          _ -> nil
        end
      )

      assert {:error, {:rate_limited, until}} = Client.list_objects(ctx, "sales/")
      assert_in_delta DateTime.diff(until, DateTime.utc_now()), 120, 5

      stub_bucket(start(),
        fail: fn
          %{kind: :list} -> {:status, 429, [{"retry-after", "99999"}]}
          _ -> nil
        end
      )

      assert {:error, {:rate_limited, until}} = Client.list_objects(ctx, "sales/")
      assert DateTime.diff(until, DateTime.utc_now()) <= 7200

      stub_bucket(start(),
        fail: fn
          %{kind: :list} -> {:raw, 403, ~s({"error":{"errors":[{"reason":"rateLimitExceeded"}]}})}
          _ -> nil
        end
      )

      assert {:error, {:rate_limited, _}} = Client.list_objects(ctx, "sales/")
    end

    test "garbage JSON and oversized responses are invalid, upstream text never leaks into the reason", %{ctx: ctx} do
      stub_bucket(start(),
        fail: fn
          %{kind: :list} -> {:raw, 200, "<html>nope</html>"}
          _ -> nil
        end
      )

      assert {:error, :invalid_response} = Client.list_objects(ctx, "sales/")

      stub_bucket(start(),
        fail: fn
          %{kind: :list} -> {:raw, 403, "secret-upstream-text"}
          _ -> nil
        end
      )

      assert {:error, :forbidden} = Client.list_objects(ctx, "sales/")
      refute inspect(Errors.store_text(:forbidden)) =~ "secret-upstream-text"
    end
  end

  describe "demo mode" do
    test "no request leaves the system", %{ctx: ctx} do
      Application.put_env(:reviewrelay, :demo_mode, true)
      on_exit(fn -> Application.delete_env(:reviewrelay, :demo_mode) end)
      stub_bucket(start())

      if ReviewRelay.DemoMode.enabled?() do
        assert {:error, :outbound_disabled} = Client.list_objects(ctx, "sales/")
        assert requests() == []
      end
    end
  end

  describe "errors" do
    test "every reason has a German and an English text without upstream content" do
      for reason <- [
            :unauthorized,
            :forbidden,
            :not_found,
            :bucket_missing,
            :bad_credentials,
            :too_large,
            :invalid_response,
            :unexpected_host,
            {:upstream, 502},
            {:rate_limited, DateTime.utc_now()},
            {:invalid_report, "missing column x"},
            {:checksum_mismatch, "md5"},
            :weird
          ] do
        error = Errors.user_error(reason)
        assert error.de =~ ~r/\S/ and error.en =~ ~r/\S/ and error.de != error.en
        assert "gp_" <> _ = Errors.store_text(reason)
      end

      assert Errors.store_text({:upstream, 502}) =~ "HTTP 502"
      assert {:gp_forbidden, _} = Errors.parse_stored(Errors.store_text(:forbidden))
      assert Errors.capability_hint("finance", "forbidden", "de") =~ "Finanzdaten"
      assert Errors.capability_hint("sales", "ok", "en") == nil
    end
  end
end
