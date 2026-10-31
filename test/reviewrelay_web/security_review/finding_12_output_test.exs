defmodule ReviewRelayWeb.SecurityReview.Finding12OutputTest do
  # Security review finding 12: CSV formula injection, http(s)-only external links, generic errors.
  use ReviewRelay.DataCase, async: false

  alias ReviewRelay.Reviews.Export
  alias ReviewRelayWeb.Format

  defmodule CrashingAnalyst do
    def search_reviews(_tenant_id, _actor, _query, _limit), do: raise("SELECT secret FROM internal_table failed")
  end

  test "finding 12: CSV cells that start a formula are neutralized" do
    assert Export.csv_cell("=HYPERLINK(\"https://evil\")") == ~s|"'=HYPERLINK(""https://evil"")"|
    assert Export.csv_cell("+1") == ~s|"'+1"|
    assert Export.csv_cell("-2+3") == ~s|"'-2+3"|
    assert Export.csv_cell("@SUM(A1)") == ~s|"'@SUM(A1)"|
    assert Export.csv_cell("\tcmd") == ~s|"'\tcmd"|
    assert Export.csv_cell("Great app") == ~s|"Great app"|
    assert Export.csv_cell(-1) == ~s|"-1"|
  end

  test "finding 12: only absolute http(s) URLs become links" do
    assert Format.external_href("https://github.com/o/r/issues/1") == "https://github.com/o/r/issues/1"
    assert Format.external_href("http://tickets.example/1") == "http://tickets.example/1"
    assert Format.external_href("javascript:alert(1)") == nil
    assert Format.external_href(" JavaScript:alert(1)") == nil
    assert Format.external_href("data:text/html,<script>") == nil
    assert Format.external_href("//evil.example") == nil
    assert Format.external_href(nil) == nil
  end

  test "finding 12: internal error text is not shown to users or API clients" do
    assert ReviewRelayWeb.I18n.error_message(%RuntimeError{message: "ERROR 42P01 relation x"}, "en") ==
             "The action failed."

    previous = Application.get_env(:reviewrelay, :public_contracts)
    Application.put_env(:reviewrelay, :public_contracts, %{analyst: CrashingAnalyst})
    on_exit(fn -> Application.put_env(:reviewrelay, :public_contracts, previous || %{}) end)

    tenant = TestTenants.a()
    actor = %{actor(tenant, TestTenants.admin(tenant)) | kind: :api_token, scopes: ["reviews:read"]}

    assert {:error, "Internal error"} = ReviewRelay.Public.MCP.call("reviews_search", %{"query" => "x"}, actor)
  end
end
