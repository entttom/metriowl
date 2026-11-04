defmodule ReviewRelay.SalesMultiFixtures do
  @moduledoc """
  Fixtures for the tests of the two-store (App Store + Google Play) read model: an app that is in both stores, an
  Apple and a Google Play source, hand-countable daily rows and install statistics. Complements
  `ReviewRelay.SalesIntelFixtures` (same `today/0`).
  """

  import ReviewRelay.Fixtures, only: [app_fixture: 2]

  alias ReviewRelay.{Fixtures, Repo, SalesFixtures, SalesIntelFixtures, Tenancy}

  @bucket "pubsite_prod_rev_01234567890987654321"

  @doc "Apple source (current), Google Play source (synced through `google_through`) and an app in both stores."
  def setup_stores(tenant, opts \\ []) do
    through = Keyword.get(opts, :google_through, Date.add(SalesIntelFixtures.today(), -1))
    app = app_fixture(tenant, %{name: "Duo App", apple_id: "6450099001", google_package_name: "de.demo.duo"})

    apple = SalesIntelFixtures.source!(tenant)

    google =
      SalesIntelFixtures.source!(tenant, %{
        store: "google_play",
        vendor_number: nil,
        gcs_bucket: @bucket,
        name: "Google Play",
        sales_synced_through: through,
        finance_enabled: true
      })

    %{app: app, apple: apple, google: google}
  end

  @doc """
  Hand-countable Apple data for `from..to`: 10 free downloads a day (gross 10) and 2 IAP units a day at 2.00 EUR
  proceeds (customer billing 5.60 EUR a day in total).
  """
  def apple_days(tenant, ctx, from, to, opts \\ []) do
    downloads = Keyword.get(opts, :downloads, 10)
    iap = Keyword.get(opts, :iap, 2)

    SalesIntelFixtures.download_series(tenant, ctx.apple, ctx.app, from, to, downloads)
    SalesIntelFixtures.sales_series(tenant, ctx.apple, ctx.app, from, to, iap)
  end

  @doc """
  Hand-countable Google data for `from..to`: 3 paid app purchases a day (3.99 EUR each, 11.97 EUR customer billing)
  and 1 IAP a day at 5.50 CHF. No proceeds (NULL), proceeds currency empty, platform android.
  """
  def google_days(tenant, ctx, from, to, opts \\ []) do
    paid = Keyword.get(opts, :paid, 3)

    rows =
      for date <- Date.range(from, to), row <- google_rows(date, paid) do
        row
      end

    SalesIntelFixtures.insert_daily(tenant, ctx.google, ctx.app, rows)
  end

  defp google_rows(date, paid) do
    base = %{
      report_date: date,
      platform: "android",
      proceeds_currency: "",
      proceeds: nil,
      refund_proceeds: nil
    }

    [
      Map.merge(base, %{
        kind: "download",
        units: paid,
        gross_units: paid,
        transactions: paid,
        customer_currency: "EUR",
        customer_total: Decimal.mult(Decimal.new("3.99"), paid)
      }),
      Map.merge(base, %{
        kind: "iap",
        units: 1,
        gross_units: 1,
        transactions: 1,
        customer_currency: "CHF",
        customer_total: Decimal.new("5.50")
      })
    ]
  end

  @doc """
  Google install statistics for `from..to`: `install_user` `installs` a day as the `overview` row and the same installs
  split into two `country` rows (DE 62.5 %, AT 37.5 % - a multiple of 8 keeps whole numbers), `uninstall_user`
  `uninstalls` a day and an `active_device` snapshot of 5000 (overview).
  """
  def google_installs(tenant, ctx, from, to, opts \\ []) do
    installs = Keyword.get(opts, :installs, 40)
    uninstalls = Keyword.get(opts, :uninstalls, 10)
    value = fn date -> if is_function(installs, 1), do: installs.(date), else: installs end

    rows =
      for date <- Date.range(from, to), row <- install_rows(date, value.(date), uninstalls) do
        row
      end

    insert_engagement(tenant, ctx.google, ctx.app, rows)
  end

  defp install_rows(date, installs, uninstalls) do
    de = div(installs * 5, 8)

    [
      {date, "install_user", installs, nil, "overview"},
      {date, "install_user", de, "DE", "country"},
      {date, "install_user", installs - de, "AT", "country"},
      {date, "uninstall_user", uninstalls, nil, "overview"},
      {date, "active_device", 5000, nil, "overview"}
    ]
  end

  @doc "Inserts `sales_engagement` rows `{date, measure, count, territory, source_type}`."
  def insert_engagement(tenant, source, app, rows) do
    import = SalesFixtures.import_fixture(tenant, source, %{kind: "google_installs", frequency: "MONTHLY"})
    ts = NaiveDateTime.utc_now()

    entries =
      Enum.map(rows, fn {date, measure, count, territory, source_type} ->
        %{
          id: Ash.UUID.generate(),
          source_id: source.id,
          import_id: import.id,
          app_id: app.id,
          metric_date: date,
          measure: measure,
          source_type: source_type,
          territory: territory,
          count: count,
          row_key: "geng-#{Fixtures.unique()}",
          created_at: ts,
          updated_at: ts
        }
      end)

    entries
    |> Enum.chunk_every(500)
    |> Enum.each(&Repo.insert_all("sales_engagement", &1, prefix: Tenancy.prefix(tenant.id)))

    :ok
  end

  @doc "A Google earnings line (`store: google_play`, region GP) of a calendar month."
  def google_finance_line(tenant, ctx, month, type, amount, attrs \\ %{}) do
    SalesFixtures.finance_line_fixture(
      tenant,
      ctx.google,
      ctx.app,
      Map.merge(
        %{
          store: "google_play",
          fiscal_month: month,
          region_code: "GP",
          transaction_type: type,
          quantity: if(type == "Charge", do: 3, else: 0),
          partner_share: nil,
          extended_partner_share: Decimal.new(amount),
          partner_share_currency: "EUR"
        },
        Map.new(attrs)
      )
    )
  end
end
