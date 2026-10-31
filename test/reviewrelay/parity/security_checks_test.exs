defmodule ReviewRelay.Parity.SecurityChecksTest do
  # Ports of src/scripts/security-test.ts cases without an ExUnit test so far: :46 hex/mapped reserved addresses,
  # :52-58 REVIEWRELAY_BASE_URL wins over spoofed forwarded headers, :136-137 service-account validation,
  # :139-141 sanitized upstream error details (≤ 300 characters).
  use ExUnit.Case, async: false

  import Plug.Conn
  import Plug.Test, only: [conn: 2]

  alias ReviewRelay.ExternalHTTP
  alias ReviewRelay.Reviews.GooglePlay

  test "security-test.ts:46: mapped/translated/hex IPv6 forms of reserved addresses are private/reserved" do
    reserved = [
      "::1",
      "fc00::1",
      "100.64.0.1",
      "::ffff:127.0.0.1",
      "::ffff:7f00:1",
      "::ffff:c0a8:0101",
      "64:ff9b::7f00:1",
      "2001:db8::1",
      "2002:7f00:1::"
    ]

    for address <- reserved,
        do: assert(ExternalHTTP.private_or_reserved?(address), "#{address} was not classified as private/reserved")

    refute ExternalHTTP.private_or_reserved?("8.8.8.8")
  end

  describe "security-test.ts:52-58: public base URL" do
    setup do
      previous = System.get_env("REVIEWRELAY_BASE_URL")

      on_exit(fn ->
        if previous,
          do: System.put_env("REVIEWRELAY_BASE_URL", previous),
          else: System.delete_env("REVIEWRELAY_BASE_URL")
      end)
    end

    defp spoofed do
      conn = conn(:get, "http://internal:3100/x")

      %{conn | host: "attacker.example", req_headers: [{"host", "attacker.example"} | conn.req_headers]}
      |> put_req_header("x-forwarded-host", "evil.example")
      |> put_req_header("x-forwarded-proto", "http")
    end

    test "REVIEWRELAY_BASE_URL takes precedence over Host/X-Forwarded-* headers" do
      System.put_env("REVIEWRELAY_BASE_URL", "https://reviews.example.com/")
      assert ReviewRelayWeb.PublicURL.base_url(spoofed()) == "https://reviews.example.com"
    end

    test "a non-http base URL is ignored; without it the request origin is the fallback" do
      System.put_env("REVIEWRELAY_BASE_URL", "javascript:alert(1)")
      assert ReviewRelayWeb.PublicURL.configured_base_url() == nil
      System.delete_env("REVIEWRELAY_BASE_URL")
      assert ReviewRelayWeb.PublicURL.base_url(spoofed()) == "http://evil.example"
    end
  end

  describe "security-test.ts:136-141: Google service account and upstream error details" do
    @base %{
      "type" => "service_account",
      "client_email" => "svc@example.iam.gserviceaccount.com",
      "private_key" => "-----BEGIN PRIVATE KEY-----\nabc\n-----END PRIVATE KEY-----\n",
      "token_uri" => "https://oauth2.googleapis.com/token"
    }

    test "a service account without private key and invalid JSON are rejected with a bilingual UserError" do
      assert {:ok, _} = GooglePlay.validate_service_account(@base)

      assert {:error, %ReviewRelay.UserError{de: de, en: en}} =
               GooglePlay.validate_service_account(Map.delete(@base, "private_key"))

      assert de =~ "private_key" and en =~ "private_key"

      assert {:error, %ReviewRelay.UserError{en: en}} = GooglePlay.validate_service_account("{not json")
      assert en =~ "not valid JSON"
    end

    test "upstream error bodies are reduced to a short structured message, never stored raw" do
      html = ExternalHTTP.upstream_error_detail(%{body: "<html>" <> String.duplicate("x", 50_000) <> "</html>"})
      assert html == ""

      oauth =
        ExternalHTTP.upstream_error_detail(%{
          body:
            Jason.encode!(%{
              error: "invalid_grant",
              error_description: "Invalid JWT\u0000 Signature.\n" <> String.duplicate("y", 1000)
            })
        })

      assert String.starts_with?(oauth, "invalid_grant: Invalid JWT Signature.")
      assert String.length(oauth) <= 300
      refute oauth =~ ~r/[\x{0000}-\x{001f}]/u
    end
  end
end
