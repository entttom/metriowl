defmodule MetriOwl.SalesAppleFixtures do
  @moduledoc """
  Test helpers of the Apple sales import: realistic report samples (tab separated, gzip with `:zlib.gzip/1`), an App
  Store Connect connection/app/source setup and a `Req.Test` stub that serves reports by path and records requests.
  """

  alias MetriOwl.{Fixtures, ReviewsFixtures, SalesFixtures}

  @sales_headers [
    "Provider",
    "Provider Country",
    "SKU",
    "Developer",
    "Title",
    "Version",
    "Product Type Identifier",
    "Units",
    "Developer Proceeds",
    "Begin Date",
    "End Date",
    "Customer Currency",
    "Country Code",
    "Currency of Proceeds",
    "Apple Identifier",
    "Customer Price",
    "Promo Code",
    "Parent Identifier",
    "Subscription",
    "Period",
    "Category",
    "CMB",
    "Device",
    "Supported Platforms",
    "Proceeds Reason",
    "Preserved Pricing",
    "Client",
    "Order Type"
  ]

  @doc "Apple Identifier of the sample app."
  def apple_id, do: "1500000001"

  @doc "Pacific report day formatted the way Apple does in Sales reports (`MM/DD/YYYY`)."
  def mdy(%Date{} = date), do: Calendar.strftime(date, "%m/%d/%Y")

  # ------------------------------------------------------------------------------------------------ samples

  @doc """
  One Sales/Summary row as a map with the Apple header names; defaults to a paid iPhone download in Germany (EUR).
  Overrides use the header names (`"Units" => "-1"`).
  """
  def sales_row(date, overrides \\ %{}) do
    Map.merge(
      %{
        "Provider" => "APPLE",
        "Provider Country" => "US",
        "SKU" => "com.example.pulse",
        "Developer" => "Example GmbH",
        "Title" => "Pulse",
        "Version" => "2.1",
        "Product Type Identifier" => "1",
        "Units" => "2",
        "Developer Proceeds" => "0.70",
        "Begin Date" => mdy(date),
        "End Date" => mdy(date),
        "Customer Currency" => "EUR",
        "Country Code" => "DE",
        "Currency of Proceeds" => "EUR",
        "Apple Identifier" => apple_id(),
        "Customer Price" => "0.99",
        "Promo Code" => "",
        "Parent Identifier" => "",
        "Subscription" => "",
        "Period" => "",
        "Category" => "Lifestyle",
        "CMB" => "",
        "Device" => "iPhone",
        "Supported Platforms" => "iOS",
        "Proceeds Reason" => "",
        "Preserved Pricing" => "",
        "Client" => "",
        "Order Type" => ""
      },
      overrides
    )
  end

  @doc """
  A varied day: paid download, free download (type `1F`), re-download (`3`), update (`7`), a refund (negative units),
  USD and JPY sales, an in-app purchase with a parent identifier and a new and a renewed auto-renewable subscription.
  """
  def sales_day_rows(date) do
    [
      sales_row(date),
      sales_row(date, %{
        "Product Type Identifier" => "1F",
        "Units" => "40",
        "Developer Proceeds" => "0",
        "Customer Price" => "0",
        "Currency of Proceeds" => "",
        "Country Code" => "US",
        "Customer Currency" => "USD"
      }),
      sales_row(date, %{
        "Product Type Identifier" => "3",
        "Units" => "5",
        "Developer Proceeds" => "0",
        "Customer Price" => "0"
      }),
      sales_row(date, %{
        "Product Type Identifier" => "7",
        "Units" => "11",
        "Developer Proceeds" => "0",
        "Customer Price" => "0"
      }),
      sales_row(date, %{"Units" => "-1"}),
      sales_row(date, %{
        "Units" => "3",
        "Developer Proceeds" => "0.70",
        "Customer Price" => "0.99",
        "Customer Currency" => "USD",
        "Currency of Proceeds" => "USD",
        "Country Code" => "US"
      }),
      sales_row(date, %{
        "Units" => "4",
        "Developer Proceeds" => "70",
        "Customer Price" => "120",
        "Customer Currency" => "JPY",
        "Currency of Proceeds" => "JPY",
        "Country Code" => "JP"
      }),
      sales_row(date, %{
        "SKU" => "pulse.pro",
        "Title" => "Pulse Pro",
        "Product Type Identifier" => "IA1",
        "Units" => "2",
        "Developer Proceeds" => "2.10",
        "Customer Price" => "2.99",
        "Apple Identifier" => "1500000099",
        "Parent Identifier" => "com.example.pulse"
      }),
      sales_row(date, %{
        "SKU" => "pulse.monthly",
        "Title" => "Pulse Monthly",
        "Product Type Identifier" => "IAY",
        "Units" => "1",
        "Developer Proceeds" => "3.50",
        "Customer Price" => "4.99",
        "Apple Identifier" => "1500000100",
        "Parent Identifier" => "com.example.pulse",
        "Subscription" => "New",
        "Period" => "1 Month"
      }),
      sales_row(date, %{
        "SKU" => "pulse.monthly",
        "Title" => "Pulse Monthly",
        "Product Type Identifier" => "IAY",
        "Units" => "6",
        "Developer Proceeds" => "3.50",
        "Customer Price" => "4.99",
        "Apple Identifier" => "1500000100",
        "Parent Identifier" => "com.example.pulse",
        "Subscription" => "Renewal",
        "Period" => "1 Month"
      })
    ]
  end

  @doc "Sales/Summary TSV. `opts`: `:headers` (column order/subset), `:extra` (extra columns `%{name => value}`), `:eol`, `:total_lines`."
  def sales_tsv(rows, opts \\ []) do
    headers = Keyword.get(opts, :headers, @sales_headers)
    extra = Keyword.get(opts, :extra, %{})
    eol = Keyword.get(opts, :eol, "\n")
    all = headers ++ Map.keys(extra)

    lines =
      Enum.map(rows, fn row -> Enum.map_join(all, "\t", &(Map.get(row, &1) || Map.get(extra, &1, ""))) end)

    Enum.join([Enum.join(all, "\t") | lines], eol) <> eol
  end

  def sales_headers, do: @sales_headers

  @sub_event_headers [
    "Event Date",
    "Event",
    "App Name",
    "App Apple ID",
    "Subscription Name",
    "Subscription Apple ID",
    "Subscription Group ID",
    "Standard Subscription Duration",
    "Subscription Offer Type",
    "Subscription Offer Duration",
    "Marketing Opt-In",
    "Preserved Pricing",
    "Proceeds Reason",
    "Consecutive Paid Periods",
    "Original Start Date",
    "Client",
    "Device",
    "State",
    "Country",
    "Days Before Canceling",
    "Cancellation Reason",
    "Days Canceled",
    "Quantity"
  ]

  def sub_event_row(date, overrides \\ %{}) do
    Map.merge(
      %{
        "Event Date" => Date.to_iso8601(date),
        "Event" => "Renew",
        "App Name" => "Pulse",
        "App Apple ID" => apple_id(),
        "Subscription Name" => "Pulse Monthly",
        "Subscription Apple ID" => "1500000100",
        "Subscription Group ID" => "20999999",
        "Standard Subscription Duration" => "1 Month",
        "Subscription Offer Type" => "",
        "Device" => "iPhone",
        "Country" => "DE",
        "Cancellation Reason" => "",
        "Quantity" => "3"
      },
      overrides
    )
  end

  def sub_event_tsv(rows) do
    lines = Enum.map(rows, fn row -> Enum.map_join(@sub_event_headers, "\t", &Map.get(row, &1, "")) end)
    Enum.join([Enum.join(@sub_event_headers, "\t") | lines], "\n") <> "\n"
  end

  @sub_state_headers [
    "App Name",
    "App Apple ID",
    "Subscription Name",
    "Subscription Apple ID",
    "Standard Subscription Duration",
    "Customer Price",
    "Customer Currency",
    "Developer Proceeds",
    "Proceeds Currency",
    "Country",
    "Active Standard Price Subscriptions",
    "Active Free Trial Introductory Offer Subscriptions",
    "Active Pay Up Front Introductory Offer Subscriptions",
    "Active Pay As You Go Introductory Offer Subscriptions",
    "Free Trial Offer Subscriptions",
    "Billing Retry",
    "Grace Period",
    "Subscribers"
  ]

  def sub_state_row(overrides \\ %{}) do
    Map.merge(
      %{
        "App Name" => "Pulse",
        "App Apple ID" => apple_id(),
        "Subscription Name" => "Pulse Monthly",
        "Subscription Apple ID" => "1500000100",
        "Standard Subscription Duration" => "1 Month",
        "Customer Price" => "4.99",
        "Customer Currency" => "EUR",
        "Country" => "DE",
        "Active Standard Price Subscriptions" => "10",
        "Active Free Trial Introductory Offer Subscriptions" => "2",
        "Billing Retry" => "1",
        "Grace Period" => "0",
        "Subscribers" => "13"
      },
      overrides
    )
  end

  def sub_state_tsv(rows) do
    lines = Enum.map(rows, fn row -> Enum.map_join(@sub_state_headers, "\t", &Map.get(row, &1, "")) end)
    Enum.join([Enum.join(@sub_state_headers, "\t") | lines], "\n") <> "\n"
  end

  @finance_headers [
    "Start Date",
    "End Date",
    "UPC",
    "ISRC/ISBN",
    "Vendor Identifier",
    "Quantity",
    "Partner Share",
    "Extended Partner Share",
    "Partner Share Currency",
    "Customer Price",
    "Customer Currency",
    "Sale or Return",
    "Apple Identifier",
    "Title",
    "Product Type Identifier",
    "Country Of Sale",
    "Pre-order Flag",
    "Promo Code"
  ]

  def finance_row(overrides \\ %{}) do
    Map.merge(
      %{
        "Start Date" => "10/01/2026",
        "End Date" => "10/31/2026",
        "Vendor Identifier" => "com.example.pulse",
        "Quantity" => "10",
        "Partner Share" => "0.70",
        "Extended Partner Share" => "7.00",
        "Partner Share Currency" => "EUR",
        "Customer Price" => "0.99",
        "Customer Currency" => "EUR",
        "Sale or Return" => "S",
        "Apple Identifier" => apple_id(),
        "Title" => "Pulse",
        "Product Type Identifier" => "1",
        "Country Of Sale" => "DE"
      },
      overrides
    )
  end

  @doc "Finance TSV with the trailing `Total_Rows` / `Total_Amount` lines (`total_rows: n` overrides the count)."
  def finance_tsv(rows, opts \\ []) do
    lines = Enum.map(rows, fn row -> Enum.map_join(@finance_headers, "\t", &Map.get(row, &1, "")) end)
    total = Keyword.get(opts, :total_rows, length(rows))
    trailer = if total == :none, do: [], else: ["Total_Rows\t#{total}", "Total_Amount\t0.00"]
    Enum.join([Enum.join(@finance_headers, "\t") | lines] ++ trailer, "\n") <> "\n"
  end

  @doc """
  Consolidated finance report (region `ZZ`) as Apple delivers it: data rows, `Total_Rows` and a summary per country with
  its own header line. Options as `finance_tsv/2`.
  """
  def consolidated_finance_tsv(rows, opts \\ []) do
    total = Keyword.get(opts, :total_rows, length(rows))

    countries =
      rows
      |> Enum.group_by(&{&1["Country Of Sale"], &1["Partner Share Currency"]})
      |> Enum.map(fn {{country, currency}, group} ->
        quantity = group |> Enum.map(&String.to_integer(&1["Quantity"])) |> Enum.sum()
        share = group |> Enum.map(&Decimal.new(&1["Extended Partner Share"])) |> Enum.reduce(&Decimal.add/2)
        Enum.join([country, currency, quantity, share], "\t")
      end)

    summary = ["Country Of Sale\tPartner Share Currency\tQuantity\tExtended Partner Share" | countries]
    finance_tsv(rows, total_rows: :none) <> Enum.join(["Total_Rows\t#{total}" | summary], "\n") <> "\n"
  end

  def discovery_tsv(rows) do
    headers = [
      "Date",
      "App Name",
      "App Apple Identifier",
      "Event",
      "Page Type",
      "Source Type",
      "Engagement Type",
      "Device",
      "Platform Version",
      "Territory",
      "Counts",
      "Unique Counts"
    ]

    table(headers, rows)
  end

  def discovery_row(date, overrides \\ %{}) do
    Map.merge(
      %{
        "Date" => Date.to_iso8601(date),
        "App Name" => "Pulse",
        "App Apple Identifier" => apple_id(),
        "Event" => "Impression",
        "Page Type" => "Product page",
        "Source Type" => "App Store search",
        "Engagement Type" => "",
        "Device" => "iPhone",
        "Platform Version" => "iOS 18.0",
        "Territory" => "DE",
        "Counts" => "100",
        "Unique Counts" => "80"
      },
      overrides
    )
  end

  def downloads_tsv(rows) do
    headers = [
      "Date",
      "App Name",
      "App Apple Identifier",
      "Download Type",
      "App Version",
      "Device",
      "Platform Version",
      "Source Type",
      "Page Type",
      "Pre-Order",
      "Territory",
      "Counts"
    ]

    table(headers, rows)
  end

  def downloads_row(date, overrides \\ %{}) do
    Map.merge(
      %{
        "Date" => Date.to_iso8601(date),
        "App Name" => "Pulse",
        "App Apple Identifier" => apple_id(),
        "Download Type" => "First-time Download",
        "App Version" => "2.1",
        "Device" => "iPhone",
        "Platform Version" => "iOS 18.0",
        "Source Type" => "App Store search",
        "Page Type" => "Product page",
        "Pre-Order" => "",
        "Territory" => "DE",
        "Counts" => "30"
      },
      overrides
    )
  end

  defp table(headers, rows) do
    lines = Enum.map(rows, fn row -> Enum.map_join(headers, "\t", &Map.get(row, &1, "")) end)
    Enum.join([Enum.join(headers, "\t") | lines], "\n") <> "\n"
  end

  def gzip(text), do: :zlib.gzip(text)

  # ------------------------------------------------------------------------------------------------ setup

  @doc """
  Connection (fresh EC key), an app with `apple_id` and a source with a vendor number for the tenant.
  Returns `%{connection:, app:, source:}`; `source_attrs` override source fields.
  """
  def setup_source(tenant, source_attrs \\ %{}) do
    connection = ReviewsFixtures.asc_connection_fixture(tenant)
    app = Fixtures.app_fixture(tenant, %{connection_id: connection.id, apple_id: apple_id(), name: "Pulse"})

    source =
      SalesFixtures.source_fixture(
        tenant,
        Map.merge(
          %{
            connection_id: connection.id,
            status: "new",
            history_from: Date.add(MetriOwl.Sales.Filters.pacific_today(), -10)
          },
          Map.new(source_attrs)
        )
      )

    %{connection: connection, app: app, source: source}
  end

  @doc """
  Stubs `MetriOwl.ExternalHTTP` for api.appstoreconnect.apple.com. `handler` is called with a map
  `%{method:, path:, query: %{}, host:, auth: bearer token | nil, body: decoded JSON | nil}` and returns
  `{:report, tsv}` (200, gzip), `{:plain, tsv}` (200, uncompressed), `{:json, status, map}`, `{:status, status}`,
  `{:status, status, headers}` or `{:raw, status, body, headers}`. Every request is sent to `pid` as `{:apple, request}`.
  """
  def stub_apple(handler, pid \\ self()) do
    Req.Test.stub(MetriOwl.ExternalHTTP, fn conn ->
      conn = Plug.Parsers.call(conn, Plug.Parsers.init(parsers: [:json], json_decoder: Jason, pass: ["*/*"]))

      request = %{
        method: conn.method,
        host: conn.host,
        path: conn.request_path,
        query: URI.decode_query(conn.query_string),
        auth: conn |> Plug.Conn.get_req_header("authorization") |> List.first(),
        body: if(match?(%{}, conn.body_params) and conn.body_params != %{}, do: conn.body_params)
      }

      send(pid, {:apple, request})
      respond(conn, handler.(request))
    end)
  end

  defp respond(conn, {:report, tsv}), do: Plug.Conn.send_resp(conn, 200, :zlib.gzip(tsv))
  defp respond(conn, {:plain, tsv}), do: Plug.Conn.send_resp(conn, 200, tsv)
  defp respond(conn, {:status, status}), do: Plug.Conn.send_resp(conn, status, "")

  defp respond(conn, {:status, status, headers}) do
    conn = Enum.reduce(headers, conn, fn {k, v}, conn -> Plug.Conn.put_resp_header(conn, k, v) end)
    Plug.Conn.send_resp(conn, status, "")
  end

  defp respond(conn, {:json, status, map}) do
    conn |> Plug.Conn.put_resp_content_type("application/json") |> Plug.Conn.send_resp(status, Jason.encode!(map))
  end

  defp respond(conn, {:raw, status, body, headers}) do
    conn = Enum.reduce(headers, conn, fn {k, v}, conn -> Plug.Conn.put_resp_header(conn, k, v) end)
    Plug.Conn.send_resp(conn, status, body)
  end

  @doc "All `{:apple, request}` messages in the mailbox, oldest first."
  def requests do
    receive do
      {:apple, request} -> [request | requests()]
    after
      0 -> []
    end
  end

  @doc "A handler that serves `days` (`%{Date => tsv}`) for `SALES` and answers other days with 404."
  def sales_handler(days) do
    fn
      %{path: "/v1/salesReports", query: %{"filter[reportType]" => "SALES", "filter[reportDate]" => date}} ->
        case Map.fetch(days, Date.from_iso8601!(date)) do
          {:ok, tsv} -> {:report, tsv}
          :error -> {:status, 404}
        end

      _ ->
        {:status, 404}
    end
  end
end
