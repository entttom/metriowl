defmodule ReviewRelay.Sales.Apple.AnalyticsReportsTest do
  use ReviewRelay.DataCase, async: false

  import ReviewRelay.ReviewsFixtures, only: [asc_connection_fixture: 1]
  import ReviewRelay.SalesAppleFixtures

  alias ReviewRelay.Sales.Apple.{AnalyticsReports, Client}

  @day ~D[2026-11-01]

  describe "parsers" do
    test "discovery rows are summed over platform versions and unique counts only over OS versions" do
      tsv =
        discovery_tsv([
          discovery_row(@day),
          discovery_row(@day, %{"Platform Version" => "iOS 17.5", "Counts" => "50", "Unique Counts" => "40"}),
          discovery_row(@day, %{"Event" => "Tap", "Counts" => "12", "Unique Counts" => "10"}),
          discovery_row(@day, %{"Event" => "Page view", "Territory" => "us", "Counts" => "7", "Unique Counts" => ""})
        ])

      assert {:ok, %{rows: raw, skipped: 0}} = AnalyticsReports.parse_discovery(tsv)
      rows = AnalyticsReports.aggregate(raw)
      impression = Enum.find(rows, &(&1.measure == "impression"))
      assert impression.count == 150 and impression.unique_count == 120
      assert impression.territory == "DE" and impression.source_type == "App Store search"
      assert Enum.find(rows, &(&1.measure == "tap")).count == 12
      view = Enum.find(rows, &(&1.measure == "page_view"))
      assert view.territory == "US" and view.unique_count == nil
      assert rows |> Enum.map(& &1.row_key) |> Enum.uniq() |> length() == 3
    end

    test "unique counts are not added across engagement types" do
      tsv =
        discovery_tsv([
          discovery_row(@day, %{"Event" => "Tap", "Engagement Type" => "Open", "Counts" => "5", "Unique Counts" => "4"}),
          discovery_row(@day, %{
            "Event" => "Tap",
            "Engagement Type" => "Install",
            "Counts" => "6",
            "Unique Counts" => "5"
          })
        ])

      {:ok, %{rows: raw}} = AnalyticsReports.parse_discovery(tsv)
      assert [%{measure: "tap", count: 11, unique_count: nil}] = AnalyticsReports.aggregate(raw)
    end

    test "downloads map the five download types and skip unknown ones" do
      tsv =
        downloads_tsv([
          downloads_row(@day),
          downloads_row(@day, %{"Download Type" => "Redownload", "Counts" => "4"}),
          downloads_row(@day, %{"Download Type" => "Manual update", "Counts" => "3"}),
          downloads_row(@day, %{"Download Type" => "Auto-update", "Counts" => "9"}),
          downloads_row(@day, %{"Download Type" => "Restore", "Counts" => "1"}),
          downloads_row(@day, %{"Download Type" => "Teleport", "Counts" => "99"})
        ])

      assert {:ok, %{rows: raw, skipped: 1}} = AnalyticsReports.parse_downloads(tsv)
      rows = AnalyticsReports.aggregate(raw)

      assert rows |> Enum.map(& &1.measure) |> Enum.sort() ==
               ~w(auto_update first_time_download manual_update redownload restore)

      assert Enum.all?(rows, &is_nil(&1.unique_count))
    end

    test "missing columns, bad numbers and bad dates reject the report" do
      assert {:error, {:invalid_report, "missing column counts"}} =
               AnalyticsReports.parse_discovery(String.replace(discovery_tsv([discovery_row(@day)]), "Counts", "Total"))

      assert {:error, {:invalid_report, _}} =
               AnalyticsReports.parse_downloads(downloads_tsv([downloads_row(@day, %{"Counts" => "x"})]))

      assert {:error, {:invalid_report, _}} =
               AnalyticsReports.parse_downloads(downloads_tsv([downloads_row(@day, %{"Date" => "yesterday"})]))
    end
  end

  describe "request flow" do
    setup do
      tenant = TestTenants.a()
      %{ctx: Client.ctx(tenant.id, asc_connection_fixture(tenant))}
    end

    test "lists and creates ONGOING requests; 403 and 409 are returned as reasons", %{ctx: ctx} do
      stub_apple(fn
        %{method: "GET", path: "/v1/apps/1500000001/analyticsReportRequests"} ->
          {:json, 200,
           %{
             data: [
               %{id: "r1", attributes: %{accessType: "ONGOING", stoppedDueToInactivity: true}},
               %{id: "r2", attributes: %{accessType: "ONE_TIME_SNAPSHOT"}}
             ]
           }}

        %{
          method: "POST",
          path: "/v1/analyticsReportRequests",
          body: %{"data" => %{"relationships" => %{"app" => %{"data" => %{"id" => "1500000002"}}}}}
        } ->
          {:json, 403, %{errors: [%{detail: "forbidden"}]}}

        %{method: "POST", body: %{"data" => %{"relationships" => %{"app" => %{"data" => %{"id" => "1500000003"}}}}}} ->
          {:json, 409, %{errors: [%{detail: "exists"}]}}

        %{method: "POST", body: body} ->
          assert body["data"]["attributes"] == %{"accessType" => "ONGOING"}
          {:json, 201, %{data: %{id: "new-1", attributes: %{accessType: "ONGOING"}}}}
      end)

      assert {:ok,
              [
                %{id: "r1", stopped?: true, access_type: "ONGOING"},
                %{id: "r2", access_type: "ONE_TIME_SNAPSHOT", stopped?: false}
              ]} =
               AnalyticsReports.list_requests(ctx, "1500000001")

      assert {:ok, %{id: "new-1", access_type: "ONGOING"}} = AnalyticsReports.create_request(ctx, "1500000001")
      assert {:error, :forbidden} = AnalyticsReports.create_request(ctx, "1500000002")
      assert {:error, {:conflict, "exists"}} = AnalyticsReports.create_request(ctx, "1500000003")
    end

    test "finds the Standard reports by name and category, instances come oldest first", %{ctx: ctx} do
      stub_apple(fn
        %{path: "/v1/analyticsReportRequests/r1/reports", query: %{"filter[category]" => "APP_STORE_ENGAGEMENT"}} ->
          {:json, 200,
           %{
             data: [
               %{id: "d-detailed", attributes: %{name: "App Store Discovery and Engagement Detailed"}},
               %{id: "d-std", attributes: %{name: "App Store Discovery and Engagement Standard"}}
             ]
           }}

        %{path: "/v1/analyticsReportRequests/r1/reports", query: %{"filter[category]" => "COMMERCE"}} ->
          {:json, 200, %{data: [%{id: "c-other", attributes: %{name: "App Store Purchases Standard"}}]}}

        %{path: "/v1/analyticsReports/d-std/instances", query: %{"filter[granularity]" => "DAILY"}} ->
          {:json, 200,
           %{
             data: [
               %{id: "i-new", attributes: %{processingDate: "2026-11-03", granularity: "DAILY"}},
               %{id: "i-old", attributes: %{processingDate: "2026-11-01", granularity: "DAILY"}},
               %{id: "i-bad", attributes: %{processingDate: "nope"}}
             ]
           }}
      end)

      assert {:ok, %{"discovery" => "d-std", "downloads" => nil}} = AnalyticsReports.find_reports(ctx, "r1")

      assert {:ok, [%{id: "i-old", processing_date: ~D[2026-11-01]}, %{id: "i-new", processing_date: ~D[2026-11-03]}]} =
               AnalyticsReports.list_instances(ctx, "d-std")
    end

    defp segment_handler(segments, files) do
      fn
        %{path: "/v1/analyticsReportInstances/inst/segments"} ->
          {:json, 200, %{data: segments}}

        %{host: "bucket.s3.amazonaws.com", path: "/" <> name} ->
          Map.fetch!(files, name)
      end
    end

    defp segment(name, raw, checksum \\ nil) do
      %{
        id: name,
        attributes: %{
          url: "https://bucket.s3.amazonaws.com/#{name}?sig=1",
          checksum: checksum || Client.md5(raw),
          sizeInBytes: byte_size(raw)
        }
      }
    end

    test "downloads each segment immediately, verifies the MD5, unpacks and parses", %{ctx: ctx} do
      one = :zlib.gzip(discovery_tsv([discovery_row(@day)]))

      two =
        :zlib.gzip(
          discovery_tsv([discovery_row(@day, %{"Territory" => "AT", "Counts" => "9", "Unique Counts" => "7"})])
        )

      stub_apple(
        segment_handler([segment("a.gz", one), segment("b.gz", two)], %{
          "a.gz" => {:raw, 200, one, []},
          "b.gz" => {:raw, 200, two, []}
        })
      )

      assert {:ok, %{rows: rows, segments: 2, raw_rows: 2, checksum: checksum, bytes: bytes}} =
               AnalyticsReports.fetch_instance(ctx, "inst", "discovery")

      assert rows |> Enum.map(& &1.territory) |> Enum.sort() == ["AT", "DE"]
      assert checksum =~ ~r/\A[0-9a-f]{64}\z/ and bytes == byte_size(one) + byte_size(two)

      downloads = for %{host: "bucket.s3.amazonaws.com"} = request <- requests(), do: request
      assert length(downloads) == 2
      assert Enum.all?(downloads, &is_nil(&1.auth))
    end

    test "an MD5 mismatch fails the instance and returns no rows", %{ctx: ctx} do
      raw = :zlib.gzip(discovery_tsv([discovery_row(@day)]))
      stub_apple(segment_handler([segment("a.gz", raw, String.duplicate("0", 32))], %{"a.gz" => {:raw, 200, raw, []}}))
      assert {:error, {:checksum_mismatch, _}} = AnalyticsReports.fetch_instance(ctx, "inst", "discovery")
    end

    test "a failing segment download makes the instance partial, nothing is returned", %{ctx: ctx} do
      raw = :zlib.gzip(downloads_tsv([downloads_row(@day)]))

      stub_apple(
        segment_handler([segment("a.gz", raw), segment("b.gz", raw)], %{
          "a.gz" => {:raw, 200, raw, []},
          "b.gz" => {:status, 500}
        })
      )

      assert {:error, {:partial, 1, 2}} = AnalyticsReports.fetch_instance(ctx, "inst", "downloads")
    end

    test "a segment URL on an unexpected host is never requested", %{ctx: ctx} do
      evil = %{id: "x", attributes: %{url: "https://evil.example/seg.gz", checksum: "00", sizeInBytes: 1}}
      stub_apple(fn %{path: "/v1/analyticsReportInstances/inst/segments"} -> {:json, 200, %{data: [evil]}} end)
      assert {:error, :unexpected_host} = AnalyticsReports.fetch_instance(ctx, "inst", "discovery")
      assert [%{path: "/v1/analyticsReportInstances/inst/segments"}] = requests()
    end

    test "an instance without segments is not ready yet", %{ctx: ctx} do
      stub_apple(fn _ -> {:json, 200, %{data: []}} end)
      assert {:error, :not_ready} = AnalyticsReports.fetch_instance(ctx, "inst", "discovery")
    end
  end
end
