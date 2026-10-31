defmodule ReviewRelay.Auth.SecurityTest do
  # Port of the auth checks in src/scripts/security-test.ts.
  use ReviewRelay.DataCase, async: false

  import ReviewRelay.Fixtures.Auth

  alias ReviewRelay.Auth.{ClientIP, IpThrottle, LoginThrottle, StepUp}

  describe "security-test: persistent login throttle" do
    test "blocks at the 10th failure, not before, and a success clears it" do
      scope = "tenant:test"
      account = "user-1"

      for i <- 1..9 do
        refute LoginThrottle.record_failure(scope, account).blocked, "blocked too early at failure #{i}"
      end

      refute LoginThrottle.status(scope, account).blocked
      assert LoginThrottle.record_failure(scope, account).blocked
      assert %{blocked: true, retry_after_seconds: seconds} = LoginThrottle.status(scope, account)
      assert seconds > 0 and seconds <= 15 * 60
      LoginThrottle.clear(scope, account)
      refute LoginThrottle.status(scope, account).blocked
    end

    test "keys are hashed and the account is case-insensitive" do
      LoginThrottle.record_failure("tenant-directory", "Person@Example.com")
      assert [row] = Ash.read!(ReviewRelay.Control.LoginThrottle, actor: ReviewRelay.Actor.system())
      assert row.key_hash == LoginThrottle.key_hash("tenant-directory", "person@example.com")
      refute row.key_hash =~ "example"
    end
  end

  describe "security-test: client IP from trusted proxy hops" do
    setup do
      on_exit(fn ->
        System.delete_env("REVIEWRELAY_TRUSTED_PROXY_HOPS")
        System.delete_env("REVIEWRELAY_CLIENT_IP_HEADER")
      end)
    end

    test "default (1 hop) takes the address appended by the proxy and normalizes it" do
      xff = &[{"x-forwarded-for", &1}]
      assert ClientIP.from_headers(xff.("6.6.6.6, 203.0.113.9")) == "203.0.113.9"
      assert ClientIP.from_headers(xff.("203.0.113.9:51234")) == "203.0.113.9"

      assert ClientIP.from_headers(xff.("2001:db8:1:2:aaaa::1")) ==
               ClientIP.from_headers(xff.("[2001:db8:1:2:bbbb::7]:443"))

      assert ClientIP.from_headers(xff.("2001:db8:1:2::1")) == "2001:db8:1:2::/64"
      assert ClientIP.from_headers(xff.("::ffff:198.51.100.4")) == "198.51.100.4"
      assert ClientIP.from_headers(xff.("not-an-ip")) == nil
      assert ClientIP.from_headers([]) == nil
    end

    test "two trusted hops skip the inner proxy; REVIEWRELAY_CLIENT_IP_HEADER wins" do
      System.put_env("REVIEWRELAY_TRUSTED_PROXY_HOPS", "2")
      assert ClientIP.from_headers([{"x-forwarded-for", "6.6.6.6, 198.51.100.7, 10.0.0.2"}]) == "198.51.100.7"
      System.put_env("REVIEWRELAY_TRUSTED_PROXY_HOPS", "1")
      System.put_env("REVIEWRELAY_CLIENT_IP_HEADER", "cf-connecting-ip")

      assert ClientIP.from_headers([{"x-forwarded-for", "6.6.6.6"}, {"cf-connecting-ip", "198.51.100.8"}]) ==
               "198.51.100.8"
    end
  end

  describe "security-test: per-IP throttle" do
    test "failure bucket blocks at its limit, per address and bucket" do
      limit = IpThrottle.limit("login").max
      for _ <- 1..(limit - 1), do: IpThrottle.record("login", "203.0.113.50")
      refute IpThrottle.status("login", "203.0.113.50").blocked
      IpThrottle.record("login", "203.0.113.50")
      assert %{blocked: true, retry_after_seconds: seconds} = IpThrottle.status("login", "203.0.113.50")
      assert seconds >= 1
      refute IpThrottle.status("login", "203.0.113.51").blocked
      refute IpThrottle.status("mfa", "203.0.113.50").blocked
    end

    test "security review finding 2: an unknown client address is never unlimited (shared bucket)" do
      for _ <- 1..IpThrottle.limit("login").max, do: IpThrottle.record("login", nil)
      assert IpThrottle.status("login", nil).blocked
    end

    test "request-counted bucket counts every request" do
      for _ <- 1..IpThrottle.limit("passkey-options").max do
        refute IpThrottle.consume("passkey-options", "203.0.113.60").blocked
      end

      assert IpThrottle.consume("passkey-options", "203.0.113.60").blocked
    end

    test "password step-up respects the per-IP step-up bucket" do
      admin = server_admin_fixture()
      for _ <- 1..IpThrottle.limit("step-up").max, do: IpThrottle.record("step-up", "203.0.113.70")

      assert {:error, :reauth_required} =
               StepUp.verify_server(admin.id, %{password: ReviewRelay.TestTenants.password()}, "203.0.113.70")

      assert :ok = StepUp.verify_server(admin.id, %{password: ReviewRelay.TestTenants.password()}, "203.0.113.71")
    end
  end

  test "security-test: control security tables exist and the login directory is email-only and unique" do
    %{rows: rows} =
      ReviewRelay.Repo.query!("SELECT table_name FROM information_schema.tables WHERE table_schema = 'public'")

    tables = MapSet.new(rows, fn [name] -> name end)

    for table <- ~w(login_directory login_throttles server_webauthn_credentials server_webauthn_challenges
                    mfa_totp_replay_guard revoked_sessions account_session_epoch ip_throttles security_step_up_windows) do
      assert MapSet.member?(tables, table), "control table #{table} is missing"
    end

    %{rows: columns} =
      ReviewRelay.Repo.query!("SELECT column_name FROM information_schema.columns WHERE table_name = 'login_directory'")

    columns = List.flatten(columns)
    assert "email_digest" in columns
    refute "username_digest" in columns

    %{rows: indexes} =
      ReviewRelay.Repo.query!("SELECT indexdef FROM pg_indexes WHERE tablename = 'login_directory'")

    assert Enum.any?(List.flatten(indexes), &(&1 =~ "UNIQUE" and &1 =~ "email_digest"))
  end

  test "security-test: UserError is shown in the viewer's language" do
    error = ReviewRelay.UserError.new("Name fehlt.", "Name is missing.")
    assert ReviewRelayWeb.I18n.error_message(error, "en") == "Name is missing."
    assert ReviewRelayWeb.I18n.error_message(error, "de") == "Name fehlt."
  end
end
