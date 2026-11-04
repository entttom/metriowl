defmodule ReviewRelayDev.VendorMock do
  @moduledoc """
  Development-only stand-in for the OpenAI Responses API, App Store Connect and the Google Play report bucket, used for local end-to-end checks
  in the browser (`REVIEWRELAY_DEV_MOCK_VENDORS=1 mix phx.server`, see `dev/e2e_setup.exs`). Compiled only in the dev
  environment (`elixirc_paths(:dev)`); every outbound request goes through `ReviewRelay.ExternalHTTP`, which sends it
  to this plug instead of the network when `:external_http_plug` is configured.
  """
  import Plug.Conn

  def init(opts), do: opts

  def call(%Plug.Conn{host: "api.openai.com", request_path: "/v1/responses"} = conn, _opts) do
    {:ok, body, conn} = read_body(conn)
    request = Jason.decode!(body)

    text =
      if request["max_output_tokens"] == 700,
        do: ~s({"status":"pass","issues":[]}),
        else:
          "Hallo und danke für dein ehrliches Feedback! Das tut uns leid. Unser Team hat das Problem bereits " <>
            "analysiert, ein Update ist in Arbeit. Melde dich gern beim Support, wenn du weitere Fragen hast."

    json(conn, 200, %{
      model: request["model"] || "gpt-5.6-luna",
      output: [%{type: "message", content: [%{type: "output_text", text: text}]}],
      usage: %{input_tokens: 420, output_tokens: 80, total_tokens: 500}
    })
  end

  def call(
        %Plug.Conn{host: "api.appstoreconnect.apple.com", method: "POST", request_path: "/v1/customerReviewResponses"} =
          conn,
        _
      ) do
    {:ok, body, conn} = read_body(conn)
    text = get_in(Jason.decode!(body), ["data", "attributes", "responseBody"])

    json(conn, 201, %{
      data: %{
        id: "mock-response-#{System.unique_integer([:positive])}",
        type: "customerReviewResponses",
        attributes: %{
          responseBody: text,
          state: "PUBLISHED",
          lastModifiedDate: DateTime.utc_now() |> DateTime.to_iso8601()
        }
      }
    })
  end

  # --- Sales and Trends, Finance and Analytics Reports (sales area; `ReviewRelay.Sales.Apple.*`) -----------------------

  def call(%Plug.Conn{host: "api.appstoreconnect.apple.com", method: "GET", request_path: "/v1/salesReports"} = conn, _) do
    conn = fetch_query_params(conn)
    q = conn.query_params["filter"] || %{}

    case Date.from_iso8601(q["reportDate"] || "") do
      {:ok, date} ->
        if Date.compare(date, Date.utc_today()) == :lt,
          do: gzip(conn, mock_sales_report(q["reportType"], date)),
          else: json(conn, 404, %{errors: [%{detail: "There are no sales for the date specified"}]})

      _ ->
        json(conn, 400, %{errors: [%{detail: "The report date is invalid"}]})
    end
  end

  def call(
        %Plug.Conn{host: "api.appstoreconnect.apple.com", method: "GET", request_path: "/v1/financeReports"} = conn,
        _
      ) do
    conn = fetch_query_params(conn)
    month = get_in(conn.query_params, ["filter", "reportDate"]) || ""

    if month < Calendar.strftime(Date.utc_today(), "%Y-%m"),
      do: gzip(conn, mock_finance_report(month)),
      else: json(conn, 404, %{errors: [%{detail: "The financial report is not available yet"}]})
  end

  def call(
        %Plug.Conn{host: "api.appstoreconnect.apple.com", method: "GET", request_path: "/v1/apps/" <> rest} = conn,
        _
      ) do
    case String.split(rest, "/") do
      [app_id, "analyticsReportRequests"] ->
        json(conn, 200, %{
          data: [
            %{
              type: "analyticsReportRequests",
              id: "mock-req-#{app_id}",
              attributes: %{accessType: "ONGOING", stoppedDueToInactivity: false}
            }
          ],
          links: %{}
        })

      _ ->
        json(conn, 200, %{data: [], links: %{}})
    end
  end

  def call(
        %Plug.Conn{host: "api.appstoreconnect.apple.com", method: "POST", request_path: "/v1/analyticsReportRequests"} =
          conn,
        _
      ) do
    {:ok, body, conn} = read_body(conn)
    app_id = get_in(Jason.decode!(body), ["data", "relationships", "app", "data", "id"]) || "0"

    json(conn, 201, %{
      data: %{type: "analyticsReportRequests", id: "mock-req-#{app_id}", attributes: %{accessType: "ONGOING"}}
    })
  end

  def call(
        %Plug.Conn{
          host: "api.appstoreconnect.apple.com",
          method: "GET",
          request_path: "/v1/analyticsReportRequests/" <> rest
        } = conn,
        _
      ) do
    conn = fetch_query_params(conn)
    [request_id | _] = String.split(rest, "/")

    data =
      case get_in(conn.query_params, ["filter", "category"]) do
        "APP_STORE_ENGAGEMENT" ->
          [
            %{
              type: "analyticsReports",
              id: "mock-rep-discovery-#{request_id}",
              attributes: %{name: "App Store Discovery and Engagement Standard", category: "APP_STORE_ENGAGEMENT"}
            }
          ]

        "COMMERCE" ->
          [
            %{
              type: "analyticsReports",
              id: "mock-rep-downloads-#{request_id}",
              attributes: %{name: "App Store Downloads Standard", category: "COMMERCE"}
            }
          ]

        _ ->
          []
      end

    json(conn, 200, %{data: data, links: %{}})
  end

  def call(
        %Plug.Conn{host: "api.appstoreconnect.apple.com", method: "GET", request_path: "/v1/analyticsReports/" <> rest} =
          conn,
        _
      ) do
    [report_id | _] = String.split(rest, "/")
    today = Date.utc_today()

    data =
      for n <- 1..5 do
        date = Date.add(today, -n)

        %{
          type: "analyticsReportInstances",
          id: "mock-inst-#{report_id}@#{Date.to_iso8601(date)}",
          attributes: %{granularity: "DAILY", processingDate: Date.to_iso8601(date)}
        }
      end

    json(conn, 200, %{data: data, links: %{}})
  end

  def call(
        %Plug.Conn{
          host: "api.appstoreconnect.apple.com",
          method: "GET",
          request_path: "/v1/analyticsReportInstances/" <> rest
        } = conn,
        _
      ) do
    [instance_id | _] = String.split(rest, "/")
    raw = :zlib.gzip(mock_analytics_report(instance_id))

    json(conn, 200, %{
      data: [
        %{
          type: "analyticsReportSegments",
          id: "mock-seg-#{instance_id}",
          attributes: %{
            url:
              "https://mock-analytics.s3.amazonaws.com/" <>
                URI.encode_www_form(instance_id) <> ".gz?X-Amz-Signature=mock",
            checksum: :md5 |> :crypto.hash(raw) |> Base.encode16(case: :lower),
            sizeInBytes: byte_size(raw)
          }
        }
      ]
    })
  end

  def call(%Plug.Conn{host: "mock-analytics.s3.amazonaws.com", request_path: "/" <> name} = conn, _) do
    gzip(conn, mock_analytics_report(URI.decode_www_form(String.replace_suffix(name, ".gz", ""))))
  end

  def call(%Plug.Conn{host: "api.appstoreconnect.apple.com"} = conn, _), do: json(conn, 200, %{data: [], links: %{}})

  # ---- Google Play: OAuth token and the Play Console report bucket (Cloud Storage JSON API)

  def call(%Plug.Conn{host: "oauth2.googleapis.com", request_path: "/token"} = conn, _) do
    json(conn, 200, %{access_token: "dev-mock-token", expires_in: 3600, token_type: "Bearer"})
  end

  def call(%Plug.Conn{host: "storage.googleapis.com", method: "GET", request_path: "/storage/v1/b/" <> rest} = conn, _) do
    conn = fetch_query_params(conn)

    case String.split(rest, "/o", parts: 2) do
      [_bucket, ""] -> gcs_list(conn)
      [_bucket, "/" <> name] -> gcs_download(conn, URI.decode(name))
      _ -> json(conn, 404, %{error: %{code: 404}})
    end
  end

  def call(conn, _), do: json(conn, 503, %{error: %{message: "dev mock: no stub for #{conn.host}#{conn.request_path}"}})

  defp gcs_list(conn) do
    prefix = conn.query_params["prefix"] || ""

    items =
      for {name, data} <- gcs_objects(), String.starts_with?(name, prefix) do
        %{
          "name" => name,
          "size" => "#{byte_size(data)}",
          "generation" => "1",
          "updated" => DateTime.to_iso8601(DateTime.utc_now()),
          "md5Hash" => Base.encode64(:crypto.hash(:md5, data))
        }
      end

    json(conn, 200, %{items: items})
  end

  defp gcs_download(conn, name) do
    case List.keyfind(gcs_objects(), name, 0) do
      {_, data} -> send_resp(conn, 200, data)
      nil -> json(conn, 404, %{error: %{code: 404, message: "No such object"}})
    end
  end

  defp google_package, do: System.get_env("REVIEWRELAY_DEV_GOOGLE_PACKAGE") || "com.example.mock"

  # Three months of deterministic sample reports (orders until yesterday, UTC). Every object is built once per day and
  # cached, so its MD5 stays stable and the sync does not download it again on every pass.
  defp gcs_objects do
    today = Date.utc_today()

    case :persistent_term.get({__MODULE__, :gcs_objects}, nil) do
      {^today, objects} ->
        objects

      _ ->
        objects = build_gcs_objects(today)
        :persistent_term.put({__MODULE__, :gcs_objects}, {today, objects})
        objects
    end
  end

  defp build_gcs_objects(today) do
    package = google_package()
    months = for back <- 0..2, do: today |> Date.beginning_of_month() |> Date.shift(month: -back)

    Enum.flat_map(months, fn month ->
      stamp = Calendar.strftime(month, "%Y%m")
      days = month |> Date.range(Date.end_of_month(month)) |> Enum.filter(&(Date.compare(&1, today) == :lt))

      [
        {"sales/salesreport_#{stamp}.zip", gcs_zip("salesreport_#{stamp}.csv", gcs_sales_csv(days, package))},
        {"earnings/earnings_#{stamp}.zip", gcs_zip("earnings_#{stamp}.csv", gcs_earnings_csv(days, package))},
        {"stats/installs/installs_#{package}_#{stamp}_overview.csv", gcs_utf16(gcs_installs_csv(days, package, nil))},
        {"stats/installs/installs_#{package}_#{stamp}_country.csv", gcs_utf16(gcs_installs_csv(days, package, "DE"))}
      ]
    end)
  end

  defp gcs_zip(name, csv) do
    {:ok, {_, data}} = :zip.create(~c"report.zip", [{String.to_charlist(name), csv}], [:memory])
    data
  end

  defp gcs_utf16(text), do: <<0xFF, 0xFE>> <> :unicode.characters_to_binary(text, :utf8, {:utf16, :little})

  defp gcs_sales_csv(days, package) do
    header =
      "Order Number,Order Charged Date,Order Charged Timestamp,Financial Status,Device Model,Product Title,Product ID,Product Type,SKU ID,Currency of Sale,Item Price,Taxes Collected,Charged Amount,City of Buyer,State of Buyer,Postal Code of Buyer,Country of Buyer\n"

    lines =
      for day <- days, n <- 1..(2 + rem(Date.day_of_week(day), 3)) do
        order = "GPA.0000-0000-0000-#{Calendar.strftime(day, "%m%d")}#{n}"
        {sku, type, amount} = if rem(n, 2) == 0, do: {"#{package}.pro", "inapp", "2.99"}, else: {package, "app", "1.99"}

        "#{order},#{day},#{n},Charged,walleye,Mock App,#{package},#{type},#{sku},EUR,#{amount},0.00,#{amount},,,,DE\n"
      end

    header <> Enum.join(lines)
  end

  defp gcs_earnings_csv(days, package) do
    header =
      "Description,Transaction Date,Transaction Time,Tax Type,Transaction Type,Refund Type,Product Title,Product id,Product Type,Sku Id,Hardware,Buyer Country,Buyer State,Buyer Postal Code,Buyer Currency,Amount (Buyer Currency),Currency Conversion Rate,Merchant Currency,Amount (Merchant Currency)\n"

    lines =
      for day <- days, {type, amount} <- [{"Charge", "1.99"}, {"Google fee", "-0.30"}] do
        "GPA.0000-#{Calendar.strftime(day, "%m%d")},#{Calendar.strftime(day, "%b %-d, %Y")},1:00:00 AM PST,,#{type},,Mock App,#{package},app,#{package},walleye,DE,,,EUR,#{amount},1.0,EUR,#{amount}\n"
      end

    header <> Enum.join(lines)
  end

  defp gcs_installs_csv(days, package, nil) do
    header =
      "Date,Package Name,Daily Device Installs,Daily Device Uninstalls,Daily Device Upgrades,Total User Installs,Daily User Installs,Daily User Uninstalls,Active Device Installs\n"

    header <>
      Enum.join(
        for day <- days, do: "#{day},#{package},#{12 + rem(day.day, 5)},4,30,1000,#{10 + rem(day.day, 4)},3,800\n"
      )
  end

  defp gcs_installs_csv(days, package, country) do
    header =
      "Date,Package Name,Country,Daily Device Installs,Daily Device Uninstalls,Daily Device Upgrades,Total User Installs,Daily User Installs,Daily User Uninstalls,Active Device Installs\n"

    header <>
      Enum.join(
        for day <- days,
            do: "#{day},#{package},#{country},#{6 + rem(day.day, 3)},2,15,500,#{5 + rem(day.day, 3)},1,400\n"
      )
  end

  defp gzip(conn, tsv) do
    conn |> put_resp_content_type("application/a-gzip") |> send_resp(200, :zlib.gzip(tsv))
  end

  # Deterministic sample reports (the numbers depend on the day only). The app is `REVIEWRELAY_DEV_APPLE_ID`
  # (default 1500000001): give an app that Apple ID to see matched data.
  defp apple_id, do: System.get_env("REVIEWRELAY_DEV_APPLE_ID") || "1500000001"

  defp mock_sales_report("SUBSCRIPTION_EVENT", date) do
    header =
      "Event Date\tEvent\tApp Name\tApp Apple ID\tSubscription Name\tSubscription Apple ID\tStandard Subscription Duration\tDevice\tCountry\tQuantity\n"

    seed = date.day

    header <>
      Enum.map_join(
        [{"Renew", 4 + rem(seed, 3)}, {"Subscribe", 2 + rem(seed, 2)}, {"Cancel", 1}],
        fn {event, quantity} ->
          "#{Date.to_iso8601(date)}\t#{event}\tMock App\t#{apple_id()}\tMock Monthly\t1500000100\t1 Month\tiPhone\tDE\t#{quantity}\n"
        end
      )
  end

  defp mock_sales_report("SUBSCRIPTION", _date) do
    "App Name\tApp Apple ID\tSubscription Name\tSubscription Apple ID\tCountry\tActive Standard Price Subscriptions\tBilling Retry\tGrace Period\tSubscribers\n" <>
      "Mock App\t#{apple_id()}\tMock Monthly\t1500000100\tDE\t41\t2\t1\t44\n"
  end

  defp mock_sales_report(_sales, date) do
    mdy = Calendar.strftime(date, "%m/%d/%Y")
    seed = date.day + date.month

    header =
      "Provider\tProvider Country\tSKU\tDeveloper\tTitle\tVersion\tProduct Type Identifier\tUnits\tDeveloper Proceeds\tBegin Date\tEnd Date\tCustomer Currency\tCountry Code\tCurrency of Proceeds\tApple Identifier\tCustomer Price\tParent Identifier\tSubscription\tPeriod\tDevice\tSupported Platforms\n"

    rows = [
      {"mock.app", "Mock App", "1F", 20 + rem(seed * 7, 25), "0", "0", "", "", "EUR", "DE", ""},
      {"mock.app", "Mock App", "1F", 6 + rem(seed, 5), "0", "0", "", "", "USD", "US", ""},
      {"mock.app", "Mock App", "3", 3 + rem(seed, 4), "0", "0", "", "", "EUR", "DE", ""},
      {"mock.app", "Mock App", "7", 30 + rem(seed, 9), "0", "0", "", "", "EUR", "DE", ""},
      {"mock.pro", "Mock Pro", "IA1", 2 + rem(seed, 3), "2.10", "2.99", "mock.app", "", "EUR", "DE", ""},
      {"mock.monthly", "Mock Monthly", "IAY", 1 + rem(seed, 2), "3.50", "4.99", "mock.app", "New", "EUR", "DE",
       "1 Month"},
      {"mock.monthly", "Mock Monthly", "IAY", 5 + rem(seed, 3), "3.50", "4.99", "mock.app", "Renewal", "EUR", "DE",
       "1 Month"}
    ]

    header <>
      Enum.map_join(rows, fn {sku, title, type, units, proceeds, price, parent, subscription, currency, country, period} ->
        proceeds_currency = if proceeds == "0", do: "", else: currency

        "APPLE\tUS\t#{sku}\tMock GmbH\t#{title}\t1.0\t#{type}\t#{units}\t#{proceeds}\t#{mdy}\t#{mdy}\t#{currency}\t#{country}\t#{proceeds_currency}\t#{apple_id()}\t#{price}\t#{parent}\t#{subscription}\t#{period}\tiPhone\tiOS\n"
      end)
  end

  defp mock_finance_report(month) do
    {:ok, first} = Date.from_iso8601(month <> "-01")
    last = Date.end_of_month(first)

    header =
      "Start Date\tEnd Date\tVendor Identifier\tQuantity\tPartner Share\tExtended Partner Share\tPartner Share Currency\tSale or Return\tApple Identifier\tTitle\tProduct Type Identifier\tCountry Of Sale\tCustomer Price\tCustomer Currency\n"

    line = fn units, country ->
      "#{Calendar.strftime(first, "%m/%d/%Y")}\t#{Calendar.strftime(last, "%m/%d/%Y")}\tmock.pro\t#{units}\t2.10\t#{Float.round(units * 2.1, 2)}\tEUR\tS\t#{apple_id()}\tMock Pro\tIA1\t#{country}\t2.99\tEUR\n"
    end

    header <> line.(30, "DE") <> line.(12, "AT") <> "Total_Rows\t2\nTotal_Amount\t88.20\n"
  end

  defp mock_analytics_report("mock-inst-mock-rep-downloads-" <> rest), do: mock_analytics_report(:downloads, rest)
  defp mock_analytics_report("mock-inst-" <> rest), do: mock_analytics_report(:discovery, rest)

  defp mock_analytics_report(family, rest) do
    date =
      case String.split(rest, "@") do
        [_, iso] -> Date.add(Date.from_iso8601!(iso), -1)
        _ -> Date.add(Date.utc_today(), -2)
      end

    iso = Date.to_iso8601(date)
    n = date.day

    case family do
      :downloads ->
        "Date\tApp Name\tApp Apple Identifier\tDownload Type\tApp Version\tDevice\tPlatform Version\tSource Type\tPage Type\tPre-Order\tTerritory\tCounts\n" <>
          "#{iso}\tMock App\t#{apple_id()}\tFirst-time Download\t1.0\tiPhone\tiOS 18.0\tApp Store search\tProduct page\t\tDE\t#{20 + rem(n, 9)}\n" <>
          "#{iso}\tMock App\t#{apple_id()}\tRedownload\t1.0\tiPhone\tiOS 18.0\tApp Store search\tProduct page\t\tDE\t#{3 + rem(n, 4)}\n"

      :discovery ->
        "Date\tApp Name\tApp Apple Identifier\tEvent\tPage Type\tSource Type\tEngagement Type\tDevice\tPlatform Version\tTerritory\tCounts\tUnique Counts\n" <>
          "#{iso}\tMock App\t#{apple_id()}\tImpression\tProduct page\tApp Store search\t\tiPhone\tiOS 18.0\tDE\t#{400 + rem(n * 13, 90)}\t#{300 + rem(n * 7, 50)}\n" <>
          "#{iso}\tMock App\t#{apple_id()}\tPage view\tProduct page\tApp Store search\t\tiPhone\tiOS 18.0\tDE\t#{90 + rem(n, 30)}\t#{70 + rem(n, 20)}\n"
    end
  end

  defp json(conn, status, body) do
    conn |> put_resp_content_type("application/json") |> send_resp(status, Jason.encode!(body))
  end
end
