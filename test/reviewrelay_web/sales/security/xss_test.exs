defmodule ReviewRelayWeb.Sales.Security.XssTest do
  @moduledoc """
  QA: user- and Apple-controlled strings (app names, product titles, SKUs, release versions, listing texts, keyword
  terms, suggestions, AI output) are rendered escaped on every new page, and CSV cells are protected against formula
  injection.
  """
  use ReviewRelayWeb.ConnCase, async: false

  import ReviewRelay.SalesFixtures
  import ReviewRelay.SalesIntelFixtures, only: [insert_daily: 4]

  alias ReviewRelay.Sales.{Export, Filters}

  @evil_img ~S|<img src=x onerror=alert(1)>|
  @evil_script ~S|"><script>alert(2)</script>|
  @evil_svg ~S|</text><script>alert(3)</script>|

  setup %{conn: conn} do
    tenant = TestTenants.a()
    app = app_fixture(tenant, %{name: @evil_img})
    # The source belongs to a store account, so the account's sales tab renders it (and the account name).
    connection = ReviewRelay.ReviewsFixtures.asc_connection_fixture(tenant, %{name: @evil_svg})

    source =
      source_fixture(tenant, %{status: "ok", name: @evil_script, connection_id: connection.id, last_error: @evil_img})

    day = Date.add(Filters.pacific_today(), -2)

    insert_daily(tenant, source, app, [
      %{report_date: day, kind: "download", units: 50},
      %{report_date: day, kind: "iap", units: 5, proceeds_currency: "EUR", proceeds: Decimal.new("9.99")}
    ])

    fact_fixture(tenant, source, app, %{report_date: day, title: @evil_script, sku: @evil_svg, product_kind: "iap"})
    product_fixture(tenant, source, app, %{title: @evil_script, sku: @evil_svg})
    insight_fixture(tenant, app, %{release_version: @evil_script, metric: @evil_svg})

    report_fixture(tenant, app, %{
      summary_text: Jason.encode!(%{de: @evil_script, en: @evil_script}),
      recommendations_json: Jason.encode!([%{code: "x", de: @evil_script, en: @evil_script, evidence: %{}}])
    })

    listing_fixture(tenant, app, %{name: @evil_img, subtitle: @evil_script, keywords: @evil_svg})
    suggestion_fixture(tenant, app, %{suggested_text: @evil_script, rationale: @evil_img})
    keyword_idea_fixture(tenant, app, %{term: @evil_script})

    %{conn: conn, tenant: tenant, app: app, connection: connection, source: source, admin: TestTenants.admin(tenant)}
  end

  defp dangerous?(html) do
    html
    |> then(&Regex.replace(~r/<script[^>]*>.*?<\/script>/s, &1, ""))
    |> then(fn stripped ->
      String.contains?(stripped, "<img src=x") or String.contains?(stripped, "<script>alert") or
        String.contains?(html, "</text><script>alert")
    end)
  end

  test "hostile strings are escaped on every page", ctx do
    conn = log_in_user(ctx.conn, ctx.tenant, ctx.admin)

    paths =
      ["/sales", "/sales/apps/#{ctx.app.id}", "/sales/insights", "/sales/reports", "/aso"] ++
        ["/stores", "/stores/apple/#{ctx.connection.id}?tab=sales", "/settings/sales/access"] ++
        for tab <- ~w(listing analysis suggestions keywords localizations conversion),
            do: "/aso/apps/#{ctx.app.id}?tab=#{tab}"

    for locale <- ["de", "en"], path <- paths do
      {:ok, view, html} = conn |> put_req_cookie("reviewrelay_locale", locale) |> live(path)
      html = html <> render_async(view, 20_000)
      bad = dangerous?(html)
      refute bad, "#{path} (#{locale}) renders hostile markup unescaped"
    end

    # the account page really shows the hostile source (and its raw error under the technical details)
    {:ok, view, _html} = live(conn, "/stores/apple/#{ctx.connection.id}?tab=sales")
    assert has_element?(view, "#source-#{ctx.source.id} .admTech pre")

    [report] = Ash.read!(ReviewRelay.Sales.SalesReport, sys(ctx.tenant))
    {:ok, view, html} = live(conn, "/sales/reports/#{report.id}")
    html = html <> render_async(view, 20_000)
    bad = dangerous?(html)
    refute bad, "report page renders hostile markup unescaped"
  end

  test "the CSV neutralises formulas and keeps commas, quotes and line breaks inside one cell" do
    line = fn cells -> cells |> Export.encode_row() |> IO.iodata_to_binary() end

    for evil <- ["=cmd|' /C calc'!A0", "+1+1", "-2+3", "@SUM(1)", "\tTAB", "\rCR"] do
      assert line.([evil]) =~ ~r/\A"?'/
    end

    assert line.(["a,b"]) == ~s("a,b"\r\n)
    assert line.([~s(say "hi")]) == ~s("say ""hi"""\r\n)
    assert line.(["two\nlines"]) == "\"two\nlines\"\r\n"
    assert line.([nil, 0, 1.5, Decimal.new("-3.20"), ~D[2026-01-02]]) == ",0,1.5,-3.20,2026-01-02\r\n"
  end

  test "products with hostile titles survive the CSV export", ctx do
    actor = actor_for(ctx.tenant, "admin")
    filters = ReviewRelay.SalesIntelFixtures.filters(%{from: Date.add(ReviewRelay.SalesIntelFixtures.today(), -10)})
    {:ok, stream, _} = Export.csv_stream(actor, :products, filters, today: ReviewRelay.SalesIntelFixtures.today())
    csv = stream |> Enum.to_list() |> IO.iodata_to_binary()
    refute csv =~ ~r/(^|,|\n)=/
  end
end
