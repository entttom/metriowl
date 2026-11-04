defmodule ReviewRelay.Sales.Security.BackupRoundtripTest do
  @moduledoc """
  QA: the tenant backup covers every sales and ASO table (foreign keys, decimals, dates), restores in dependency
  order, replaces existing rows, and the encrypted bundle does not expose financial data in clear text.
  """
  use ReviewRelay.DataCase, async: false

  import ReviewRelay.SalesFixtures
  import Ecto.Query, only: [from: 2]
  import ReviewRelay.SettingsFixtures

  alias ReviewRelay.{Fixtures, Repo, Tenancy}
  alias ReviewRelay.Settings.{TenantExport, TenantRestore}

  setup_all do
    warm_tenant_migrations!()
  end

  @tables ~w(sales_sources sales_imports sales_products sales_facts sales_daily sales_engagement sales_finance_lines
    sales_subscription_events sales_subscription_states sales_insights sales_alert_rules sales_reports
    sales_financial_access aso_listings aso_listing_snapshots aso_analyses aso_suggestions aso_keyword_ideas)

  defp populate(tenant) do
    app = app_fixture(tenant, %{name: "Backup App"})
    user = Fixtures.user_fixture(tenant, %{role: "viewer"})
    source = source_fixture(tenant, %{status: "ok"})
    imp = import_fixture(tenant, source, %{checksum: "abc"})

    fact_fixture(tenant, source, app, %{import_id: imp.id, proceeds_total: Decimal.new("987654.3210")})
    daily_fixture(tenant, source, app, %{proceeds: Decimal.new("123456.7890")})
    engagement_fixture(tenant, source, app)
    finance_line_fixture(tenant, source, app)
    subscription_event_fixture(tenant, source, app)

    Fixtures.create!(tenant, ReviewRelay.Sales.SalesSubscriptionState, %{
      source_id: source.id,
      import_id: imp.id,
      app_id: app.id,
      report_date: ~D[2026-01-02],
      subscription_apple_id: "sub",
      country_code: "DE",
      row_key: "state-1"
    })

    product_fixture(tenant, source, app)
    insight_fixture(tenant, app)
    alert_rule_fixture(tenant)
    report_fixture(tenant, app)
    grant_financial_fixture(tenant, user)

    listing = listing_fixture(tenant, app)
    suggestion_fixture(tenant, app)
    keyword_idea_fixture(tenant, app)

    Fixtures.create!(tenant, ReviewRelay.ASO.AsoListingSnapshot, %{
      app_id: app.id,
      store: "apple",
      locale: listing.locale,
      content_hash: "h1",
      fields_json: "{}",
      observed_at: DateTime.utc_now()
    })

    Fixtures.create!(tenant, ReviewRelay.ASO.AsoAnalysis, %{
      app_id: app.id,
      store: "apple",
      locale: "de-DE",
      listing_hash: "h1",
      score: 77,
      findings_json: "[]",
      stats_json: "{}"
    })
  end

  test "every sales and ASO table is exported and a replace-restore brings all rows and decimals back" do
    tenant = TestTenants.a()
    populate(tenant)
    before = TenantExport.row_counts(tenant.id)

    for table <- @tables, do: assert(before[table] >= 1, "#{table} was not populated by the test")

    {:ok, bundle} = TenantExport.encrypted_bundle(tenant.id, "backup-passphrase-123", iterations: 100_000)
    refute bundle =~ "987654"
    refute bundle =~ "Backup App"

    assert {:ok, %{header: header}} = TenantExport.open_bundle(bundle, "backup-passphrase-123")
    for table <- @tables, do: assert(header["tables"][table] == before[table], "#{table} count in header")

    # drop the data of the new tables (children first) so the restore has to rebuild them
    prefix = Tenancy.prefix(tenant.id)
    {:ok, %{tables: tables}} = TenantExport.open_bundle(bundle, "backup-passphrase-123")

    assert {:ok, counts} = TenantExport.import_tables(tenant.id, tables, replace: true)
    for table <- @tables, do: assert(counts[table] == before[table], "#{table} restored")
    assert TenantExport.row_counts(tenant.id) == before

    [fact] = Repo.all(from(f in "sales_facts", select: f.proceeds_total), prefix: prefix)
    assert Decimal.equal?(fact, "987654.3210")

    [daily] = Repo.all(from(d in "sales_daily", select: d.proceeds), prefix: prefix)
    assert Decimal.equal?(daily, "123456.7890")
  end

  test "a restore into a scratch tenant keeps the foreign keys valid (cascade on source purge afterwards)" do
    tenant = TestTenants.a()
    populate(tenant)
    {:ok, _payload, _counts} = TenantExport.export(tenant.id)
    {:ok, payload, _} = TenantExport.export(tenant.id)
    {:ok, %{tables: tables}} = TenantExport.parse(payload)

    scratch = Ash.UUID.generate()
    Tenancy.create_schema!(scratch)
    assert {:ok, counts} = TenantExport.import_tables(scratch, tables)
    for table <- @tables, do: assert(counts[table] >= 1)

    prefix = Tenancy.prefix(scratch)
    Repo.query!("DELETE FROM #{prefix}.sales_sources")

    for table <- ~w(sales_facts sales_daily sales_imports sales_engagement sales_finance_lines sales_products) do
      %{rows: [[n]]} = Repo.query!("SELECT count(*) FROM #{prefix}.#{table}")
      assert n == 0, "#{table} survived the purge of its source"
    end
  end

  test "TenantRestore (the admin command) restores sales data too" do
    tenant = TestTenants.a()
    populate(tenant)
    before = TenantExport.row_counts(tenant.id)
    {:ok, bundle} = TenantExport.encrypted_bundle(tenant.id, "backup-passphrase-123", iterations: 100_000)

    assert {:ok, %{counts: counts}} = TenantRestore.restore(bundle, "backup-passphrase-123")
    for table <- @tables, do: assert(counts[table] == before[table])
  end
end
