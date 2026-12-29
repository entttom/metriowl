defmodule MetriOwl.Sales.Importer do
  @moduledoc """
  Idempotent persistence of fetched Apple reports (**Owner: Apple agent (2)**). The parsers
  (`Sales.Apple.*`) are pure; this module turns their output into rows. Nothing here talks to Apple.

  ## One report, one `SalesImport`

  Every fetched report is an idempotent unit identified by the unique key of `sales_imports`
  (`source, kind, frequency, period_start, discriminator`). The result of an `import_*` function is
  `{:ok, %{outcome: outcome, import: import, rows: n}}` or `{:error, reason}`:

  | outcome | meaning |
  |---|---|
  | `:imported` | first successful import of this report (or a retry after an earlier failure/404) |
  | `:corrected` | the checksum differs from the last import: Apple corrected the report; `revision` is bumped and the day is **replaced** |
  | `:unchanged` | same checksum: **nothing is written** apart from the import's `fetched_at`; no fact row is touched |

  A report that cannot be parsed (unexpected headers, bad numbers or dates, malformed rows, wrong totals) writes **no
  fact at all**: the import row records the error (`status: "error"`, sanitised `last_error`) and an earlier
  successful import of the same report stays as it was.

  ## Replace by day, one transaction

  Facts of a day are never merged: inside **one database transaction** the import row is upserted, the previous facts
  of that day are deleted, the new ones inserted in chunks of 1500 (about 50k rows per day take a few seconds),
  products are discovered and `sales_daily` is rebuilt (`Sales.Aggregates.rebuild/3`). A failure rolls everything
  back; there is never a half-replaced day.

  ## Products and app matching

  `sales_products` is filled from the reports: app rows (`1`, `1F`, `3`, `7`, ...) get `kind: "app"` (`"bundle"` for
  `-B` types) and `app_id` = the app with `apps.apple_id == Apple Identifier` (the app of the source's connection is
  preferred if several match). In-app purchases and subscriptions are matched through their **Parent Identifier**
  (the parent app's SKU) to the app product. Unmatched rows keep `app_id: nil` ("nicht zugeordnet") and are not
  aggregated; `relink/2` assigns them later (after an app sync, or when the parent app product shows up), repairs the
  facts and rebuilds the affected days.

  ## Other report kinds

  Subscription events/states, finance lines and analytics engagement rows follow the same pattern (import row,
  delete the report's previous rows, insert). Engagement rows are **replaced by the instance's dates and measures,
  not merged**, and never overwrite dates that a newer `processingDate` already delivered.
  """

  import Ecto.Query, only: [from: 2]

  require Ash.Query
  require Logger

  alias MetriOwl.Insights.SQL
  alias MetriOwl.Repo
  alias MetriOwl.Sales.{Aggregates, ProductKinds, SalesImport, SalesSource}
  alias MetriOwl.Sales.Apple.{Errors, FinanceReport, SalesReport, SubscriptionEventReport, SubscriptionReport}
  alias MetriOwl.Sales.Google
  alias MetriOwl.Tenancy

  @chunk 1500
  @default_retry_pending 2 * 3600

  @type spec :: %{
          kind: String.t(),
          frequency: String.t(),
          period_start: Date.t(),
          period_end: Date.t(),
          discriminator: String.t()
        }
  @type outcome :: :imported | :corrected | :unchanged
  @type result :: {:ok, %{outcome: outcome(), import: struct(), rows: non_neg_integer()}} | {:error, term()}

  # ------------------------------------------------------------------------------------------------ specs

  @doc "Import key of a daily Sales/Subscription report (`kind`: sales, subscription_event or subscription_state)."
  @spec daily_spec(String.t(), Date.t()) :: spec()
  def daily_spec(kind, %Date{} = date),
    do: %{kind: kind, frequency: "DAILY", period_start: date, period_end: date, discriminator: ""}

  @doc "Import key of a finance report (fiscal month `\"YYYY-MM\"` and region code)."
  @spec finance_spec(String.t(), String.t()) :: spec()
  def finance_spec(fiscal_month, region) do
    {:ok, first} = Date.from_iso8601(fiscal_month <> "-01")

    %{
      kind: "finance",
      frequency: "MONTHLY",
      period_start: first,
      period_end: Date.end_of_month(first),
      discriminator: region
    }
  end

  @doc "Import key of an analytics instance (`apple_app_id`, family, instance id, processing date)."
  @spec analytics_spec(String.t(), String.t(), String.t(), Date.t()) :: spec()
  def analytics_spec(apple_app_id, family, instance_id, %Date{} = processing_date) do
    %{
      kind: "analytics",
      frequency: "DAILY",
      period_start: processing_date,
      period_end: processing_date,
      discriminator: "#{apple_app_id}:#{family}:#{instance_id}"
    }
  end

  # ------------------------------------------------------------------------------------------------ imports

  @doc "Imports the Sales/Summary report of `date` (replace by day). See the module doc."
  @spec import_sales(String.t(), struct(), Date.t(), binary(), keyword()) :: result()
  def import_sales(tenant_id, source, %Date{} = date, body, _opts \\ []) do
    spec = daily_spec("sales", date)

    run(tenant_id, source, spec, body, &SalesReport.parse(&1, date), fn imp, rows, prefix ->
      write_sales(tenant_id, source, date, imp, rows, prefix)
    end)
  end

  @doc "Imports the subscription event report of `date`."
  @spec import_subscription_events(String.t(), struct(), Date.t(), binary(), keyword()) :: result()
  def import_subscription_events(tenant_id, source, %Date{} = date, body, _opts \\ []) do
    spec = daily_spec("subscription_event", date)

    run(tenant_id, source, spec, body, &SubscriptionEventReport.parse(&1, date), fn imp, rows, prefix ->
      apps = app_map(source, prefix)

      insert_rows(
        "sales_subscription_events",
        Enum.map(rows, fn row ->
          %{
            source_id: source.id,
            import_id: imp.id,
            app_id: Map.get(apps, row.app_apple_id),
            event_date: row.event_date,
            event: row.event,
            subscription_apple_id: row.subscription_apple_id,
            subscription_name: row.subscription_name,
            duration: row.duration,
            offer_type: row.offer_type,
            country_code: row.country_code,
            device: row.device,
            cancellation_reason: row.cancellation_reason,
            quantity: row.quantity,
            row_key: row.row_key
          }
        end),
        imp,
        prefix
      )
    end)
  end

  @doc "Imports the subscription state report of `date`."
  @spec import_subscription_states(String.t(), struct(), Date.t(), binary(), keyword()) :: result()
  def import_subscription_states(tenant_id, source, %Date{} = date, body, _opts \\ []) do
    spec = daily_spec("subscription_state", date)

    run(tenant_id, source, spec, body, &SubscriptionReport.parse(&1, date), fn imp, rows, prefix ->
      apps = app_map(source, prefix)

      insert_rows(
        "sales_subscription_states",
        Enum.map(rows, fn row ->
          %{
            source_id: source.id,
            import_id: imp.id,
            app_id: Map.get(apps, row.app_apple_id),
            report_date: date,
            subscription_apple_id: row.subscription_apple_id,
            subscription_name: row.subscription_name,
            country_code: row.country_code,
            active_standard: row.active_standard,
            active_intro: row.active_intro,
            active_promo: row.active_promo,
            billing_retry: row.billing_retry,
            grace_period: row.grace_period,
            subscribers: row.subscribers,
            row_key: row.row_key
          }
        end),
        imp,
        prefix
      )
    end)
  end

  @doc """
  Imports the Finance report of a fiscal month and region. The report has no parent column: the lines of an in-app
  purchase or subscription carry its own Apple ID and SKU, their app comes from the products of the sales reports
  (`relink/2` assigns lines whose product becomes known later).
  """
  @spec import_finance(String.t(), struct(), String.t(), String.t(), binary(), keyword()) :: result()
  def import_finance(tenant_id, source, fiscal_month, region, body, _opts \\ []) do
    spec = finance_spec(fiscal_month, region)

    run(tenant_id, source, spec, body, &FinanceReport.parse(&1, fiscal_month, region), fn imp, rows, prefix ->
      apps = app_map(source, prefix)
      products = product_app_maps(source, prefix)

      insert_rows(
        "sales_finance_lines",
        Enum.map(rows, fn row ->
          %{
            source_id: source.id,
            import_id: imp.id,
            fiscal_month: fiscal_month,
            region_code: region,
            start_date: row.start_date,
            end_date: row.end_date,
            sku: row.sku,
            apple_identifier: row.apple_identifier,
            title: row.title,
            product_type_identifier: row.product_type_identifier,
            country_of_sale: row.country_of_sale,
            quantity: row.quantity,
            partner_share: row.partner_share,
            extended_partner_share: row.extended_partner_share,
            partner_share_currency: row.partner_share_currency,
            sale_or_return: row.sale_or_return,
            customer_price: row.customer_price,
            customer_currency: row.customer_currency,
            app_id:
              Map.get(apps, row.apple_identifier) || Map.get(products.by_apple_id, row.apple_identifier) ||
                Map.get(products.by_sku, row.sku),
            row_key: row.row_key
          }
        end),
        imp,
        prefix
      )
    end)
  end

  @doc """
  Imports one analytics instance (already downloaded, verified and parsed by
  `Sales.Apple.AnalyticsReports.fetch_instance/3`). `app` is `%{id: app_id, apple_id: apple_app_id}`; `instance` is
  `%{id:, processing_date:}`. Dates that a **newer** processing date already delivered are kept as they are.
  """
  @spec import_engagement(String.t(), struct(), map(), String.t(), map(), map()) :: result()
  def import_engagement(tenant_id, source, app, family, instance, fetched) do
    spec = analytics_spec(app.apple_id, family, instance.id, instance.processing_date)
    rows = Enum.filter(fetched.rows, &(&1.app_apple_id == app.apple_id))
    meta = %{checksum: fetched.checksum, bytes: fetched.bytes}

    run_parsed(tenant_id, source, spec, meta, {:ok, %{rows: rows, raw_rows: fetched.raw_rows}}, fn imp, rows, prefix ->
      write_engagement(source, app, family, instance, imp, rows, prefix)
    end)
  end

  # ------------------------------------------------------------------------------------------------ core

  defp run(tenant_id, source, spec, body, parse_fun, write_fun) do
    meta = %{checksum: checksum(body), bytes: byte_size(body)}
    run_parsed(tenant_id, source, spec, meta, {:lazy, fn -> parse_fun.(body) end}, write_fun)
  end

  defp run_parsed(tenant_id, source, spec, meta, parsed, write_fun) do
    existing = get_import(tenant_id, source.id, spec)

    if unchanged?(existing, meta.checksum) do
      imp =
        save_import(tenant_id, existing, %{
          status: "complete",
          fetched_at: now(),
          attempts: 0,
          next_attempt_at: nil,
          last_error: nil
        })

      {:ok, %{outcome: :unchanged, import: imp, rows: imp.row_count}}
    else
      case force_parse(parsed) do
        {:ok, %{rows: rows}} -> persist(tenant_id, source, spec, existing, meta, rows, write_fun)
        {:error, reason} -> fail(tenant_id, source, spec, existing, reason, meta)
      end
    end
  end

  defp force_parse({:lazy, fun}), do: fun.()
  defp force_parse(parsed), do: parsed

  defp persist(tenant_id, source, spec, existing, meta, rows, write_fun) do
    prefix = Tenancy.prefix(tenant_id)
    corrected? = existing != nil and existing.checksum not in [nil, meta.checksum]

    attrs = %{
      status: "complete",
      row_count: length(rows),
      byte_size: meta.bytes,
      checksum: meta.checksum,
      revision: revision(existing, corrected?),
      attempts: 0,
      next_attempt_at: nil,
      fetched_at: now(),
      last_error: nil
    }

    {:ok, imp} =
      Repo.transaction(
        fn ->
          imp = save_import(tenant_id, existing, Map.merge(spec_attrs(source, spec), attrs))
          write_fun.(imp, rows, prefix)
          imp
        end,
        timeout: :timer.minutes(5)
      )

    {:ok, %{outcome: if(corrected?, do: :corrected, else: :imported), import: imp, rows: length(rows)}}
  rescue
    error ->
      Logger.error("[sales] import of #{spec.kind} #{spec.period_start} failed: #{inspect(error.__struct__)}")
      {:error, {:upstream, :internal}}
  end

  defp revision(nil, _), do: 1
  defp revision(existing, true), do: (existing.revision || 1) + 1
  defp revision(existing, false), do: existing.revision || 1

  defp unchanged?(nil, _checksum), do: false

  defp unchanged?(existing, checksum), do: existing.checksum == checksum and existing.status in ["complete", "pending"]

  # Google Play objects remember the change token of the failed file and back off (also for an import that is already
  # complete), so a broken file is not downloaded again before its retry time; see `Sales.Google.Sync`.
  defp fail(tenant_id, source, spec, existing, reason, meta) do
    extra = if source.store == "google_play", do: [checksum: meta.checksum, retry_complete: true], else: []
    mark_failed(tenant_id, source, spec, reason, [existing: existing] ++ extra)
    {:error, reason}
  end

  # ------------------------------------------------------------------------------------------------ states

  @doc """
  Records that Apple has no report for the period (404). `final: true` (days older than two days) stores
  `status: "not_available"` (never retried except by a resync); otherwise the import stays `"pending"` and is due again
  after `retry_in` seconds (default 2 hours). An import that already is `"complete"` is left alone (only `fetched_at`).
  """
  @spec mark_not_available(String.t(), struct(), spec(), keyword()) :: struct()
  def mark_not_available(tenant_id, source, spec, opts \\ []) do
    existing = get_import(tenant_id, source.id, spec)
    final? = Keyword.get(opts, :final, false)

    cond do
      existing && existing.status == "complete" ->
        save_import(tenant_id, existing, %{fetched_at: now()})

      final? ->
        save_import(
          tenant_id,
          existing,
          Map.merge(spec_attrs(source, spec), attempt_attrs(existing, "not_available", nil))
        )

      true ->
        retry = Keyword.get(opts, :retry_in, @default_retry_pending)
        due = DateTime.add(now(), retry, :second)
        save_import(tenant_id, existing, Map.merge(spec_attrs(source, spec), attempt_attrs(existing, "pending", due)))
    end
  end

  @doc """
  Records a failed fetch/parse of a report: status `"error"` (`"partial"` for incomplete analytics downloads), the
  sanitised `last_error` (`code: text`), `attempts + 1` and `next_attempt_at` with a back-off (3 hours per attempt, at
  most 24). A `"complete"` import keeps its status and data.
  """
  @spec mark_failed(String.t(), struct(), spec(), term(), keyword()) :: struct()
  def mark_failed(tenant_id, source, spec, reason, opts \\ []) do
    existing = Keyword.get_lazy(opts, :existing, fn -> get_import(tenant_id, source.id, spec) end)
    text = errors_for(source).store_text(reason)

    attempts = ((existing && existing.attempts) || 0) + 1
    due = DateTime.add(now(), Keyword.get(opts, :retry_in, min(attempts * 3, 24) * 3600), :second)

    cond do
      existing && existing.status == "complete" && opts[:retry_complete] ->
        save_import(tenant_id, existing, %{
          last_error: text,
          fetched_at: now(),
          attempts: attempts,
          next_attempt_at: due
        })

      existing && existing.status == "complete" ->
        save_import(tenant_id, existing, %{last_error: text, fetched_at: now()})

      true ->
        status = if match?({:partial, _, _}, reason), do: "partial", else: "error"

        attrs =
          spec_attrs(source, spec)
          |> Map.merge(attempt_attrs(existing, status, due))
          |> Map.put(:last_error, text)
          |> Map.put(:attempts, attempts)
          |> Map.merge(if opts[:checksum], do: %{checksum: opts[:checksum]}, else: %{})

        save_import(tenant_id, existing, attrs)
    end
  end

  defp attempt_attrs(existing, status, due) do
    %{
      status: status,
      attempts: ((existing && existing.attempts) || 0) + 1,
      next_attempt_at: due,
      fetched_at: now(),
      last_error: nil
    }
  end

  # ------------------------------------------------------------------------------------------------ import rows

  @doc "The import row of a spec, or `nil`."
  @spec get_import(String.t(), String.t(), spec()) :: struct() | nil
  def get_import(tenant_id, source_id, spec) do
    SalesImport
    |> Ash.Query.new()
    |> Ash.Query.filter(
      source_id == ^source_id and kind == ^spec.kind and frequency == ^spec.frequency and
        period_start == ^spec.period_start and discriminator == ^spec.discriminator
    )
    |> Ash.read_one!(Tenancy.system_opts(tenant_id))
  end

  @doc "Imports of the given kinds with `period_start >= from`, as a list."
  @spec list_imports(String.t(), String.t(), [String.t()], Date.t()) :: [struct()]
  def list_imports(tenant_id, source_id, kinds, %Date{} = from) do
    SalesImport
    |> Ash.Query.new()
    |> Ash.Query.filter(source_id == ^source_id and kind in ^kinds and period_start >= ^from)
    |> Ash.read!(Tenancy.system_opts(tenant_id))
  end

  @doc """
  True while a report of the source failed and is still being retried: an import in status `"error"` that was
  written within the last `within_hours` (retries run at least daily, so an older error is no longer retried).
  """
  @spec failing?(String.t(), String.t(), pos_integer()) :: boolean()
  def failing?(tenant_id, source_id, within_hours \\ 72) do
    since = DateTime.add(now(), -within_hours * 3600, :second)

    SalesImport
    |> Ash.Query.filter(source_id == ^source_id and status == "error" and updated_at >= ^since)
    |> Ash.Query.limit(1)
    |> Ash.read!(Tenancy.system_opts(tenant_id))
    |> Kernel.!=([])
  end

  defp spec_attrs(source, spec) do
    Map.merge(spec, %{source_id: source.id})
  end

  # Runs inside the replace-by-day transaction too: notifications are returned (and dropped; nobody listens).
  defp save_import(tenant_id, nil, attrs) do
    opts = Keyword.put(Tenancy.system_opts(tenant_id), :return_notifications?, true)

    SalesImport
    |> Ash.Changeset.for_create(:create, attrs, opts)
    |> Ash.create!(opts)
    |> record()
  end

  defp save_import(tenant_id, existing, attrs) do
    opts = Keyword.put(Tenancy.system_opts(tenant_id), :return_notifications?, true)
    changes = Map.drop(attrs, [:source_id, :kind, :frequency, :period_start, :discriminator])

    existing
    |> Ash.Changeset.for_update(:update, changes, opts)
    |> Ash.update!(opts)
    |> record()
  end

  defp record({record, _notifications}), do: record
  defp record(record), do: record

  defp checksum(body), do: :sha256 |> :crypto.hash(body) |> Base.encode16(case: :lower)

  defp now, do: DateTime.utc_now()

  # ------------------------------------------------------------------------------------------------ Google Play

  @google_kinds ["google_sales", "google_earnings", "google_installs"]

  @google_fact_fields ~w(sku parent_identifier apple_identifier title version product_type_identifier product_kind units
                         developer_proceeds proceeds_currency proceeds_total customer_price customer_total
                         customer_currency country_code device supported_platforms platform subscription period category
                         proceeds_reason preserved_pricing client order_type promo_code report_date begin_date end_date
                         row_key)a

  @type google_info :: %{
          required(:kind) => String.t(),
          required(:month) => Date.t(),
          required(:name) => String.t(),
          required(:token) => String.t(),
          required(:bytes) => non_neg_integer(),
          optional(:source_type) => String.t(),
          optional(:package) => String.t()
        }

  @doc "The kinds of Google Play imports (`sales_imports.kind`)."
  @spec google_kinds() :: [String.t()]
  def google_kinds, do: @google_kinds

  @doc """
  Import key of a Google Play report object: `kind` (`"google_sales"`, `"google_earnings"`, `"google_installs"`),
  `frequency: "MONTHLY"`, the month of the file (`period_start` = first day, `period_end` = last day) and the object's
  base name as `discriminator` (a month can have several earnings files, installs have one file per package and report).
  """
  @spec google_spec(String.t(), Date.t(), String.t()) :: spec()
  def google_spec(kind, %Date{} = month, discriminator) when kind in @google_kinds do
    first = Date.beginning_of_month(month)

    %{
      kind: kind,
      frequency: "MONTHLY",
      period_start: first,
      period_end: Date.end_of_month(first),
      discriminator: discriminator
    }
  end

  @doc """
  Imports one downloaded Google Play report object (`bodies`: the CSV texts of the object, normally one).

  `info`: `kind`, `month` (any date of the file's month), `name` (base name), `token` (change token: MD5 of the object
  or `gen-<generation>`, see `Google.Client`), `bytes`, and for installs `source_type` (`"overview"`/`"country"`) and
  `package`. The same outcomes as the Apple imports: `:imported`, `:corrected` (token differs: the object is replaced
  **as a whole, in one transaction**, `revision` bumped) and `:unchanged` (nothing is written). A report that cannot be
  parsed writes nothing and records the error on the import row; an earlier successful import stays as it was.
  Facts are replaced by `import_id`, so a month file never touches another month; `sales_daily` is rebuilt for the days
  of the old and the new facts.
  """
  @spec import_google(String.t(), struct(), google_info(), [binary()], keyword()) :: result()
  def import_google(tenant_id, source, %{kind: kind} = info, bodies, _opts \\ []) when kind in @google_kinds do
    spec = google_spec(kind, info.month, info.name)
    meta = %{checksum: info.token, bytes: info.bytes}

    if kind == "google_installs" and not Map.has_key?(app_ids_by_package(tenant_id, source), info[:package]) do
      {:error, {:invalid_report, "no app uses this package name"}}
    else
      run_parsed(tenant_id, source, spec, meta, {:lazy, fn -> parse_google(info, bodies) end}, fn imp, rows, prefix ->
        write_google(tenant_id, source, info, imp, rows, prefix)
      end)
    end
  end

  defp parse_google(%{kind: "google_sales"}, bodies), do: parse_all(bodies, &Google.SalesReport.parse/1)
  defp parse_google(%{kind: "google_earnings"}, bodies), do: parse_all(bodies, &Google.EarningsReport.parse/1)

  defp parse_google(%{kind: "google_installs", source_type: type}, bodies),
    do: parse_all(bodies, &Google.InstallsReport.parse(&1, type))

  # Several CSV files of one object are one report: rows are concatenated, the first error stops everything.
  defp parse_all(bodies, parse) do
    Enum.reduce_while(bodies, {:ok, %{rows: []}}, fn body, {:ok, acc} ->
      case parse.(body) do
        {:ok, %{rows: rows}} -> {:cont, {:ok, %{rows: acc.rows ++ rows}}}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  defp write_google(tenant_id, source, %{kind: "google_sales"}, imp, rows, prefix) do
    old_days =
      Repo.all(from(f in "sales_facts", where: f.import_id == ^imp.id, distinct: true, select: f.report_date),
        prefix: prefix
      )

    Repo.delete_all(from(f in "sales_facts", where: f.import_id == ^imp.id), prefix: prefix)

    apps = google_app_map(source, prefix)

    facts =
      Enum.map(rows, fn row ->
        row
        |> Map.take(@google_fact_fields)
        |> Map.merge(%{source_id: source.id, import_id: imp.id, app_id: Map.get(apps, row.parent_identifier)})
      end)

    # A row that another month file already delivered is skipped instead of failing the import.
    chunked_insert("sales_facts", facts, prefix, on_conflict: :nothing, conflict_target: [:source_id, :row_key])
    upsert_google_products(source, rows, apps, prefix)
    Aggregates.rebuild(tenant_id, source.id, Enum.uniq(old_days ++ Enum.map(rows, & &1.report_date)))
  end

  defp write_google(_tenant_id, source, %{kind: "google_earnings"}, imp, rows, prefix) do
    apps = google_app_map(source, prefix)
    Repo.delete_all(from(r in "sales_finance_lines", where: r.import_id == ^imp.id), prefix: prefix)

    lines =
      Enum.map(rows, fn row ->
        Map.merge(
          Map.take(
            row,
            ~w(fiscal_month start_date end_date sku apple_identifier title product_type_identifier country_of_sale
               quantity partner_share extended_partner_share partner_share_currency sale_or_return customer_price
               customer_currency transaction_type row_key)a
          ),
          %{
            source_id: source.id,
            import_id: imp.id,
            store: "google_play",
            region_code: "GP",
            app_id: Map.get(apps, row.apple_identifier)
          }
        )
      end)

    chunked_insert("sales_finance_lines", lines, prefix, on_conflict: :nothing, conflict_target: [:source_id, :row_key])
  end

  defp write_google(_tenant_id, source, %{kind: "google_installs", package: package}, imp, rows, prefix) do
    app_id = Map.get(google_app_map(source, prefix), package)

    Repo.delete_all(from(r in "sales_engagement", where: r.import_id == ^imp.id), prefix: prefix)

    chunked_insert(
      "sales_engagement",
      rows
      |> Enum.filter(&(&1.package == package))
      |> Enum.map(fn row ->
        %{
          source_id: source.id,
          import_id: imp.id,
          app_id: app_id,
          metric_date: row.metric_date,
          measure: row.measure,
          source_type: row.source_type,
          page_type: nil,
          device: nil,
          territory: row.territory,
          count: row.count,
          unique_count: nil,
          row_key: row.row_key
        }
      end),
      prefix,
      on_conflict: :nothing,
      conflict_target: [:source_id, :row_key]
    )
  end

  @doc "Map `apps.google_package_name => app id` of the tenant (the app of the source's connection wins if several share a package)."
  @spec app_ids_by_package(String.t(), struct()) :: %{String.t() => String.t()}
  def app_ids_by_package(tenant_id, source), do: google_app_map(source, Tenancy.prefix(tenant_id))

  defp google_app_map(source, prefix) do
    rows =
      Repo.all(
        from(a in "apps",
          where: not is_nil(a.google_package_name) and a.google_package_name != "",
          select: {a.google_package_name, a.id, a.google_play_connection_id}
        ),
        prefix: prefix
      )

    rows
    |> Enum.sort_by(fn {_package, id, connection} -> {connection != source.google_play_connection_id, id} end)
    |> Enum.reduce(%{}, fn {package, id, _connection}, acc -> Map.put_new(acc, package, id) end)
  end

  defp upsert_google_products(source, rows, apps, prefix) do
    products =
      rows
      |> Enum.group_by(& &1.sku)
      |> Enum.map(fn {sku, group} ->
        first = hd(group)
        dates = Enum.map(group, & &1.report_date)

        %{
          source_id: source.id,
          sku: sku,
          apple_identifier: nil,
          title: Enum.find_value(group, & &1.title),
          product_type_identifier: first.product_type_identifier,
          kind: google_product_kind(first.product_kind),
          parent_sku: if(sku == first.parent_identifier, do: nil, else: first.parent_identifier),
          app_id: Map.get(apps, first.parent_identifier),
          first_seen_on: Enum.min(dates, Date),
          last_seen_on: Enum.max(dates, Date)
        }
      end)

    upsert_product_rows(products, prefix)
  end

  defp google_product_kind("download"), do: "app"
  defp google_product_kind(kind) when kind in ["iap", "subscription"], do: kind
  defp google_product_kind(_), do: "other"

  @doc """
  Google Play imports of kind `google_installs` that wrote rows once but have none now (the app was deleted, which
  cascades to its analytics rows). They are removed so the next pass imports them again. Returns the number removed.
  """
  @spec reset_orphaned_installs(String.t(), String.t()) :: non_neg_integer()
  def reset_orphaned_installs(tenant_id, source_id) do
    SQL.run(tenant_id, fn ->
      %{num_rows: count} =
        Repo.query!(
          """
          DELETE FROM sales_imports i
          WHERE i.source_id = $1 AND i.kind = 'google_installs' AND i.row_count > 0
            AND NOT EXISTS (SELECT 1 FROM sales_engagement e WHERE e.import_id = i.id)
          """,
          [source_id]
        )

      count
    end)
  end

  @doc """
  Assigns Google Play facts, products and earnings lines that have no app yet (the app was added or its package name
  set later) by `apps.google_package_name` and rebuilds `sales_daily` for the affected days. Returns the number of
  facts that were linked.
  """
  @spec relink_google(String.t(), struct()) :: non_neg_integer()
  def relink_google(tenant_id, %SalesSource{} = source) do
    SQL.run(tenant_id, fn ->
      Repo.query!(
        """
        WITH picked AS (
          SELECT DISTINCT ON (a.google_package_name) a.google_package_name AS package, a.id
          FROM apps a
          WHERE a.google_package_name IS NOT NULL AND a.google_package_name <> ''
          ORDER BY a.google_package_name, (a.google_play_connection_id = $2) DESC NULLS LAST, a.id
        )
        UPDATE sales_products p SET app_id = picked.id, updated_at = (now() AT TIME ZONE 'utc')
        FROM picked
        WHERE p.source_id = $1 AND p.app_id IS NULL AND p.parent_sku = picked.package
        """,
        [source.id, source.google_play_connection_id]
      )

      Repo.query!(
        """
        WITH picked AS (
          SELECT DISTINCT ON (a.google_package_name) a.google_package_name AS package, a.id
          FROM apps a
          WHERE a.google_package_name IS NOT NULL AND a.google_package_name <> ''
          ORDER BY a.google_package_name, (a.google_play_connection_id = $2) DESC NULLS LAST, a.id
        )
        UPDATE sales_finance_lines l SET app_id = picked.id, updated_at = (now() AT TIME ZONE 'utc')
        FROM picked
        WHERE l.source_id = $1 AND l.app_id IS NULL AND l.store = 'google_play' AND l.apple_identifier = picked.package
        """,
        [source.id, source.google_play_connection_id]
      )

      %{rows: rows} =
        Repo.query!(
          """
          WITH picked AS (
            SELECT DISTINCT ON (a.google_package_name) a.google_package_name AS package, a.id
            FROM apps a
            WHERE a.google_package_name IS NOT NULL AND a.google_package_name <> ''
            ORDER BY a.google_package_name, (a.google_play_connection_id = $2) DESC NULLS LAST, a.id
          )
          UPDATE sales_facts f SET app_id = picked.id, updated_at = (now() AT TIME ZONE 'utc')
          FROM picked
          WHERE f.source_id = $1 AND f.app_id IS NULL AND f.platform = 'android' AND f.parent_identifier = picked.package
          RETURNING f.report_date
          """,
          [source.id, source.google_play_connection_id]
        )

      Aggregates.rebuild(tenant_id, source.id, rows |> Enum.map(&hd/1) |> Enum.uniq())
      length(rows)
    end)
  end

  # ------------------------------------------------------------------------------------------------ writers

  defp write_sales(tenant_id, source, date, imp, rows, prefix) do
    Repo.delete_all(from(f in "sales_facts", where: f.source_id == ^source.id and f.report_date == ^date),
      prefix: prefix
    )

    apps = app_map(source, prefix)
    by_sku = app_rows_by_sku(rows, apps)
    stored = stored_parents(source, rows, by_sku, prefix)
    app_for = fn row -> app_for_row(row, apps, by_sku, stored) end

    facts =
      Enum.map(rows, fn row ->
        kind = ProductKinds.classify(row.product_type_identifier)

        row
        |> Map.take(
          ~w(sku title version product_type_identifier units developer_proceeds proceeds_currency customer_price
                       customer_currency country_code device supported_platforms subscription period category proceeds_reason
                       preserved_pricing client order_type promo_code proceeds_total customer_total row_key apple_identifier
                       parent_identifier begin_date end_date)a
        )
        |> Map.merge(%{
          source_id: source.id,
          import_id: imp.id,
          app_id: app_for.(row),
          report_date: date,
          product_kind: kind,
          platform: ProductKinds.platform(row.supported_platforms, row.device)
        })
      end)

    chunked_insert("sales_facts", facts, prefix)
    upsert_products(source, rows, facts, date, prefix)
    Aggregates.rebuild(tenant_id, source.id, [date])
  end

  defp insert_rows(table, rows, imp, prefix) do
    Repo.delete_all(from(r in table, where: r.import_id == ^imp.id), prefix: prefix)
    chunked_insert(table, rows, prefix)
  end

  defp chunked_insert(table, rows, prefix, opts \\ []) do
    rows
    |> Enum.chunk_every(@chunk)
    |> Enum.each(&Repo.insert_all(table, &1, [prefix: prefix] ++ opts))
  end

  defp errors_for(%{store: "google_play"}), do: Google.Errors
  defp errors_for(_source), do: Errors

  defp write_engagement(source, app, family, instance, imp, rows, prefix) do
    measures = MetriOwl.Sales.Apple.AnalyticsReports.measures(family)
    dates = rows |> Enum.map(& &1.metric_date) |> Enum.uniq()
    superseded = newer_dates(source, app, measures, dates, instance.processing_date, prefix)
    keep = Enum.reject(rows, &(&1.metric_date in superseded))
    keep_dates = keep |> Enum.map(& &1.metric_date) |> Enum.uniq()

    # Replace, not merge: the instance's dates lose all rows of its measures first (an absent row = withheld, not 0).
    Repo.delete_all(
      from(e in "sales_engagement",
        where:
          e.source_id == ^source.id and e.app_id == ^app.id and e.metric_date in ^keep_dates and e.measure in ^measures
      ),
      prefix: prefix
    )

    chunked_insert(
      "sales_engagement",
      Enum.map(keep, fn row ->
        %{
          source_id: source.id,
          import_id: imp.id,
          app_id: app.id,
          metric_date: row.metric_date,
          measure: row.measure,
          source_type: row.source_type,
          page_type: row.page_type,
          device: row.device,
          territory: row.territory,
          count: row.count,
          unique_count: row.unique_count,
          row_key: row.row_key
        }
      end),
      prefix
    )
  end

  defp newer_dates(_source, _app, _measures, [], _processing, _prefix), do: []

  defp newer_dates(source, app, measures, dates, processing_date, prefix) do
    query =
      from(e in "sales_engagement",
        join: i in "sales_imports",
        on: i.id == e.import_id,
        where:
          e.source_id == ^source.id and e.app_id == ^app.id and e.measure in ^measures and e.metric_date in ^dates and
            i.period_start > ^processing_date,
        distinct: true,
        select: e.metric_date
      )

    Repo.all(query, prefix: prefix)
  end

  # ------------------------------------------------------------------------------------------------ products

  @doc "Map `apps.apple_id => app id` of the tenant (the app of the source's connection wins if several share an id)."
  @spec app_ids_by_apple_id(String.t(), struct()) :: %{String.t() => String.t()}
  def app_ids_by_apple_id(tenant_id, source), do: app_map(source, Tenancy.prefix(tenant_id))

  defp app_map(source, prefix) do
    rows =
      Repo.all(from(a in "apps", where: not is_nil(a.apple_id), select: {a.apple_id, a.id, a.connection_id}),
        prefix: prefix
      )

    rows
    |> Enum.sort_by(fn {_apple, id, connection} -> {connection != source.connection_id, id} end)
    |> Enum.reduce(%{}, fn {apple_id, id, _connection}, acc -> Map.put_new(acc, apple_id, id) end)
  end

  defp product_app_maps(source, prefix) do
    rows =
      Repo.all(
        from(p in "sales_products",
          where: p.source_id == ^source.id and not is_nil(p.app_id),
          select: {p.apple_identifier, p.sku, p.app_id}
        ),
        prefix: prefix
      )

    %{
      by_apple_id: for({apple_id, _sku, app_id} <- rows, apple_id, into: %{}, do: {apple_id, app_id}),
      by_sku: Map.new(rows, fn {_apple_id, sku, app_id} -> {sku, app_id} end)
    }
  end

  defp app_kind?(kind), do: kind in ["download", "redownload", "update"]

  defp app_rows_by_sku(rows, apps) do
    for row <- rows,
        app_kind?(ProductKinds.classify(row.product_type_identifier)),
        app_id = Map.get(apps, row.apple_identifier),
        into: %{},
        do: {row.sku, app_id}
  end

  defp stored_parents(source, rows, by_sku, prefix) do
    parents =
      rows
      |> Enum.map(& &1.parent_identifier)
      |> Enum.reject(&(is_nil(&1) or Map.has_key?(by_sku, &1)))
      |> Enum.uniq()

    if parents == [] do
      %{}
    else
      query =
        from(p in "sales_products",
          where: p.source_id == ^source.id and p.sku in ^parents and not is_nil(p.app_id),
          select: {p.sku, p.app_id}
        )

      query |> Repo.all(prefix: prefix) |> Map.new()
    end
  end

  defp app_for_row(row, apps, by_sku, stored) do
    case ProductKinds.classify(row.product_type_identifier) do
      kind when kind in ["download", "redownload", "update"] ->
        Map.get(apps, row.apple_identifier)

      kind when kind in ["iap", "subscription"] ->
        Map.get(by_sku, row.parent_identifier) || Map.get(stored, row.parent_identifier)

      _ ->
        Map.get(apps, row.apple_identifier) || Map.get(by_sku, row.parent_identifier) ||
          Map.get(stored, row.parent_identifier)
    end
  end

  defp upsert_products(source, rows, facts, date, prefix) do
    app_by_sku = Map.new(facts, &{&1.sku, &1.app_id})

    products =
      rows
      |> Enum.uniq_by(& &1.sku)
      |> Enum.map(fn row ->
        %{
          source_id: source.id,
          sku: row.sku,
          apple_identifier: row.apple_identifier,
          title: row.title,
          product_type_identifier: row.product_type_identifier,
          kind: product_kind(row.product_type_identifier),
          parent_sku: row.parent_identifier,
          app_id: Map.get(app_by_sku, row.sku),
          first_seen_on: date,
          last_seen_on: date
        }
      end)

    upsert_product_rows(products, prefix)
  end

  defp upsert_product_rows(products, prefix) do
    conflict =
      from(p in "sales_products",
        update: [
          set: [
            apple_identifier: fragment("COALESCE(EXCLUDED.apple_identifier, ?)", p.apple_identifier),
            title: fragment("COALESCE(EXCLUDED.title, ?)", p.title),
            product_type_identifier:
              fragment("COALESCE(EXCLUDED.product_type_identifier, ?)", p.product_type_identifier),
            kind: fragment("EXCLUDED.kind"),
            parent_sku: fragment("COALESCE(EXCLUDED.parent_sku, ?)", p.parent_sku),
            app_id: fragment("COALESCE(EXCLUDED.app_id, ?)", p.app_id),
            first_seen_on: fragment("LEAST(?, EXCLUDED.first_seen_on)", p.first_seen_on),
            last_seen_on: fragment("GREATEST(?, EXCLUDED.last_seen_on)", p.last_seen_on),
            updated_at: fragment("(now() AT TIME ZONE 'utc')")
          ]
        ]
      )

    products
    |> Enum.chunk_every(@chunk)
    |> Enum.each(
      &Repo.insert_all("sales_products", &1, prefix: prefix, on_conflict: conflict, conflict_target: [:source_id, :sku])
    )
  end

  defp product_kind(type) do
    kind = ProductKinds.classify(type)

    cond do
      app_kind?(kind) and String.ends_with?(String.upcase(type || ""), "-B") -> "bundle"
      app_kind?(kind) -> "app"
      kind in ["iap", "subscription"] -> kind
      true -> "other"
    end
  end

  @doc """
  Assigns facts, products and finance lines that have no app yet (`app_id` is `nil`) after an app sync or when the
  parent app product appeared, and rebuilds `sales_daily` for the affected days. Returns the number of facts that were
  linked.
  """
  @spec relink(String.t(), struct()) :: non_neg_integer()
  def relink(tenant_id, %SalesSource{} = source) do
    SQL.run(tenant_id, fn ->
      Repo.query!(
        """
        WITH picked AS (
          SELECT DISTINCT ON (a.apple_id) a.apple_id, a.id
          FROM apps a
          WHERE a.apple_id IS NOT NULL
          ORDER BY a.apple_id, (a.connection_id = $2) DESC NULLS LAST, a.id
        )
        UPDATE sales_products p SET app_id = picked.id, updated_at = (now() AT TIME ZONE 'utc')
        FROM picked
        WHERE p.source_id = $1 AND p.app_id IS NULL AND p.kind IN ('app', 'bundle') AND p.apple_identifier = picked.apple_id
        """,
        [source.id, source.connection_id]
      )

      Repo.query!(
        """
        UPDATE sales_products c SET app_id = p.app_id, updated_at = (now() AT TIME ZONE 'utc')
        FROM sales_products p
        WHERE c.source_id = $1 AND c.app_id IS NULL AND p.source_id = $1 AND p.app_id IS NOT NULL
          AND p.sku = c.parent_sku
        """,
        [source.id]
      )

      # The Apple ID is the more specific match, the SKU serves lines or products without one.
      Repo.query!(
        """
        WITH picked AS (
          SELECT DISTINCT ON (l.id) l.id, p.app_id
          FROM sales_finance_lines l
          JOIN sales_products p ON p.source_id = l.source_id AND p.app_id IS NOT NULL
            AND (p.apple_identifier = l.apple_identifier OR p.sku = l.sku)
          WHERE l.source_id = $1 AND l.app_id IS NULL AND l.store = 'apple'
          ORDER BY l.id, (p.apple_identifier = l.apple_identifier) DESC NULLS LAST, p.id
        )
        UPDATE sales_finance_lines l SET app_id = picked.app_id, updated_at = (now() AT TIME ZONE 'utc')
        FROM picked
        WHERE l.id = picked.id
        """,
        [source.id]
      )

      %{rows: rows} =
        Repo.query!(
          """
          UPDATE sales_facts f SET app_id = p.app_id, updated_at = (now() AT TIME ZONE 'utc')
          FROM sales_products p
          WHERE f.source_id = $1 AND f.app_id IS NULL AND p.source_id = $1 AND p.app_id IS NOT NULL AND p.sku = f.sku
          RETURNING f.report_date
          """,
          [source.id]
        )

      Aggregates.rebuild(tenant_id, source.id, rows |> Enum.map(&hd/1) |> Enum.uniq())
      length(rows)
    end)
  end
end
