defmodule ReviewRelay.SalesFixtures do
  @moduledoc """
  Test data helpers of the sales and ASO areas. Every function takes the tenant first and writes as the system actor
  (like `ReviewRelay.Fixtures`); read with `actor/2` + `ReviewRelay.Tenancy.opts/1` to test policies.

  Other sales areas may add their own `test/support/fixtures/sales_*.ex` files; the base objects live here.
  """

  alias ReviewRelay.{Fixtures, Tenancy}
  alias ReviewRelay.Auth.Access

  @base_date ~D[2026-01-01]

  def sys(tenant), do: Tenancy.system_opts(tenant.id)

  @doc "Distinct dates for fixtures that must not collide on a unique index."
  def day(n \\ nil), do: Date.add(@base_date, rem(n || Fixtures.unique(), 3000))

  @doc "User with the given role. `apps: [app, ...]` restricts the user to these apps (otherwise all apps)."
  def user_with_role(tenant, role, opts \\ []) do
    {apps, opts} = Keyword.pop(opts, :apps)

    user =
      Fixtures.user_fixture(
        tenant,
        Map.merge(%{role: role, access_all_apps: is_nil(apps)}, Map.new(opts))
      )

    for app <- apps || [], do: ReviewRelay.ReviewsFixtures.grant_app(tenant, user, app)
    user
  end

  @doc "Actor of a freshly created user (built like a web request builds it)."
  def actor_for(tenant, role, opts \\ []), do: Access.actor_for_user(tenant, user_with_role(tenant, role, opts))

  @doc "Gives a (non-admin) user explicit financial access (row in `sales_financial_access`)."
  def grant_financial_fixture(tenant, user, granted_by \\ nil) do
    Fixtures.create!(tenant, ReviewRelay.Sales.SalesFinancialAccess, %{user_id: user.id, granted_by: granted_by})
  end

  # ------------------------------------------------------------------------------------------------ sales

  def source_fixture(tenant, attrs \\ %{}) do
    n = Fixtures.unique()

    Fixtures.create!(
      tenant,
      ReviewRelay.Sales.SalesSource,
      Map.merge(
        %{store: "apple", name: "Source #{n}", vendor_number: String.pad_leading("#{n}", 8, "8"), status: "ok"},
        Map.new(attrs)
      )
    )
  end

  def import_fixture(tenant, source, attrs \\ %{}) do
    date = day()

    Fixtures.create!(
      tenant,
      ReviewRelay.Sales.SalesImport,
      Map.merge(
        %{
          source_id: source.id,
          kind: "sales",
          frequency: "DAILY",
          period_start: date,
          period_end: date,
          status: "complete"
        },
        Map.new(attrs)
      )
    )
  end

  @doc "A Sales/Summary fact row (a paid download: 2 units at 0.70 proceeds each, EUR). Creates an import if none is given."
  def fact_fixture(tenant, source, app, attrs \\ %{}) do
    attrs = Map.new(attrs)
    import_id = attrs[:import_id] || import_fixture(tenant, source).id

    Fixtures.create!(
      tenant,
      ReviewRelay.Sales.SalesFact,
      Map.merge(
        %{
          source_id: source.id,
          import_id: import_id,
          app_id: app && app.id,
          report_date: day(),
          sku: "SKU-#{Fixtures.unique()}",
          product_kind: "download",
          units: 2,
          developer_proceeds: Decimal.new("0.70"),
          proceeds_currency: "EUR",
          customer_price: Decimal.new("0.99"),
          customer_currency: "EUR",
          country_code: "DE",
          platform: "ios",
          proceeds_total: Decimal.new("1.40"),
          customer_total: Decimal.new("1.98"),
          row_key: "row-#{Fixtures.unique()}"
        },
        attrs
      )
    )
  end

  def daily_fixture(tenant, source, app, attrs \\ %{}) do
    Fixtures.create!(
      tenant,
      ReviewRelay.Sales.SalesDaily,
      Map.merge(
        %{
          source_id: source.id,
          app_id: app.id,
          report_date: day(),
          country_code: "DE",
          platform: "ios",
          kind: "download",
          proceeds_currency: "EUR",
          units: 3,
          gross_units: 3,
          transactions: 2,
          proceeds: Decimal.new("2.10"),
          customer_total: Decimal.new("2.97")
        },
        Map.new(attrs)
      )
    )
  end

  def engagement_fixture(tenant, source, app, attrs \\ %{}) do
    attrs = Map.new(attrs)
    import_id = attrs[:import_id] || import_fixture(tenant, source, %{kind: "analytics"}).id

    Fixtures.create!(
      tenant,
      ReviewRelay.Sales.SalesEngagement,
      Map.merge(
        %{
          source_id: source.id,
          import_id: import_id,
          app_id: app.id,
          metric_date: day(),
          measure: "impression",
          territory: "DE",
          count: 120,
          row_key: "eng-#{Fixtures.unique()}"
        },
        attrs
      )
    )
  end

  def finance_line_fixture(tenant, source, app, attrs \\ %{}) do
    attrs = Map.new(attrs)
    import_id = attrs[:import_id] || import_fixture(tenant, source, %{kind: "finance"}).id

    Fixtures.create!(
      tenant,
      ReviewRelay.Sales.SalesFinanceLine,
      Map.merge(
        %{
          source_id: source.id,
          import_id: import_id,
          app_id: app && app.id,
          fiscal_month: "2026-01",
          region_code: "ZZ",
          sku: "SKU-FIN",
          quantity: 10,
          partner_share: Decimal.new("0.70"),
          extended_partner_share: Decimal.new("7.00"),
          partner_share_currency: "EUR",
          sale_or_return: "S",
          row_key: "fin-#{Fixtures.unique()}"
        },
        attrs
      )
    )
  end

  def subscription_event_fixture(tenant, source, app, attrs \\ %{}) do
    attrs = Map.new(attrs)
    import_id = attrs[:import_id] || import_fixture(tenant, source, %{kind: "subscription_event"}).id

    Fixtures.create!(
      tenant,
      ReviewRelay.Sales.SalesSubscriptionEvent,
      Map.merge(
        %{
          source_id: source.id,
          import_id: import_id,
          app_id: app.id,
          event_date: day(),
          event: "Renew",
          quantity: 4,
          row_key: "evt-#{Fixtures.unique()}"
        },
        attrs
      )
    )
  end

  @doc "An open, non-financial insight. Pass `financial: true` (with `observed_value`) for a money insight."
  def insight_fixture(tenant, app, attrs \\ %{}) do
    n = Fixtures.unique()

    Fixtures.create!(
      tenant,
      ReviewRelay.Sales.SalesInsight,
      Map.merge(
        %{
          insight_key: "insight-#{n}",
          app_id: app && app.id,
          kind: "downloads_drop",
          metric: "downloads",
          period_start: ~D[2026-02-01],
          period_end: ~D[2026-02-07],
          observed_value: Decimal.new("80"),
          baseline_value: Decimal.new("120"),
          change_pct: Decimal.new("-33.3333"),
          sample_size: 200,
          confidence: "medium"
        },
        Map.new(attrs)
      )
    )
  end

  def alert_rule_fixture(tenant, attrs \\ %{}) do
    Fixtures.create!(
      tenant,
      ReviewRelay.Sales.SalesAlertRule,
      Map.merge(%{kind: "revenue_drop", threshold_pct: Decimal.new("20")}, Map.new(attrs))
    )
  end

  def report_fixture(tenant, app, attrs \\ %{}) do
    Fixtures.create!(
      tenant,
      ReviewRelay.Sales.SalesReport,
      Map.merge(
        %{
          kind: "weekly",
          app_id: app && app.id,
          period_start: day(),
          period_end: day(),
          body_json: ~s({"downloads":10}),
          finance_json: ~s({"proceeds":{"EUR":"7.00"}})
        },
        Map.new(attrs)
      )
    )
  end

  def product_fixture(tenant, source, app, attrs \\ %{}) do
    Fixtures.create!(
      tenant,
      ReviewRelay.Sales.SalesProduct,
      Map.merge(
        %{source_id: source.id, app_id: app && app.id, sku: "PROD-#{Fixtures.unique()}", kind: "app"},
        Map.new(attrs)
      )
    )
  end

  # --------------------------------------------------------------------------------------------------- ASO

  def listing_fixture(tenant, app, attrs \\ %{}) do
    Fixtures.create!(
      tenant,
      ReviewRelay.ASO.AsoListing,
      Map.merge(
        %{
          app_id: app.id,
          store: "apple",
          locale: "de-DE",
          name: "Meine App",
          subtitle: "Antworten leicht gemacht",
          keywords: "reviews,antworten",
          source: "manual",
          content_hash: "hash-#{Fixtures.unique()}"
        },
        Map.new(attrs)
      )
    )
  end

  def suggestion_fixture(tenant, app, attrs \\ %{}) do
    Fixtures.create!(
      tenant,
      ReviewRelay.ASO.AsoSuggestion,
      Map.merge(
        %{
          app_id: app.id,
          store: "apple",
          locale: "de-DE",
          field: "subtitle",
          kind: "rule",
          current_text: "Alt",
          suggested_text: "Neu"
        },
        Map.new(attrs)
      )
    )
  end

  def keyword_idea_fixture(tenant, app, attrs \\ %{}) do
    Fixtures.create!(
      tenant,
      ReviewRelay.ASO.AsoKeywordIdea,
      Map.merge(
        %{
          app_id: app.id,
          locale: "de-DE",
          term: "term-#{Fixtures.unique()}",
          category: "descriptive",
          mentions: 3
        },
        Map.new(attrs)
      )
    )
  end

  # ------------------------------------------------------------------------------------------------ reading

  @doc "All rows of a resource as the actor (policy-checked). Returns `{:ok, rows}` or `{:error, error}`."
  def read_as(actor, resource, query_fun \\ & &1) do
    resource |> Ash.Query.new() |> query_fun.() |> Ash.read(Tenancy.opts(actor))
  end

  @doc "True when the read returns no rows, or is refused: either way nothing leaks."
  def nothing_visible?({:ok, []}), do: true
  def nothing_visible?({:error, _}), do: true
  def nothing_visible?(_), do: false
end
