defmodule ReviewRelay.Sales.Apple.AnalyticsReports do
  @moduledoc """
  App Store Connect **Analytics Reports** (needs an `ONGOING` `analyticsReportRequest` per app): the request / report
  / instance / segment flow and the parsers of the two Standard reports we import.

  ## Flow (`ctx` is a `Sales.Apple.Client` context)

  1. `list_requests/2`, `create_request/2` (`POST /v1/analyticsReportRequests`, `accessType: ONGOING`; creating needs
     the **Admin** role: 403 is returned as `:forbidden`; 409 `{:conflict, _}` means "exists / wrong state").
     `ensure_request/2` combines both: take the live request or create one (`{:error, :admin_required}` on a 403).
  2. `find_reports/2` – the report ids of a request, matched by name: *App Store Discovery and Engagement Standard*
     (family `"discovery"`, category `APP_STORE_ENGAGEMENT`) and *App Store Downloads Standard* (family
     `"downloads"`, category `COMMERCE`).
  3. `list_instances/2` – `DAILY` instances, oldest `processingDate` first.
  4. `fetch_instance/3` – lists the segments, downloads **each pre-signed URL immediately** (5 minutes validity, no
     bearer token, host allow-list), verifies Apple's **MD5** checksum of the downloaded bytes, unpacks the gzip and
     parses the TSV. One mismatching segment fails the whole instance (`{:error, {:checksum_mismatch, _}}`), one
     failing download makes it `{:error, {:partial, failed, total}}`: nothing partial is ever returned.

  ## Replace, not merge

  A newer instance (later `processingDate`) replaces older data for the same `Date` values. The importer implements
  this (`Sales.Importer.import_engagement/6`); this module only provides rows.

  ## Rows

  Parsers return pre-aggregation maps (`parse/2`), `aggregate/1` collapses them to the stored shape: summed over
  platform version, app version, pre-order and other dimensions that `sales_engagement` does not keep. Dimensions:
  `metric_date`, `app_apple_id`, `measure`, `source_type`, `page_type`, `device`, `territory`; `count`; `unique_count`
  is summed over OS versions only and is `nil` when several engagement types were collapsed (unique counts are not
  additive across them) and for downloads. **A missing row means "withheld by Apple" (fewer than 5 users), never 0.**
  `row_key` = SHA-256 over `"engagement:v1"` and the dimensions.
  """

  alias ReviewRelay.Sales.Apple.{Client, TSV}

  @type family :: String.t()
  @families %{
    "discovery" => %{
      category: "APP_STORE_ENGAGEMENT",
      name_parts: ["discovery", "engagement", "standard"],
      measures: ~w(impression page_view tap)
    },
    "downloads" => %{
      category: "COMMERCE",
      name_parts: ["downloads", "standard"],
      measures: ~w(first_time_download redownload manual_update auto_update restore)
    }
  }

  @max_pages 5

  @doc "Report families: discovery and downloads."
  @spec families() :: [family()]
  def families, do: Map.keys(@families)

  @doc "Measures (values of `sales_engagement.measure`) written by a family."
  @spec measures(family()) :: [String.t()]
  def measures(family), do: @families |> Map.fetch!(family) |> Map.fetch!(:measures)

  # ------------------------------------------------------------------------------------------------ API flow

  @doc "Analytics report requests of an app (`apple_app_id` = numeric App Store id, `apps.apple_id`)."
  @spec list_requests(Client.ctx(), String.t()) :: {:ok, [map()]} | {:error, term()}
  def list_requests(ctx, apple_app_id) do
    with {:ok, data} <-
           get_all(ctx, "/v1/apps/#{URI.encode(apple_app_id, &URI.char_unreserved?/1)}/analyticsReportRequests") do
      {:ok,
       Enum.map(data, fn item ->
         attributes = item["attributes"] || %{}

         %{
           id: item["id"],
           access_type: attributes["accessType"],
           stopped?: attributes["stoppedDueToInactivity"] == true
         }
       end)}
    end
  end

  @doc "Creates an `ONGOING` request for the app (explicit admin action; Admin role)."
  @spec create_request(Client.ctx(), String.t()) :: {:ok, map()} | {:error, term()}
  def create_request(ctx, apple_app_id) do
    body = %{
      data: %{
        type: "analyticsReportRequests",
        attributes: %{accessType: "ONGOING"},
        relationships: %{app: %{data: %{type: "apps", id: apple_app_id}}}
      }
    }

    case Client.post_json(ctx, "/v1/analyticsReportRequests", body) do
      {:ok, %{"data" => %{"id" => id} = data}} ->
        {:ok, %{id: id, access_type: get_in(data, ["attributes", "accessType"]) || "ONGOING", stopped?: false}}

      {:ok, _} ->
        {:error, :invalid_response}

      error ->
        error
    end
  end

  @doc """
  The live `ONGOING` request of the app, created when there is none: `{:ok, :existing | :created, request_id}`.
  Listing needs Sales, Finance or Admin, creating needs Admin: a `403` on the create becomes
  `{:error, :admin_required}` (a `403` on the list stays `:forbidden`). A `409` on the create means "exists" and the
  list is read again.
  """
  @spec ensure_request(Client.ctx(), String.t()) ::
          {:ok, :existing | :created, String.t()} | {:error, term()}
  def ensure_request(ctx, apple_app_id) do
    with {:ok, requests} <- list_requests(ctx, apple_app_id) do
      case live_request(requests) do
        %{id: id} -> {:ok, :existing, id}
        nil -> create_missing(ctx, apple_app_id)
      end
    end
  end

  defp create_missing(ctx, apple_app_id) do
    case create_request(ctx, apple_app_id) do
      {:ok, %{id: id}} -> {:ok, :created, id}
      {:error, :forbidden} -> {:error, :admin_required}
      {:error, {:conflict, _} = conflict} -> lookup_after_conflict(ctx, apple_app_id, conflict)
      {:error, _} = error -> error
    end
  end

  defp lookup_after_conflict(ctx, apple_app_id, conflict) do
    with {:ok, requests} <- list_requests(ctx, apple_app_id) do
      case live_request(requests) do
        %{id: id} -> {:ok, :existing, id}
        nil -> {:error, conflict}
      end
    end
  end

  defp live_request(requests), do: Enum.find(requests, &(&1.access_type == "ONGOING" and not &1.stopped?))

  @doc "Report ids of a request, a map from family to id or `nil` (nothing exists until Apple generated the reports)."
  @spec find_reports(Client.ctx(), String.t()) :: {:ok, %{family() => String.t() | nil}} | {:error, term()}
  def find_reports(ctx, request_id) do
    Enum.reduce_while(@families, {:ok, %{}}, fn {family, spec}, {:ok, acc} ->
      path = "/v1/analyticsReportRequests/#{URI.encode(request_id, &URI.char_unreserved?/1)}/reports"

      case get_all(ctx, path, [{"filter[category]", spec.category}, {"limit", "200"}]) do
        {:ok, data} -> {:cont, {:ok, Map.put(acc, family, pick_report(data, spec.name_parts))}}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  defp pick_report(data, name_parts) do
    data
    |> Enum.find(fn item ->
      name = item |> get_in(["attributes", "name"]) |> to_string() |> String.downcase()
      Enum.all?(name_parts, &String.contains?(name, &1))
    end)
    |> case do
      %{"id" => id} -> id
      _ -> nil
    end
  end

  @doc "`DAILY` instances of a report, oldest `processingDate` first: `%{id, processing_date}`."
  @spec list_instances(Client.ctx(), String.t()) :: {:ok, [map()]} | {:error, term()}
  def list_instances(ctx, report_id) do
    path = "/v1/analyticsReports/#{URI.encode(report_id, &URI.char_unreserved?/1)}/instances"

    with {:ok, data} <- get_all(ctx, path, [{"filter[granularity]", "DAILY"}, {"limit", "200"}]) do
      instances =
        data
        |> Enum.flat_map(fn item ->
          with %{"id" => id} <- item,
               date when is_binary(date) <- get_in(item, ["attributes", "processingDate"]),
               {:ok, processing_date} <- parse_date(date) do
            [%{id: id, processing_date: processing_date}]
          else
            _ -> []
          end
        end)
        |> Enum.sort_by(&{Date.to_gregorian_days(&1.processing_date), &1.id})

      {:ok, instances}
    end
  end

  @doc "Segments of an instance: `%{id, url, checksum, size}`."
  @spec list_segments(Client.ctx(), String.t()) :: {:ok, [map()]} | {:error, term()}
  def list_segments(ctx, instance_id) do
    path = "/v1/analyticsReportInstances/#{URI.encode(instance_id, &URI.char_unreserved?/1)}/segments"

    with {:ok, data} <- get_all(ctx, path) do
      {:ok,
       Enum.map(data, fn item ->
         attributes = item["attributes"] || %{}

         %{
           id: item["id"],
           url: attributes["url"],
           checksum: attributes["checksum"],
           size: attributes["sizeInBytes"]
         }
       end)}
    end
  end

  @doc """
  Downloads, verifies and parses all segments of an instance of `family`.

  `{:ok, %{rows: aggregated rows, raw_rows: n, checksum: sha256 of the unpacked data, bytes: downloaded bytes,
  segments: n, skipped: unknown measures}}`. `{:error, :not_ready}` when Apple has not attached segments yet.
  """
  @spec fetch_instance(Client.ctx(), String.t(), family()) :: {:ok, map()} | {:error, term()}
  def fetch_instance(ctx, instance_id, family) do
    with {:ok, segments} <- list_segments(ctx, instance_id),
         :ok <- ready(segments),
         {:ok, texts, bytes} <- download_all(segments),
         {:ok, parsed} <- parse_all(family, texts) do
      {:ok,
       %{
         rows: aggregate(parsed.rows),
         raw_rows: length(parsed.rows),
         skipped: parsed.skipped,
         bytes: bytes,
         segments: length(segments),
         checksum: :sha256 |> :crypto.hash(Enum.join(texts, "\n")) |> Base.encode16(case: :lower)
       }}
    end
  end

  defp ready([]), do: {:error, :not_ready}
  defp ready(_), do: :ok

  defp download_all(segments) do
    results = Enum.map(segments, &download_segment/1)
    failed = Enum.count(results, &match?({:error, _}, &1))

    cond do
      Enum.any?(results, &match?({:error, {:checksum_mismatch, _}}, &1)) ->
        {:error, {:checksum_mismatch, "segment checksum differs from Apple's MD5"}}

      Enum.any?(results, &match?({:error, :unexpected_host}, &1)) ->
        {:error, :unexpected_host}

      failed > 0 ->
        {:error, {:partial, failed, length(results)}}

      true ->
        texts = Enum.map(results, fn {:ok, text, _bytes} -> text end)
        {:ok, texts, results |> Enum.map(fn {:ok, _, bytes} -> bytes end) |> Enum.sum()}
    end
  end

  defp download_segment(%{url: url, checksum: checksum}) when is_binary(url) and is_binary(checksum) do
    with {:ok, %{raw: raw}} <- Client.download(url),
         :ok <- verify(raw, checksum),
         {:ok, text} <- Client.gunzip(raw) do
      {:ok, text, byte_size(raw)}
    end
  end

  defp download_segment(_), do: {:error, :invalid_response}

  defp verify(raw, checksum) do
    if Client.md5(raw) == String.downcase(String.trim(checksum)),
      do: :ok,
      else: {:error, {:checksum_mismatch, "segment"}}
  end

  defp parse_all(family, texts) do
    Enum.reduce_while(texts, {:ok, %{rows: [], skipped: 0}}, fn text, {:ok, acc} ->
      case parse(family, text) do
        {:ok, parsed} -> {:cont, {:ok, %{rows: acc.rows ++ parsed.rows, skipped: acc.skipped + parsed.skipped}}}
        error -> {:halt, error}
      end
    end)
  end

  # ------------------------------------------------------------------------------------------------ parsers

  @doc "Parses the TSV of a family (discovery or downloads); pre-aggregation rows."
  @spec parse(family(), binary()) :: {:ok, %{rows: [map()], skipped: non_neg_integer()}} | {:error, TSV.invalid()}
  def parse("discovery", body), do: parse_discovery(body)
  def parse("downloads", body), do: parse_downloads(body)

  @doc "App Store Discovery and Engagement Standard."
  @spec parse_discovery(binary()) :: {:ok, %{rows: [map()], skipped: non_neg_integer()}} | {:error, TSV.invalid()}
  def parse_discovery(body) do
    parse_table(body, ["date", "app apple identifier", "event", "territory", "counts"], fn raw ->
      measure(
        raw,
        "event",
        %{"impression" => "impression", "page view" => "page_view", "tap" => "tap"},
        "engagement type"
      )
    end)
  end

  @download_types %{
    "first time download" => "first_time_download",
    "redownload" => "redownload",
    "manual update" => "manual_update",
    "auto update" => "auto_update",
    "restore" => "restore"
  }

  @doc "App Store Downloads Standard."
  @spec parse_downloads(binary()) :: {:ok, %{rows: [map()], skipped: non_neg_integer()}} | {:error, TSV.invalid()}
  def parse_downloads(body) do
    parse_table(body, ["date", "app apple identifier", "download type", "territory", "counts"], fn raw ->
      measure(raw, "download type", @download_types, nil)
    end)
  end

  defp measure(raw, column, mapping, variant_column) do
    case Map.fetch(mapping, column_norm(TSV.text(raw, column))) do
      {:ok, measure} -> {:ok, {measure, (variant_column && TSV.text(raw, variant_column)) || ""}}
      :error -> :skip
    end
  end

  defp column_norm(nil), do: ""
  defp column_norm(value), do: TSV.norm(value)

  defp parse_table(body, required, measure_fun) do
    with {:ok, %{headers: headers, rows: rows}} <- TSV.parse(body),
         :ok <- TSV.require_columns(headers, required),
         {:ok, parsed} <- TSV.map_rows(rows, &row(&1, measure_fun)) do
      {:ok, %{rows: Enum.reject(parsed, &(&1 == :skip)), skipped: Enum.count(parsed, &(&1 == :skip))}}
    end
  end

  defp row(raw, measure_fun) do
    case measure_fun.(raw) do
      :skip ->
        {:ok, :skip}

      {:ok, {measure, variant}} ->
        with {:ok, date} <- TSV.date(raw, "date"),
             {:ok, count} <- TSV.int(raw, "counts"),
             {:ok, unique} <- TSV.int(raw, "unique counts", blank: nil),
             {:ok, app} <- required(raw, "app apple identifier") do
          {:ok,
           %{
             metric_date: date,
             app_apple_id: app,
             measure: measure,
             source_type: TSV.text(raw, "source type"),
             page_type: TSV.text(raw, "page type"),
             device: TSV.text(raw, "device"),
             territory: raw |> TSV.text("territory") |> upcase(),
             variant: variant,
             count: count,
             unique_count: unique
           }}
        end
    end
  end

  @doc """
  Collapses pre-aggregation rows to the stored shape (see the module doc) and adds `row_key`.
  """
  @spec aggregate([map()]) :: [map()]
  def aggregate(rows) do
    rows
    |> Enum.group_by(&dimensions/1)
    |> Enum.map(fn {dims, group} ->
      variants =
        group
        |> Enum.group_by(& &1.variant)
        |> Enum.map(fn {_variant, items} -> {Enum.sum(Enum.map(items, & &1.count)), sum_unique(items)} end)

      unique = if match?([_], variants), do: variants |> List.first() |> elem(1), else: nil

      dims
      |> Map.put(:count, variants |> Enum.map(&elem(&1, 0)) |> Enum.sum())
      |> Map.put(:unique_count, unique)
      |> then(&Map.put(&1, :row_key, row_key(&1)))
    end)
    |> Enum.sort_by(&{Date.to_gregorian_days(&1.metric_date), &1.measure, &1.territory || "", &1.row_key})
  end

  defp dimensions(row),
    do: Map.take(row, [:metric_date, :app_apple_id, :measure, :source_type, :page_type, :device, :territory])

  defp sum_unique(items) do
    case Enum.reject(items, &is_nil(&1.unique_count)) do
      [] -> nil
      present -> present |> Enum.map(& &1.unique_count) |> Enum.sum()
    end
  end

  defp row_key(row) do
    TSV.key("engagement:v1", [
      row.metric_date,
      row.app_apple_id,
      row.measure,
      row.source_type,
      row.page_type,
      row.device,
      row.territory
    ])
  end

  # ------------------------------------------------------------------------------------------------ helpers

  # Follows `links.next` (same origin only; the client refuses other hosts) for at most `@max_pages` pages.
  defp get_all(ctx, path, query \\ []) do
    collect(ctx, path, query, [], 1)
  end

  defp collect(ctx, target, query, acc, page) do
    case Client.get_json(ctx, target, query) do
      {:ok, json} ->
        acc = acc ++ List.wrap(json["data"])

        case get_in(json, ["links", "next"]) do
          next when is_binary(next) and page < @max_pages -> collect(ctx, next, [], acc, page + 1)
          _ -> {:ok, acc}
        end

      error ->
        error
    end
  end

  defp parse_date(text) do
    case Date.from_iso8601(String.slice(text, 0, 10)) do
      {:ok, date} -> {:ok, date}
      _ -> :error
    end
  end

  defp required(raw, column) do
    case TSV.text(raw, column) do
      nil -> {:error, {:invalid_report, "empty value in column #{column}"}}
      value -> {:ok, value}
    end
  end

  defp upcase(nil), do: nil
  defp upcase(value), do: String.upcase(value)
end
