defmodule MetriOwl.PushGatewayTest do
  # add-mobile-app-foundation, tasks 5.1-5.3: the shared transport to Apple and Google. All provider traffic is
  # stubbed; the keys are throwaway keys.
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  alias MetriOwl.PushGateway
  alias MetriOwl.PushGateway.{APNs, FCM}
  alias MetriOwl.PushRelayFixtures

  @apns_token String.duplicate("cd", 32)
  @fcm_token "gateway-token_" <> String.duplicate("y", 60)

  setup do
    apns = %{
      key_id: "GATEKEY001",
      team_id: "GATETEAM01",
      private_key: PushRelayFixtures.ec_pem(),
      bundle_id: "com.example.gateway",
      cache_key: {:gateway_test, :apns, System.unique_integer()}
    }

    fcm = %{
      project_id: "gateway-project",
      client_email: "svc@gateway-project.example.test",
      private_key: PushRelayFixtures.rsa_pem(),
      cache_key: {:gateway_test, :fcm, System.unique_integer()}
    }

    %{apns: apns, fcm: fcm}
  end

  # Sends every request to the test process; `fun` answers the push itself (the OAuth exchange always succeeds).
  defp stub(fun) do
    test = self()

    Req.Test.stub(MetriOwl.ExternalHTTP, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      send(test, {:request, conn.host, conn.request_path, body, conn.req_headers})

      if conn.host == "oauth2.googleapis.com",
        do: Req.Test.json(conn, %{"access_token" => "ya29.gateway", "expires_in" => 3600}),
        else: fun.(conn)
    end)
  end

  defp answer(conn, status, body, headers \\ []) do
    headers
    |> Enum.reduce(conn, fn {k, v}, conn -> Plug.Conn.put_resp_header(conn, k, v) end)
    |> Plug.Conn.send_resp(status, body)
  end

  defp apple(conn, status, reason, headers \\ []),
    do: answer(conn, status, Jason.encode!(%{"reason" => reason}), headers)

  describe "APNs messages (5.2)" do
    test "a widget push goes to <bundle>.push-type.widgets with content-changed", %{apns: apns} do
      stub(&answer(&1, 200, ""))

      message = %{
        payload: %{"aps" => %{"content-changed" => true}},
        push_type: "widgets",
        priority: 5,
        collapse_id: "sales",
        expiration: 1_900_000_000
      }

      assert :ok = APNs.deliver(apns, @apns_token, "production", message)
      assert_receive {:request, "api.push.apple.com", path, body, headers}
      assert path == "/3/device/#{@apns_token}"
      assert {"apns-topic", "com.example.gateway.push-type.widgets"} in headers
      assert {"apns-push-type", "widgets"} in headers
      assert {"apns-priority", "5"} in headers
      assert {"apns-collapse-id", "sales"} in headers
      assert {"apns-expiration", "1900000000"} in headers
      assert Jason.decode!(body) == %{"aps" => %{"content-changed" => true}}
    end

    test "a freely built aps object is sent unchanged, with the bundle id as topic", %{apns: apns} do
      stub(&answer(&1, 200, ""))

      payload = %{
        "aps" => %{
          "alert" => %{"loc-key" => "METRIOWL_NEW_NOTIFICATION"},
          "mutable-content" => 1,
          "interruption-level" => "time-sensitive"
        },
        "e" => "abc"
      }

      assert :ok = APNs.deliver(apns, @apns_token, "sandbox", %{payload: payload, expiration: 0})
      assert_receive {:request, "api.sandbox.push.apple.com", _, body, headers}
      assert Jason.decode!(body) == payload
      assert {"apns-topic", "com.example.gateway"} in headers
      assert {"apns-push-type", "alert"} in headers
      assert {"apns-priority", "10"} in headers
      assert {"apns-expiration", "0"} in headers
      refute List.keymember?(headers, "apns-collapse-id", 0)
      [{_, "bearer " <> jwt}] = Enum.filter(headers, &(elem(&1, 0) == "authorization"))

      assert %{"alg" => "ES256", "kid" => "GATEKEY001"} =
               jwt |> String.split(".") |> hd() |> Base.url_decode64!(padding: false) |> Jason.decode!()
    end

    test "a collapse id over 64 bytes is not sent", %{apns: apns} do
      stub(&answer(&1, 200, ""))
      message = %{payload: %{"aps" => %{}}, collapse_id: String.duplicate("x", 65)}
      assert :ok = APNs.deliver(apns, @apns_token, "production", message)
      assert_receive {:request, _, _, _, headers}
      refute List.keymember?(headers, "apns-collapse-id", 0)
    end

    test "a malformed device token is gone without a request", %{apns: apns} do
      stub(&answer(&1, 200, ""))
      assert {:error, :gone} = APNs.deliver(apns, "../../etc", "production", %{payload: %{}})
      refute_receive {:request, _, _, _, _}
    end
  end

  describe "APNs results (5.3)" do
    test "maps the answers of Apple without their text", %{apns: apns} do
      cases = [
        {200, "Success", [], :ok},
        {410, "Unregistered", [], {:error, :gone}},
        {400, "BadDeviceToken", [], {:error, :gone}},
        {403, "InvalidProviderToken", [], {:error, :rejected}},
        {429, "TooManyRequests", [{"retry-after", "30"}], {:error, :throttled, 30}},
        {429, "TooManyRequests", [], {:error, :throttled}},
        {500, "InternalServerError", [], {:error, :unavailable}},
        {503, "ServiceUnavailable", [], {:error, :unavailable}},
        {400, "PayloadTooLarge", [], {:error, :failed}},
        {418, "Teapot", [], {:error, :failed}}
      ]

      for {status, reason, headers, expected} <- cases do
        stub(&apple(&1, status, reason, headers))
        result = APNs.deliver(apns, @apns_token, "production", %{payload: %{"aps" => %{}}})
        assert result == expected, "#{status} #{reason}"
        refute inspect(result) =~ reason
      end
    end

    test "an expired provider token is signed again once", %{apns: apns} do
      counter = :counters.new(1, [])

      stub(fn conn ->
        :counters.add(counter, 1, 1)
        if :counters.get(counter, 1) == 1, do: apple(conn, 403, "ExpiredProviderToken"), else: answer(conn, 200, "")
      end)

      assert :ok = APNs.deliver(apns, @apns_token, "production", %{payload: %{}})
      assert :counters.get(counter, 1) == 2
    end

    test "no answer at all is unavailable with the transport detail", %{apns: apns} do
      Req.Test.stub(MetriOwl.ExternalHTTP, &Req.Test.transport_error(&1, :econnrefused))
      result = APNs.deliver(apns, @apns_token, "production", %{payload: %{}})
      assert result == {:error, :unavailable, :transport}
      assert PushGateway.reason(result) == :unavailable
    end

    test "an unreadable key is a rejected credential", %{apns: apns} do
      broken = %{apns | private_key: "-----BEGIN PRIVATE KEY-----\nnope\n-----END PRIVATE KEY-----", cache_key: :x}
      assert {:error, :rejected} = APNs.deliver(broken, @apns_token, "production", %{payload: %{}})
    end

    test "neither key nor token appear in a log line", %{apns: apns} do
      log =
        capture_log(fn ->
          stub(&apple(&1, 403, "InvalidProviderToken"))
          APNs.deliver(apns, @apns_token, "production", %{payload: %{}})
        end)

      refute log =~ "PRIVATE KEY"
      refute log =~ @apns_token
    end
  end

  describe "FCM messages (5.2)" do
    test "a data message with priority, collapse key and ttl", %{fcm: fcm} do
      stub(&answer(&1, 200, "{}"))

      message = %{data: %{"k" => "alert", "e" => "abc", "n" => 3}, priority: :high, collapse_key: "reviews", ttl: 3600}
      assert :ok = FCM.deliver(fcm, @fcm_token, message)

      assert_receive {:request, "oauth2.googleapis.com", "/token", form, _}
      assert form =~ "grant_type=urn"
      assert_receive {:request, "fcm.googleapis.com", "/v1/projects/gateway-project/messages:send", body, headers}
      assert {"authorization", "Bearer ya29.gateway"} in headers

      assert Jason.decode!(body) == %{
               "validate_only" => false,
               "message" => %{
                 "token" => @fcm_token,
                 "data" => %{"k" => "alert", "e" => "abc", "n" => "3"},
                 "android" => %{"priority" => "HIGH", "collapse_key" => "reviews", "ttl" => "3600s"}
               }
             }
    end

    test "normal priority by default, a notification only when given, validate_only for validate/3", %{fcm: fcm} do
      stub(&answer(&1, 200, "{}"))
      assert :ok = FCM.deliver(fcm, @fcm_token, %{data: %{"k" => "signal"}})
      assert_receive {:request, "fcm.googleapis.com", _, body, _}
      assert %{"message" => %{"android" => %{"priority" => "NORMAL"}} = message} = Jason.decode!(body)
      refute Map.has_key?(message, "notification")

      assert :ok = FCM.validate(fcm, @fcm_token, %{notification: %{title: "T", body: "B"}})
      assert_receive {:request, "fcm.googleapis.com", _, body, _}

      assert %{"validate_only" => true, "message" => %{"notification" => %{"title" => "T", "body" => "B"}}} =
               Jason.decode!(body)
    end
  end

  describe "FCM results (5.3)" do
    test "maps the answers of Google without their text", %{fcm: fcm} do
      unregistered = Jason.encode!(%{"error" => %{"details" => [%{"errorCode" => "UNREGISTERED"}]}})

      cases = [
        {404, "{}", [], {:error, :gone}},
        {400, unregistered, [], {:error, :gone}},
        {401, "{}", [], {:error, :rejected}},
        {403, "{}", [], {:error, :rejected}},
        {429, "{}", [{"retry-after", "12"}], {:error, :throttled, 12}},
        {429, "{}", [], {:error, :throttled}},
        {500, "{}", [], {:error, :unavailable}},
        {503, "{}", [], {:error, :unavailable}},
        {400, ~s({"error":{"message":"secret detail"}}), [], {:error, :failed}}
      ]

      for {status, body, headers, expected} <- cases do
        stub(&answer(&1, status, body, headers))
        result = FCM.deliver(fcm, @fcm_token, %{data: %{}})
        assert result == expected, "status #{status}"
        refute inspect(result) =~ "secret detail"
      end
    end

    test "a refused or failing OAuth exchange", %{fcm: fcm} do
      Req.Test.stub(MetriOwl.ExternalHTTP, &answer(&1, 400, ~s({"error":"invalid_grant"})))
      assert FCM.deliver(fcm, @fcm_token, %{data: %{}}) == {:error, :rejected}

      Req.Test.stub(MetriOwl.ExternalHTTP, &answer(&1, 503, ""))
      assert FCM.deliver(fcm, @fcm_token, %{data: %{}}) == {:error, :unavailable}

      Req.Test.stub(MetriOwl.ExternalHTTP, &Req.Test.transport_error(&1, :timeout))
      assert FCM.deliver(fcm, @fcm_token, %{data: %{}}) == {:error, :unavailable, :transport}
    end
  end

  test "reason/1 and retry_after/1" do
    assert PushGateway.reason(:ok) == :ok
    assert PushGateway.reason({:error, :gone}) == :gone
    assert PushGateway.reason({:error, :throttled, 5}) == :throttled
    assert PushGateway.retry_after({:error, :throttled, 5}) == 5
    assert PushGateway.retry_after({:error, :throttled}) == nil
    assert PushGateway.throttled([{"Retry-After", "99999"}]) == {:error, :throttled, 3600}
    assert PushGateway.throttled([{"retry-after", "Wed, 21 Oct 2015 07:28:00 GMT"}]) == {:error, :throttled}
  end
end
