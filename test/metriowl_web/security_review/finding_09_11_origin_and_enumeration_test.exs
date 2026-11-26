defmodule MetriOwlWeb.SecurityReview.Finding09And11Test do
  # Security review finding 9 (origin for WebAuthn/OIDC from METRIOWL_BASE_URL, forwarded headers only from
  # trusted proxies) and finding 11 (no cross-tenant email enumeration).
  use MetriOwlWeb.ConnCase, async: false

  import MetriOwl.Fixtures.Auth

  alias MetriOwl.Auth.Users
  alias MetriOwlWeb.{PasskeyController, RequestInfo}

  setup do
    on_exit(fn -> System.delete_env("METRIOWL_BASE_URL") end)
  end

  defp conn_from(peer, headers) do
    Enum.reduce(headers, %{build_conn() | remote_ip: peer}, fn {k, v}, c -> put_req_header(c, k, v) end)
  end

  test "finding 9: the WebAuthn relying party follows METRIOWL_BASE_URL, not forwarded headers" do
    conn = conn_from({10, 0, 0, 2}, [{"x-forwarded-host", "evil.example"}, {"x-forwarded-proto", "https"}])
    System.put_env("METRIOWL_BASE_URL", "https://app.metriowl.com/")

    assert {:ok, %{origin: "https://app.metriowl.com", rp_id: "app.metriowl.com"}} =
             PasskeyController.relying_party(conn)

    assert MetriOwlWeb.OidcController.base_url(conn) == "https://app.metriowl.com"
  end

  test "finding 9: forwarded host and proto count only from a trusted proxy" do
    headers = [{"x-forwarded-host", "evil.example"}, {"x-forwarded-proto", "https"}]
    direct = %{conn_from({198, 51, 100, 9}, headers) | host: "app.example"}
    proxied = %{conn_from({10, 0, 0, 2}, headers) | host: "app.example"}

    assert RequestInfo.origin(direct) == "http://app.example"
    assert RequestInfo.origin(proxied) == "https://evil.example"
    assert {:ok, %{origin: "http://app.example"}} = PasskeyController.relying_party(direct)
  end

  test "finding 11: an email used in another tenant gets the same generic answer as one in this tenant" do
    a = TestTenants.a()
    {actor, _} = session_actor(a, TestTenants.admin(a))
    other_tenant = user_fixture(TestTenants.b())
    same_tenant = user_fixture(a)

    params = fn email ->
      %{"displayName" => "X", "email" => email, "password" => "initial-password-1", "role" => "viewer"}
    end

    assert {:error, error, detail} = Users.create(actor, params.(other_tenant.email), nil)
    assert {:error, ^error, ^detail} = Users.create(actor, params.(same_tenant.email), nil)
    assert error.en == "This email address cannot be used."
    refute error.en <> detail.en =~ "server"
  end
end
