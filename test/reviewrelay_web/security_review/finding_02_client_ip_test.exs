defmodule ReviewRelayWeb.SecurityReview.Finding02ClientIPTest do
  # Security review finding 2: per-IP throttles must not be bypassable through X-Forwarded-For.
  use ReviewRelayWeb.ConnCase, async: false

  alias ReviewRelay.Auth.{ClientIP, IpThrottle}

  setup do
    on_exit(fn ->
      System.delete_env("REVIEWRELAY_TRUSTED_PROXIES")
      System.delete_env("REVIEWRELAY_CLIENT_IP_HEADER")
    end)
  end

  defp conn_from(peer, headers) do
    Enum.reduce(headers, %{build_conn() | remote_ip: peer}, fn {k, v}, c -> put_req_header(c, k, v) end)
  end

  test "finding 2: a client connecting directly cannot choose its address" do
    conn = conn_from({198, 51, 100, 20}, [{"x-forwarded-for", "6.6.6.6"}])
    assert ClientIP.from_conn(conn) == "198.51.100.20"

    System.put_env("REVIEWRELAY_CLIENT_IP_HEADER", "cf-connecting-ip")
    conn = conn_from({198, 51, 100, 20}, [{"cf-connecting-ip", "6.6.6.6"}])
    assert ClientIP.from_conn(conn) == "198.51.100.20"
  end

  test "finding 2: behind a trusted proxy the forwarded address is used" do
    conn = conn_from({10, 0, 0, 2}, [{"x-forwarded-for", "6.6.6.6, 203.0.113.9"}])
    assert ClientIP.from_conn(conn) == "203.0.113.9"

    conn = conn_from({0, 0, 0, 0, 0, 0xFFFF, 0x0A00, 0x0002}, [{"x-forwarded-for", "203.0.113.10"}])
    assert ClientIP.from_conn(conn) == "203.0.113.10"
  end

  test "finding 2: a missing or garbage header falls back to the peer, never nil" do
    assert ClientIP.from_conn(conn_from({10, 0, 0, 2}, [])) == "10.0.0.2"
    assert ClientIP.from_conn(conn_from({10, 0, 0, 2}, [{"x-forwarded-for", "garbage"}])) == "10.0.0.2"
    assert ClientIP.from_conn(conn_from({10, 0, 0, 2}, [{"x-forwarded-for", " , "}])) == "10.0.0.2"
  end

  test "finding 2: REVIEWRELAY_TRUSTED_PROXIES replaces the private default ranges" do
    System.put_env("REVIEWRELAY_TRUSTED_PROXIES", "198.51.100.0/24, 2001:db8::/32")
    assert ClientIP.from_conn(conn_from({198, 51, 100, 7}, [{"x-forwarded-for", "203.0.113.9"}])) == "203.0.113.9"
    assert ClientIP.from_conn(conn_from({10, 0, 0, 2}, [{"x-forwarded-for", "203.0.113.9"}])) == "10.0.0.2"
    assert ClientIP.trusted_proxy?("2001:db8:1::5")
    refute ClientIP.trusted_proxy?("2001:db9::5")
  end

  test "finding 2: garbage headers cannot escape the login IP limit", %{conn: conn} do
    ReviewRelay.Fixtures.Auth.server_admin_fixture()

    for n <- 1..IpThrottle.limit("login").max do
      conn
      |> Map.put(:remote_ip, {198, 51, 100, 30})
      |> put_req_header("x-forwarded-for", "garbage-#{n}")
      |> post("/api/auth/login", %{"email" => "nobody#{n}@example.test", "password" => "wrong-password"})
    end

    assert IpThrottle.status("login", "198.51.100.30").blocked
  end
end
