defmodule ReviewRelay.SalesIntelFixtures do
  @moduledoc """
  Bulk fixtures for the metrics, insight, report and export tests of the intelligence agent: whole day series are
  inserted with `Repo.insert_all` (an Ash create per row would make the 60 to 90 day series of the insight tests
  slow). Complements `ReviewRelay.SalesFixtures`.
  """

  alias ReviewRelay.{Fixtures, Repo, SalesFixtures, Tenancy}

  @today ~D[2026-11-04]

  @doc "The fixed 'today' (Pacific day) of the tests; yesterday is the newest possible report day."
  def today, do: @today

  @doc "Filters for a range ending yesterday (relative to `today/0`); `overrides` are merged over the defaults."
  def filters(overrides \\ %{}) do
    %{from: Date.add(@today, -30), to: Date.add(@today, -1), granularity: :day, compare: :none}
    |> Map.merge(Map.new(overrides))
    |> ReviewRelay.Sales.Filters.normalize_filters(today: @today)
  end

  @doc "A source that is current: synced through yesterday, history from `history_days` days back."
  def source!(tenant, attrs \\ %{}) do
    SalesFixtures.source_fixture(
      tenant,
      Map.merge(
        %{
          status: "ok",
          analytics_enabled: true,
          sales_synced_through: Date.add(@today, -1),
          history_from: Date.add(@today, -400)
        },
        Map.new(attrs)
      )
    )
  end

  @doc "Inserts `sales_daily` rows (defaults: DE, ios, download, no money)."
  def insert_daily(tenant, source, app, rows) do
    ts = NaiveDateTime.utc_now()

    entries =
      Enum.map(rows, fn row ->
        row = Map.new(row)
        units = Map.get(row, :units, 0)

        Map.merge(
          %{
            id: Ash.UUID.generate(),
            source_id: source.id,
            app_id: app.id,
            country_code: "DE",
            platform: "ios",
            kind: "download",
            proceeds_currency: "",
            units: units,
            gross_units: max(units, 0),
            refund_units: 0,
            transactions: 0,
            proceeds: Decimal.new(0),
            refund_proceeds: Decimal.new(0),
            customer_total: Decimal.new(0),
            created_at: ts,
            updated_at: ts
          },
          row
        )
      end)

    entries
    |> Enum.chunk_every(500)
    |> Enum.each(&Repo.insert_all("sales_daily", &1, prefix: Tenancy.prefix(tenant.id)))

    :ok
  end

  @doc "One `download` row per day in `from..to`; `value` is a number or `fn date -> number end`."
  def download_series(tenant, source, app, from, to, value, extra \\ %{}) do
    rows =
      for date <- Date.range(from, to) do
        units = if is_function(value, 1), do: value.(date), else: value
        Map.merge(%{report_date: date, kind: "download", units: units}, Map.new(extra))
      end

    insert_daily(tenant, source, app, rows)
  end

  @doc "Paid-app / IAP rows with money: one row per day, `units` sold at `price` proceeds each in `currency`."
  def sales_series(tenant, source, app, from, to, value, opts \\ []) do
    currency = Keyword.get(opts, :currency, "EUR")
    price = Decimal.new(Keyword.get(opts, :price, "2.00"))
    kind = Keyword.get(opts, :kind, "iap")

    rows =
      for date <- Date.range(from, to) do
        units = if is_function(value, 1), do: value.(date), else: value
        total = Decimal.mult(price, units)

        %{
          report_date: date,
          kind: kind,
          units: units,
          transactions: units,
          proceeds_currency: currency,
          proceeds: total,
          customer_total: Decimal.mult(total, Decimal.new("1.4"))
        }
      end

    insert_daily(tenant, source, app, rows)
  end

  @doc "Inserts `sales_engagement` rows `{date, measure, count}` (territory DE unless given)."
  def insert_engagement(tenant, source, app, rows) do
    import = SalesFixtures.import_fixture(tenant, source, %{kind: "analytics", frequency: "DAILY"})
    ts = NaiveDateTime.utc_now()

    entries =
      Enum.map(rows, fn row ->
        {date, measure, count, territory} =
          case row do
            {d, m, c} -> {d, m, c, "DE"}
            {d, m, c, t} -> {d, m, c, t}
          end

        %{
          id: Ash.UUID.generate(),
          source_id: source.id,
          import_id: import.id,
          app_id: app.id,
          metric_date: date,
          measure: measure,
          territory: territory,
          count: count,
          row_key: "eng-#{Fixtures.unique()}",
          created_at: ts,
          updated_at: ts
        }
      end)

    entries
    |> Enum.chunk_every(500)
    |> Enum.each(&Repo.insert_all("sales_engagement", &1, prefix: Tenancy.prefix(tenant.id)))

    :ok
  end

  @doc "A release note at a Pacific day (noon UTC)."
  def release!(tenant, app, version, date, attrs \\ %{}) do
    Fixtures.create!(
      tenant,
      ReviewRelay.Reviews.ReleaseNote,
      Map.merge(
        %{
          app_id: app.id,
          source: "app_store",
          platform: "IOS",
          version: version,
          locale: "de-DE",
          notes: "Release #{version}",
          released_at: DateTime.new!(date, ~T[18:00:00], "Etc/UTC"),
          synced_at: DateTime.utc_now()
        },
        Map.new(attrs)
      )
    )
  end

  @doc "A review on a Pacific day (noon Pacific time is always the same UTC day)."
  def review!(tenant, app, date, rating, attrs \\ %{}) do
    Fixtures.review_fixture(
      tenant,
      app,
      Map.merge(
        %{rating: rating, apple_created_at: DateTime.new!(date, ~T[19:00:00], "Etc/UTC"), status: "imported"},
        Map.new(attrs)
      )
    )
  end

  @doc "Several reviews: `[{date, rating}, ...]`."
  def reviews!(tenant, app, specs), do: Enum.map(specs, fn {date, rating} -> review!(tenant, app, date, rating) end)
end
