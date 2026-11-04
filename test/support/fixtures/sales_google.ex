defmodule ReviewRelay.SalesGoogleFixtures do
  @moduledoc """
  Test helpers of the Google Play sales import: report samples (CSV, ZIP built in memory with `:zip.create/3`,
  UTF-16LE installs files), a Google Play connection/app/source setup and a `Req.Test` stub for the Cloud Storage
  bucket (OAuth token, object listing with paging, media download) that records requests.
  """

  alias ReviewRelay.{Fixtures, ReviewsFixtures, SalesFixtures}

  @bucket "pubsite_prod_rev_01234567890987654321"
  @package "com.example.pulse"

  @sales_headers [
    "Order Number",
    "Order Charged Date",
    "Order Charged Timestamp",
    "Financial Status",
    "Device Model",
    "Product Title",
    "Product ID",
    "Product Type",
    "SKU ID",
    "Currency of Sale",
    "Item Price",
    "Taxes Collected",
    "Charged Amount",
    "City of Buyer",
    "State of Buyer",
    "Postal Code of Buyer",
    "Country of Buyer"
  ]

  def bucket, do: @bucket
  def package, do: @package

  # ------------------------------------------------------------------------------------------------ sales

  @doc "One sales row as a map with the Google header names; defaults to a paid app purchase in Germany (EUR)."
  def sales_row(date, overrides \\ %{}) do
    n = System.unique_integer([:positive])

    Map.merge(
      %{
        "Order Number" => "GPA.3300-1122-3344-#{String.pad_leading("#{n}", 5, "0")}",
        "Order Charged Date" => Date.to_iso8601(date),
        "Order Charged Timestamp" => "#{System.system_time(:second)}",
        "Financial Status" => "Charged",
        "Device Model" => "walleye",
        "Product Title" => "Pulse",
        "Product ID" => @package,
        "Product Type" => "app",
        "SKU ID" => @package,
        "Currency of Sale" => "EUR",
        "Item Price" => "0.84",
        "Taxes Collected" => "0.16",
        "Charged Amount" => "1.00",
        "City of Buyer" => "Berlin",
        "State of Buyer" => "BE",
        "Postal Code of Buyer" => "10115",
        "Country of Buyer" => "DE"
      },
      overrides
    )
  end

  @doc """
  A varied day: paid app purchase (EUR), a refund, an in-app purchase (USD), a new and a renewed subscription,
  a JPY purchase, a title with a comma and quote, and a declined charge that must be skipped.
  """
  def sales_day_rows(date) do
    [
      sales_row(date),
      sales_row(date, %{
        "Financial Status" => "Refund",
        "Charged Amount" => "-1.00",
        "Item Price" => "-0.84",
        "Taxes Collected" => "-0.16"
      }),
      sales_row(date, %{
        "Product Title" => "Pro \"unlock\", lifetime",
        "Product Type" => "inapp",
        "SKU ID" => "pulse.pro",
        "Currency of Sale" => "USD",
        "Item Price" => "2.99",
        "Taxes Collected" => "0.00",
        "Charged Amount" => "2.99",
        "Country of Buyer" => "US"
      }),
      sales_row(date, %{
        "Order Number" => "GPA.3300-9999-8888-77777",
        "Product Title" => "Pulse Monthly",
        "Product Type" => "subs",
        "SKU ID" => "pulse.monthly",
        "Item Price" => "4.20",
        "Taxes Collected" => "0.79",
        "Charged Amount" => "4.99"
      }),
      sales_row(date, %{
        "Order Number" => "GPA.3300-9999-8888-77777..0",
        "Product Title" => "Pulse Monthly",
        "Product Type" => "subs",
        "SKU ID" => "pulse.monthly",
        "Item Price" => "4.20",
        "Taxes Collected" => "0.79",
        "Charged Amount" => "4.99"
      }),
      sales_row(date, %{
        "Currency of Sale" => "JPY",
        "Item Price" => "1,000",
        "Taxes Collected" => "100",
        "Charged Amount" => "1,100",
        "Country of Buyer" => "JP"
      }),
      sales_row(date, %{"Financial Status" => "Declined"})
    ]
  end

  @doc "Sales CSV text. `opts`: `:headers` (order/subset), `:extra` (extra columns), `:eol`."
  def sales_csv(rows, opts \\ []) do
    csv(Keyword.get(opts, :headers, @sales_headers), rows, opts)
  end

  def sales_headers, do: @sales_headers

  # ------------------------------------------------------------------------------------------------ earnings

  @earnings_headers [
    "Description",
    "Transaction Date",
    "Transaction Time",
    "Tax Type",
    "Transaction Type",
    "Refund Type",
    "Product Title",
    "Product id",
    "Product Type",
    "Sku Id",
    "Hardware",
    "Buyer Country",
    "Buyer State",
    "Buyer Postal Code",
    "Buyer Currency",
    "Amount (Buyer Currency)",
    "Currency Conversion Rate",
    "Merchant Currency",
    "Amount (Merchant Currency)"
  ]

  def earnings_headers, do: @earnings_headers

  def earnings_row(date, overrides \\ %{}) do
    Map.merge(
      %{
        "Description" => "GPA.3300-1122-3344-00001",
        "Transaction Date" => Calendar.strftime(date, "%b %-d, %Y"),
        "Transaction Time" => "1:23:45 AM PST",
        "Tax Type" => "",
        "Transaction Type" => "Charge",
        "Refund Type" => "",
        "Product Title" => "Pulse",
        "Product id" => @package,
        "Product Type" => "app",
        "Sku Id" => @package,
        "Hardware" => "walleye",
        "Buyer Country" => "DE",
        "Buyer State" => "BE",
        "Buyer Postal Code" => "10115",
        "Buyer Currency" => "EUR",
        "Amount (Buyer Currency)" => "1.00",
        "Currency Conversion Rate" => "1.0",
        "Merchant Currency" => "EUR",
        "Amount (Merchant Currency)" => "1.00"
      },
      overrides
    )
  end

  @doc "A charge with its Google fee and tax lines, a refund and a USD charge in euro merchant currency."
  def earnings_month_rows(date) do
    [
      earnings_row(date),
      earnings_row(date, %{
        "Transaction Type" => "Google fee",
        "Amount (Buyer Currency)" => "-0.15",
        "Amount (Merchant Currency)" => "-0.15"
      }),
      earnings_row(date, %{
        "Transaction Type" => "Tax",
        "Amount (Buyer Currency)" => "-0.16",
        "Amount (Merchant Currency)" => "-0.16"
      }),
      earnings_row(date, %{
        "Description" => "GPA.3300-1122-3344-00002",
        "Transaction Type" => "Charge refund",
        "Amount (Buyer Currency)" => "-1.00",
        "Amount (Merchant Currency)" => "-1.00"
      }),
      earnings_row(date, %{
        "Description" => "GPA.3300-1122-3344-00003",
        "Product Title" => "Pro",
        "Product Type" => "inapp",
        "Sku Id" => "pulse.pro",
        "Buyer Country" => "US",
        "Buyer Currency" => "USD",
        "Amount (Buyer Currency)" => "2.99",
        "Currency Conversion Rate" => "0.92",
        "Amount (Merchant Currency)" => "2.75"
      })
    ]
  end

  def earnings_csv(rows, opts \\ []), do: csv(Keyword.get(opts, :headers, @earnings_headers), rows, opts)

  # ------------------------------------------------------------------------------------------------ installs

  @overview_headers [
    "Date",
    "Package Name",
    "Daily Device Installs",
    "Daily Device Uninstalls",
    "Daily Device Upgrades",
    "Total User Installs",
    "Daily User Installs",
    "Daily User Uninstalls",
    "Active Device Installs",
    "Install events",
    "Update events",
    "Uninstall events"
  ]

  @country_headers [
    "Date",
    "Package Name",
    "Country",
    "Daily Device Installs",
    "Daily Device Uninstalls",
    "Daily Device Upgrades",
    "Total User Installs",
    "Daily User Installs",
    "Daily User Uninstalls",
    "Active Device Installs",
    "Install events",
    "Update events",
    "Uninstall events"
  ]

  def installs_overview_row(date, overrides \\ %{}) do
    Map.merge(
      %{
        "Date" => Date.to_iso8601(date),
        "Package Name" => @package,
        "Daily Device Installs" => "12",
        "Daily Device Uninstalls" => "4",
        "Daily Device Upgrades" => "30",
        "Total User Installs" => "1000",
        "Daily User Installs" => "10",
        "Daily User Uninstalls" => "3",
        "Active Device Installs" => "800",
        "Install events" => "13",
        "Update events" => "31",
        "Uninstall events" => "5"
      },
      overrides
    )
  end

  def installs_country_row(date, country, overrides \\ %{}) do
    installs_overview_row(date, Map.merge(%{"Country" => country, "Daily User Installs" => "6"}, overrides))
  end

  def installs_overview_csv(rows, opts \\ []), do: csv(Keyword.get(opts, :headers, @overview_headers), rows, opts)
  def installs_country_csv(rows, opts \\ []), do: csv(Keyword.get(opts, :headers, @country_headers), rows, opts)

  @doc "UTF-16LE with byte order mark, as the Play Console exports the installs statistics."
  def utf16le(text), do: <<0xFF, 0xFE>> <> :unicode.characters_to_binary(text, :utf8, {:utf16, :little})

  def utf16be(text), do: <<0xFE, 0xFF>> <> :unicode.characters_to_binary(text, :utf8, {:utf16, :big})

  # ------------------------------------------------------------------------------------------------ files

  @doc "CSV text for `headers` and `rows` (maps keyed by header). Cells with `,` `\"` or a line break are quoted."
  def csv(headers, rows, opts \\ []) do
    extra = Keyword.get(opts, :extra, %{})
    eol = Keyword.get(opts, :eol, "\n")
    all = headers ++ Map.keys(extra)

    lines = Enum.map(rows, fn row -> Enum.map_join(all, ",", &cell(Map.get(row, &1) || Map.get(extra, &1, ""))) end)
    Enum.join([Enum.map_join(all, ",", &cell/1) | lines], eol) <> eol
  end

  defp cell(value) do
    value = to_string(value)

    if String.contains?(value, [",", "\"", "\n", "\r"]),
      do: "\"" <> String.replace(value, "\"", "\"\"") <> "\"",
      else: value
  end

  @doc "ZIP archive (in memory) with one or more `{name, content}` files."
  def zip(files) when is_list(files) do
    {:ok, {_name, data}} =
      :zip.create(~c"report.zip", Enum.map(files, fn {name, content} -> {String.to_charlist(name), content} end), [
        :memory
      ])

    data
  end

  def zip(name, content), do: zip([{name, content}])

  @doc "Month file names of a month (`Date`) as Google writes them."
  def sales_name(%Date{} = month), do: "sales/salesreport_#{Calendar.strftime(month, "%Y%m")}.zip"
  def earnings_name(%Date{} = month), do: "earnings/earnings_#{Calendar.strftime(month, "%Y%m")}.zip"

  def installs_name(%Date{} = month, type, package \\ @package),
    do: "stats/installs/installs_#{package}_#{Calendar.strftime(month, "%Y%m")}_#{type}.csv"

  # ------------------------------------------------------------------------------------------------ setup

  @doc """
  Google Play connection (fresh RSA key), an app with `google_package_name` and a Google source for the tenant.
  Returns `%{connection:, app:, source:}`; `source_attrs` override source fields.
  """
  def setup_source(tenant, source_attrs \\ %{}) do
    connection = ReviewsFixtures.google_connection_fixture(tenant)

    app =
      Fixtures.app_fixture(tenant, %{
        google_play_connection_id: connection.id,
        google_package_name: @package,
        google_play_enabled: true,
        name: "Pulse Android"
      })

    source =
      SalesFixtures.source_fixture(
        tenant,
        Map.merge(
          %{
            store: "google_play",
            vendor_number: nil,
            google_play_connection_id: connection.id,
            gcs_bucket: @bucket,
            sales_enabled: true,
            finance_enabled: true,
            analytics_enabled: true,
            subscriptions_enabled: false,
            status: "new",
            history_from: ~D[2026-09-01]
          },
          Map.new(source_attrs)
        )
      )

    %{connection: connection, app: app, source: source}
  end

  # ------------------------------------------------------------------------------------------------ bucket stub

  @doc "Starts the in-memory bucket (`%{object name => binary}`); objects can be changed with `put_object/3`."
  def start_bucket(objects \\ %{}) do
    {:ok, pid} = Agent.start_link(fn -> %{objects: Map.new(objects, fn {k, v} -> {k, {v, 1}} end), version: 1} end)
    pid
  end

  def put_object(bucket, name, data) do
    Agent.update(bucket, fn state ->
      version = state.version + 1
      %{state | objects: Map.put(state.objects, name, {data, version}), version: version}
    end)
  end

  def delete_object(bucket, name), do: Agent.update(bucket, &%{&1 | objects: Map.delete(&1.objects, name)})

  @doc """
  Stubs `ReviewRelay.ExternalHTTP` for oauth2.googleapis.com and storage.googleapis.com, served from `bucket`.

  Every request is sent to the test process as `{:gcs, request}` with `%{kind: :token | :list | :download | :other,
  method:, host:, path:, query:, auth:, prefix:, object:, assertion:}`. Options: `:page_size` (listing page size, default
  1000), `:fail` – a function `request -> nil | {:status, code} | {:status, code, headers} | {:raw, code, body}` that
  can answer instead of the bucket, `:no_md5` (list without `md5Hash`), `:md5_override` (`%{name => base64}` wrong
  hashes in the listing), `:token_status` (answer the OAuth request with this status).
  """
  def stub_bucket(bucket, opts \\ []) do
    pid = self()

    Req.Test.stub(ReviewRelay.ExternalHTTP, fn conn ->
      conn = Plug.Parsers.call(conn, Plug.Parsers.init(parsers: [:urlencoded], pass: ["*/*"]))
      request = request(conn)
      send(pid, {:gcs, request})

      case Keyword.get(opts, :fail) && opts[:fail].(request) do
        nil -> serve(conn, bucket, request, opts)
        {:status, code} -> Plug.Conn.send_resp(conn, code, "")
        {:status, code, headers} -> conn |> put_headers(headers) |> Plug.Conn.send_resp(code, "")
        {:raw, code, body} -> Plug.Conn.send_resp(conn, code, body)
      end
    end)
  end

  defp put_headers(conn, headers),
    do: Enum.reduce(headers, conn, fn {k, v}, c -> Plug.Conn.put_resp_header(c, k, v) end)

  defp request(conn) do
    query = URI.decode_query(conn.query_string)
    path = conn.request_path
    object = object_name(conn)

    kind =
      cond do
        conn.host == "oauth2.googleapis.com" -> :token
        conn.host == "storage.googleapis.com" and object != nil and query["alt"] == "media" -> :download
        conn.host == "storage.googleapis.com" and String.ends_with?(path, "/o") -> :list
        true -> :other
      end

    %{
      kind: kind,
      method: conn.method,
      host: conn.host,
      path: path,
      query: query,
      auth: conn |> Plug.Conn.get_req_header("authorization") |> List.first(),
      prefix: query["prefix"],
      object: object,
      assertion: get_in(conn.body_params, ["assertion"])
    }
  end

  defp object_name(conn) do
    case String.split(conn.request_path, "/o/", parts: 2) do
      [_, rest] -> rest |> String.split("/") |> Enum.join("/") |> URI.decode()
      _ -> nil
    end
  end

  defp serve(conn, _bucket, %{kind: :token}, opts) do
    case Keyword.get(opts, :token_status) do
      nil -> json(conn, 200, %{"access_token" => "test-access-token", "expires_in" => 3600, "token_type" => "Bearer"})
      status -> json(conn, status, %{"error" => "invalid_grant"})
    end
  end

  defp serve(conn, bucket, %{kind: :list} = request, opts) do
    {objects, _} = state(bucket)
    page = Keyword.get(opts, :page_size, 1000)
    size = min(String.to_integer(request.query["maxResults"] || "1000"), page)
    offset = String.to_integer(request.query["pageToken"] || "0")

    names = objects |> Map.keys() |> Enum.filter(&String.starts_with?(&1, request.prefix || "")) |> Enum.sort()
    slice = names |> Enum.drop(offset) |> Enum.take(size)

    items =
      Enum.map(slice, fn name ->
        {data, version} = Map.fetch!(objects, name)

        item = %{
          "name" => name,
          "size" => "#{byte_size(data)}",
          "generation" => "#{version}",
          "updated" => "2026-11-03T08:00:00.000Z"
        }

        cond do
          opts[:no_md5] -> item
          override = opts[:md5_override][name] -> Map.put(item, "md5Hash", override)
          true -> Map.put(item, "md5Hash", Base.encode64(:crypto.hash(:md5, data)))
        end
      end)

    body = %{"items" => items}
    body = if offset + size < length(names), do: Map.put(body, "nextPageToken", "#{offset + size}"), else: body
    json(conn, 200, body)
  end

  defp serve(conn, bucket, %{kind: :download, object: name}, _opts) do
    {objects, _} = state(bucket)

    case Map.fetch(objects, name) do
      {:ok, {data, _}} -> Plug.Conn.send_resp(conn, 200, data)
      :error -> json(conn, 404, %{"error" => %{"code" => 404, "message" => "No such object"}})
    end
  end

  defp serve(conn, _bucket, _request, _opts), do: json(conn, 404, %{"error" => %{"code" => 404}})

  defp state(bucket), do: Agent.get(bucket, &{&1.objects, &1.version})

  defp json(conn, status, map) do
    conn |> Plug.Conn.put_resp_content_type("application/json") |> Plug.Conn.send_resp(status, Jason.encode!(map))
  end

  @doc "All `{:gcs, request}` messages in the mailbox, oldest first."
  def requests do
    receive do
      {:gcs, request} -> [request | requests()]
    after
      0 -> []
    end
  end

  @doc "Names of the downloaded objects of a request list."
  def downloads(requests), do: for(%{kind: :download, object: name} <- requests, do: name)
end
