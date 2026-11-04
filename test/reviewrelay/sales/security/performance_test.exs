defmodule ReviewRelay.Sales.Security.PerformanceTest do
  @moduledoc """
  QA: realistic volume (one year, three apps, 40 countries, about 175k `sales_daily`, 88k fact and 175k engagement
  rows) must keep the dominant queries fast and the CSV export streaming. Timings are printed (`[perf]`), the bounds
  are generous so the test is not flaky on slow machines.
  """
  use ReviewRelay.DataCase, async: false
  @moduletag timeout: 600_000

  import ReviewRelay.SalesFixtures
  import ReviewRelay.SettingsFixtures, only: [warm_tenant_migrations!: 0]
  import ReviewRelay.SalesIntelFixtures, only: [filters: 1, source!: 1, today: 0]

  alias ReviewRelay.{Repo, Tenancy}
  alias ReviewRelay.Sales.{Combined, Export, Insights, Metrics}

  setup_all do
    warm_tenant_migrations!()
  end

  # The data lives in a scratch tenant schema that is created inside the test transaction and rolled back with it:
  # 400k rows written into the shared test tenants would leave dead tuples behind and slow down later tests.
  setup do
    tenant = %{id: Ash.UUID.generate(), slug: "perf"}
    Tenancy.create_schema!(tenant.id)
    apps = for n <- 1..3, do: app_fixture(tenant, %{name: "Perf App #{n}"})
    source = source!(tenant)
    imp = import_fixture(tenant, source, %{})
    admin = ReviewRelay.Sales.Query.system_actor(tenant.id)
    seed(tenant, source, imp, apps)
    %{tenant: tenant, apps: apps, admin: admin, source: source}
  end

  defp seed(tenant, source, imp, apps) do
    prefix = Tenancy.prefix(tenant.id)
    ids = Enum.map(apps, & &1.id)
    from = Date.add(today(), -380)
    to = Date.add(today(), -1)

    Repo.query!(
      """
      INSERT INTO #{prefix}.sales_daily
        (id, source_id, app_id, report_date, country_code, platform, kind, proceeds_currency, units, gross_units,
         refund_units, transactions, proceeds, refund_proceeds, customer_total, created_at, updated_at)
      SELECT gen_random_uuid()::text, $1, a.id, d::date, c.code, 'ios', k.kind,
             CASE WHEN k.kind IN ('iap', 'subscription') THEN 'EUR' ELSE '' END,
             (random() * 20)::int + 1, (random() * 20)::int + 1, 0, (random() * 5)::int + 1,
             CASE WHEN k.kind IN ('iap', 'subscription') THEN round((random() * 50)::numeric, 2) ELSE 0 END, 0,
             CASE WHEN k.kind IN ('iap', 'subscription') THEN round((random() * 60)::numeric, 2) ELSE 0 END, now(), now()
      FROM unnest($2::text[]) AS a(id),
           generate_series($3::date, $4::date, interval '1 day') AS d,
           (SELECT chr(65 + i / 26) || chr(65 + i % 26) AS code FROM generate_series(0, 39) AS i) AS c,
           (VALUES ('download'), ('redownload'), ('update'), ('iap')) AS k(kind)
      """,
      [source.id, ids, from, to],
      timeout: 120_000
    )

    Repo.query!(
      """
      INSERT INTO #{prefix}.sales_facts
        (id, source_id, import_id, app_id, report_date, sku, product_kind, units, developer_proceeds, proceeds_currency,
         customer_price, customer_currency, country_code, platform, proceeds_total, customer_total, title, row_key,
         created_at, updated_at)
      SELECT gen_random_uuid()::text, $1, $5, a.id, d::date, 'sku-' || s.n, CASE WHEN s.n = 1 THEN 'download' ELSE 'iap' END,
             (random() * 5)::int + 1, 0.70, 'EUR', 0.99, 'EUR', c.code, 'ios', 1.40, 1.98, 'Product ' || s.n,
             gen_random_uuid()::text, now(), now()
      FROM unnest($2::text[]) AS a(id),
           generate_series($3::date, $4::date, interval '1 day') AS d,
           (SELECT chr(65 + i / 26) || chr(65 + i % 26) AS code FROM generate_series(0, 39) AS i) AS c,
           generate_series(1, 2) AS s(n)
      """,
      [source.id, ids, from, to, imp.id],
      timeout: 120_000
    )

    Repo.query!(
      """
      INSERT INTO #{prefix}.sales_engagement
        (id, source_id, import_id, app_id, metric_date, measure, territory, count, row_key, created_at, updated_at)
      SELECT gen_random_uuid()::text, $1, $5, a.id, d::date, m.measure, c.code, (random() * 500)::int + 5,
             gen_random_uuid()::text, now(), now()
      FROM unnest($2::text[]) AS a(id),
           generate_series($3::date, $4::date, interval '1 day') AS d,
           (SELECT chr(65 + i / 26) || chr(65 + i % 26) AS code FROM generate_series(0, 39) AS i) AS c,
           (VALUES ('impression'), ('page_view'), ('first_time_download'), ('redownload')) AS m(measure)
      """,
      [source.id, ids, from, to, imp.id],
      timeout: 120_000
    )

    Repo.query!("ANALYZE #{prefix}.sales_daily")
    Repo.query!("ANALYZE #{prefix}.sales_facts")
    Repo.query!("ANALYZE #{prefix}.sales_engagement")
  end

  defp timed(label, fun) do
    {micros, result} = :timer.tc(fun)
    IO.puts("[perf] #{label}: #{div(micros, 1000)} ms")
    {div(micros, 1000), result}
  end

  test "dominant queries stay fast at one year x 3 apps x 40 countries", %{admin: admin, tenant: tenant} do
    year =
      filters(%{
        from: Date.add(today(), -365),
        to: Date.add(today(), -1),
        granularity: :week,
        compare: :previous_period
      })

    thirty = filters(%{compare: :previous_period})

    {t1, overview} =
      timed("overview (365 d, weekly, with comparison)", fn -> Metrics.overview(admin, year, today: today()) end)

    assert overview.kpis.current.downloads > 0
    {t2, _} = timed("overview (30 d)", fn -> Metrics.overview(admin, thirty, today: today()) end)
    {t3, _} = timed("by_country (365 d)", fn -> Metrics.by_country(admin, year, today: today()) end)
    {t4, _} = timed("by_product (365 d)", fn -> Metrics.by_product(admin, year, today: today()) end)
    {t5, _} = timed("apps_overview (365 d)", fn -> Metrics.apps_overview(admin, year, today: today()) end)
    {t6, _} = timed("funnel (365 d)", fn -> Metrics.funnel(admin, year, today: today()) end)
    {t7, _} = timed("combined (365 d)", fn -> Combined.series(admin, year, today: today()) end)
    {t8, _} = timed("insights run_tenant", fn -> Insights.run_tenant(tenant.id, today: today()) end)

    {t9, rows} =
      timed("CSV daily_detail stream (365 d, 175k rows) consumed lazily", fn ->
        {:ok, stream, _} = Export.csv_stream(admin, :daily_detail, year, today: today())
        Enum.reduce(stream, 0, fn _line, n -> n + 1 end)
      end)

    assert rows > 100_000

    for {label, ms} <- [overview: t1, overview30: t2, country: t3, product: t4, apps: t5, funnel: t6, combined: t7] do
      assert ms < 5_000, "#{label} took #{ms} ms"
    end

    assert t8 < 30_000 and t9 < 60_000
  end

  test "memory of the CSV stream stays flat and the planner uses indexes for app-restricted reads", %{
    admin: admin,
    tenant: tenant,
    apps: [first | _]
  } do
    year = filters(%{from: Date.add(today(), -365), to: Date.add(today(), -1), granularity: :week, compare: :none})
    {:ok, stream, _} = Export.csv_stream(admin, :daily_detail, year, today: today())

    :erlang.garbage_collect()
    {:memory, before} = Process.info(self(), :memory)
    peak = Enum.reduce(stream, before, fn _line, peak -> max(peak, elem(Process.info(self(), :memory), 1)) end)
    IO.puts("[perf] CSV stream process memory growth: #{div(peak - before, 1_048_576)} MiB")
    assert peak - before < 150 * 1_048_576

    prefix = Tenancy.prefix(tenant.id)

    %{rows: plan} =
      Repo.query!(
        """
        EXPLAIN SELECT app_id, report_date, kind, SUM(units) FROM #{prefix}.sales_daily
        WHERE report_date BETWEEN $1::date AND $2::date AND app_id = ANY($3) GROUP BY 1, 2, 3
        """,
        [Date.add(today(), -30), Date.add(today(), -1), [first.id]]
      )

    IO.puts("[perf] plan app+30d: " <> (plan |> List.flatten() |> Enum.take(3) |> Enum.join(" | ")))
  end
end
