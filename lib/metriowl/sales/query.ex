defmodule MetriOwl.Sales.Query do
  @moduledoc """
  The SQL layer of the sales read model (raw, parameterised SQL through `MetriOwl.Insights.SQL`, tenant schema in the
  `search_path`). Owner: intelligence agent (3). Used by `Metrics`, `Combined`, `ReleaseImpact`, `Insights`, `Reports`,
  `Export`.

  Raw SQL bypasses the Ash policies, so **everything here goes through a `t:ctx/0`**: it is built from the actor
  (`ctx/2`), carries the accessible app ids and the financial flag, and `scope/2` intersects it with the filter's apps.
  A scope of `:none` (no accessible app) never reaches the database. Money columns are only selected for financial
  contexts; money sums are read as text and parsed to `Decimal` so no precision is lost.

  Every function returns plain maps with atom keys.
  """

  alias MetriOwl.{Actor, Repo}
  alias MetriOwl.Insights.SQL
  alias MetriOwl.Sales.{Access, Filters, Money}

  @type ctx :: %{tenant_id: String.t(), app_ids: :all | [String.t()], financial?: boolean(), today: Date.t()}
  @type q :: %{
          apps: nil | [String.t()],
          country: String.t() | nil,
          platform: String.t() | nil,
          store: String.t() | nil,
          kind: String.t() | nil,
          kinds: [String.t()] | nil
        }

  @excluded_spam ~w(spam nonsense wrong_app duplicate)

  # Column names of the queries below; `atomize/1` only turns known names into atoms (never user input).
  @columns ~w(app_id date kind currency units gross refund_units tx proceeds refund_proceeds customer_total dim sku title
    apple_identifier id name bundle_id parent_sku sales_max_date sales_rows analytics_rows analytics_max_date install_rows install_max_date
    google_package_name subscription_rows finance_rows event subscription_apple_id quantity active_standard active_intro active_promo
    billing_retry grace_period subscribers fiscal_month region_code country lines earnings sale_or_return n sum sum_sq
    negative customer_currency day app_name version platform source released_at severity status app_version created_at resolved_at
    measure count store transaction_type subscription_kind enabled demo sales_enabled subscriptions_enabled finance_enabled analytics_enabled
    sales_synced_through history_from finance_synced_through last_success_at rate_limited_until last_error_at
    capabilities_json analytics_json report_date)a
  @measures ~w(impression page_view first_time_download redownload)a
  @google_measures ~w(install_user uninstall_user install_device uninstall_device update_device active_device)a

  @doc false
  def columns, do: @columns ++ @measures ++ @google_measures

  # ------------------------------------------------------------------------------------------------ context

  @doc "Actor for internal jobs of a tenant: the system actor carrying the tenant id (all apps, financial)."
  @spec system_actor(String.t()) :: Actor.t()
  def system_actor(tenant_id), do: %{Actor.system("sales") | tenant_id: tenant_id}

  @doc "Context of an actor, or `nil` when the actor has no tenant (nothing can be read)."
  @spec ctx(Actor.t() | term(), keyword()) :: ctx() | nil
  def ctx(actor, opts \\ [])

  def ctx(%Actor{tenant_id: tenant_id} = actor, opts) do
    if valid_tenant?(tenant_id) do
      scope = Access.scope(actor)

      %{
        tenant_id: tenant_id,
        app_ids: scope.app_ids,
        financial?: scope.financial?,
        today: Keyword.get_lazy(opts, :today, &Filters.pacific_today/0)
      }
    end
  end

  def ctx(_actor, _opts), do: nil

  @doc "True for something that can be a tenant id (a schema name is derived from it)."
  @spec valid_tenant?(term()) :: boolean()
  def valid_tenant?(tenant_id), do: is_binary(tenant_id) and Regex.match?(~r/^[a-f0-9-]{16,64}$/i, tenant_id)

  @doc """
  App scope for SQL: `nil` = every app of the tenant (the actor may see all), a list = these apps, `:none` = nothing
  accessible. `filters.app_ids` is intersected with the actor's apps.
  """
  @spec scope(ctx(), map()) :: nil | [String.t()] | :none
  def scope(%{app_ids: allowed}, filters) do
    requested = Map.get(filters, :app_ids)

    result =
      case {allowed, requested} do
        {:all, nil} -> nil
        {:all, list} -> list
        {list, nil} when is_list(list) -> list
        {list, req} when is_list(list) and is_list(req) -> Enum.filter(req, &(&1 in list))
        _ -> []
      end

    if result == [], do: :none, else: result
  end

  @doc """
  The query parameters (`apps`, `country`, `platform`, `store`, the product `kind` and its row `kinds`) for the
  filters, or `:none`.
  """
  @spec params(ctx(), map()) :: q() | :none
  def params(ctx, filters) do
    case scope(ctx, filters) do
      :none ->
        :none

      apps ->
        %{
          apps: apps,
          country: filters[:country],
          platform: filters[:platform],
          store: filters[:store],
          kind: filters[:kind],
          kinds: Filters.kind_values(filters[:kind])
        }
    end
  end

  # App-level statistics (impressions, page views, Google installs) belong to the app, not to an in-app product.
  defguardp app_level_excluded(q) when is_map_key(q, :kind) and :erlang.map_get(:kind, q) in ["iap", "subscription"]

  # Subscription reports only exist for subscriptions.
  defguardp subscriptions_excluded(q) when is_map_key(q, :kind) and :erlang.map_get(:kind, q) in ["app", "iap"]

  @doc "Runs `fun` inside the tenant-scoped transaction of `Insights.SQL`."
  @spec run(ctx(), (-> result)) :: result when result: term()
  def run(%{tenant_id: tenant_id}, fun), do: SQL.run(tenant_id, fun)

  # The statement is always a string literal at the call site (never built from input); a macro keeps it that way.
  defmacrop sql(statement, params) do
    quote do
      unquote(statement) |> then(&Repo.query!(&1, unquote(params))) |> SQL.rows()
    end
  end

  # ------------------------------------------------------------------------------------------------ apps

  @doc "App references (`id`, `name`, `apple_id`, `bundle_id`, `google_package_name`) of the scope, sorted by name."
  @spec apps(ctx(), nil | [String.t()]) :: [map()]
  def apps(_ctx, apps) do
    "SELECT id, name, apple_id, bundle_id, google_package_name FROM apps WHERE ($1::text[] IS NULL OR id = ANY($1)) ORDER BY lower(name), id"
    |> sql([apps])
    |> Enum.map(&atomize/1)
  end

  @platform_order ~w(ios macos tvos visionos android)

  @doc """
  The platforms each app is known on (`%{app_id => ["ios", "macos", …]}`, in the order iOS, macOS, tvOS, visionOS,
  Android): every platform with imported sales rows plus the platforms of its releases (`release_notes.platform`:
  `IOS`, `MAC_OS`, `TV_OS`, `VISION_OS`; Google Play releases are Android). `"other"` is never listed. Not limited to
  the filter range: a platform describes the app, not the period.
  """
  @spec app_platforms(ctx(), nil | [String.t()]) :: %{String.t() => [String.t()]}
  def app_platforms(_ctx, apps) do
    """
    SELECT app_id, platform FROM (
      SELECT DISTINCT app_id, platform FROM sales_daily WHERE ($1::text[] IS NULL OR app_id = ANY($1))
      UNION
      SELECT DISTINCT app_id,
             CASE WHEN source = 'google_play' THEN 'android'
                  WHEN upper(platform) = 'IOS' THEN 'ios'
                  WHEN upper(platform) = 'MAC_OS' THEN 'macos'
                  WHEN upper(platform) = 'TV_OS' THEN 'tvos'
                  WHEN upper(platform) = 'VISION_OS' THEN 'visionos'
                  ELSE 'other' END AS platform
      FROM release_notes WHERE ($1::text[] IS NULL OR app_id = ANY($1))
    ) p
    WHERE app_id IS NOT NULL AND platform IS NOT NULL
    """
    |> sql([apps])
    |> Enum.group_by(& &1["app_id"], & &1["platform"])
    |> Map.new(fn {app_id, platforms} -> {app_id, Enum.filter(@platform_order, &(&1 in platforms))} end)
  end

  # ------------------------------------------------------------------------------------------------ sales

  @doc """
  Daily sales rows grouped by app, day, kind and currency. Money fields are `nil` unless the context is financial.
  """
  @spec sales_rows(ctx(), q(), Date.t(), Date.t()) :: [map()]
  def sales_rows(ctx, q, from, to) do
    """
    SELECT app_id, report_date AS date, kind, proceeds_currency AS currency,
           CASE WHEN platform = 'android' THEN 'google_play' ELSE 'apple' END AS store,
           COALESCE(NULLIF(customer_currency, ''), proceeds_currency) AS customer_currency,
           SUM(units)::bigint AS units, SUM(gross_units)::bigint AS gross, SUM(refund_units)::bigint AS refund_units,
           SUM(transactions)::bigint AS tx,
           CASE WHEN $6::boolean THEN SUM(proceeds)::text END AS proceeds,
           CASE WHEN $6::boolean THEN SUM(refund_proceeds)::text END AS refund_proceeds,
           CASE WHEN $6::boolean THEN SUM(customer_total)::text END AS customer_total
    FROM sales_daily
    WHERE report_date BETWEEN $1::date AND $2::date
      AND ($3::text[] IS NULL OR app_id = ANY($3))
      AND ($4::text IS NULL OR country_code = $4)
      AND ($5::text IS NULL OR platform = $5)
      AND ($7::text IS NULL OR CASE WHEN platform = 'android' THEN 'google_play' ELSE 'apple' END = $7)
      AND ($8::text[] IS NULL OR kind = ANY($8))
    GROUP BY app_id, report_date, kind, proceeds_currency, CASE WHEN platform = 'android' THEN 'google_play' ELSE 'apple' END, COALESCE(NULLIF(customer_currency, ''), proceeds_currency)
    """
    |> sql([from, to, q.apps, q.country, q.platform, ctx.financial?, q.store, Map.get(q, :kinds)])
    |> Enum.map(&money_row/1)
  end

  @doc "Daily sales rows grouped by country (`:country`) or platform (`:platform`) instead of by day."
  @spec dimension_rows(ctx(), q(), Date.t(), Date.t(), :country | :platform) :: [map()]
  def dimension_rows(ctx, q, from, to, :country) do
    """
    SELECT country_code AS dim, kind, proceeds_currency AS currency, CASE WHEN platform = 'android' THEN 'google_play' ELSE 'apple' END AS store,
           COALESCE(NULLIF(customer_currency, ''), proceeds_currency) AS customer_currency,
           SUM(units)::bigint AS units, SUM(gross_units)::bigint AS gross, SUM(refund_units)::bigint AS refund_units,
           SUM(transactions)::bigint AS tx,
           CASE WHEN $6::boolean THEN SUM(proceeds)::text END AS proceeds,
           CASE WHEN $6::boolean THEN SUM(refund_proceeds)::text END AS refund_proceeds,
           CASE WHEN $6::boolean THEN SUM(customer_total)::text END AS customer_total
    FROM sales_daily
    WHERE report_date BETWEEN $1::date AND $2::date
      AND ($3::text[] IS NULL OR app_id = ANY($3))
      AND ($4::text IS NULL OR country_code = $4)
      AND ($5::text IS NULL OR platform = $5)
      AND ($7::text IS NULL OR CASE WHEN platform = 'android' THEN 'google_play' ELSE 'apple' END = $7)
      AND ($8::text[] IS NULL OR kind = ANY($8))
    GROUP BY country_code, kind, proceeds_currency, CASE WHEN platform = 'android' THEN 'google_play' ELSE 'apple' END, COALESCE(NULLIF(customer_currency, ''), proceeds_currency)
    """
    |> sql([from, to, q.apps, q.country, q.platform, ctx.financial?, q.store, Map.get(q, :kinds)])
    |> Enum.map(&money_row/1)
  end

  def dimension_rows(ctx, q, from, to, :platform) do
    """
    SELECT platform AS dim, kind, proceeds_currency AS currency, CASE WHEN platform = 'android' THEN 'google_play' ELSE 'apple' END AS store,
           COALESCE(NULLIF(customer_currency, ''), proceeds_currency) AS customer_currency,
           SUM(units)::bigint AS units, SUM(gross_units)::bigint AS gross, SUM(refund_units)::bigint AS refund_units,
           SUM(transactions)::bigint AS tx,
           CASE WHEN $6::boolean THEN SUM(proceeds)::text END AS proceeds,
           CASE WHEN $6::boolean THEN SUM(refund_proceeds)::text END AS refund_proceeds,
           CASE WHEN $6::boolean THEN SUM(customer_total)::text END AS customer_total
    FROM sales_daily
    WHERE report_date BETWEEN $1::date AND $2::date
      AND ($3::text[] IS NULL OR app_id = ANY($3))
      AND ($4::text IS NULL OR country_code = $4)
      AND ($5::text IS NULL OR platform = $5)
      AND ($7::text IS NULL OR CASE WHEN platform = 'android' THEN 'google_play' ELSE 'apple' END = $7)
      AND ($8::text[] IS NULL OR kind = ANY($8))
    GROUP BY platform, kind, proceeds_currency, COALESCE(NULLIF(customer_currency, ''), proceeds_currency)
    """
    |> sql([from, to, q.apps, q.country, q.platform, ctx.financial?, q.store, Map.get(q, :kinds)])
    |> Enum.map(&money_row/1)
  end

  @doc "The raw `sales_daily` rows (one per day, app, country, platform, kind, currency) for exports, sorted."
  @spec detail_rows(ctx(), q(), Date.t(), Date.t()) :: [map()]
  def detail_rows(ctx, q, from, to) do
    """
    SELECT report_date AS date, app_id, country_code AS country, platform, kind, proceeds_currency AS currency,
           CASE WHEN platform = 'android' THEN 'google_play' ELSE 'apple' END AS store,
           COALESCE(NULLIF(customer_currency, ''), proceeds_currency) AS customer_currency,
           units::bigint AS units, gross_units::bigint AS gross, refund_units::bigint AS refund_units,
           transactions::bigint AS tx,
           CASE WHEN $6::boolean THEN proceeds::text END AS proceeds,
           CASE WHEN $6::boolean THEN refund_proceeds::text END AS refund_proceeds,
           CASE WHEN $6::boolean THEN customer_total::text END AS customer_total
    FROM sales_daily
    WHERE report_date BETWEEN $1::date AND $2::date
      AND ($3::text[] IS NULL OR app_id = ANY($3))
      AND ($4::text IS NULL OR country_code = $4)
      AND ($5::text IS NULL OR platform = $5)
      AND ($7::text IS NULL OR CASE WHEN platform = 'android' THEN 'google_play' ELSE 'apple' END = $7)
      AND ($8::text[] IS NULL OR kind = ANY($8))
    ORDER BY report_date, app_id, country_code, platform, kind, proceeds_currency, customer_currency
    """
    |> sql([from, to, q.apps, q.country, q.platform, ctx.financial?, q.store, Map.get(q, :kinds)])
    |> Enum.map(&money_row/1)
  end

  @doc """
  Fact rows grouped by SKU, kind and currency (for the product breakdown). `proceeds` is `proceeds_total`, so a
  negative part (refunds) is split off into `refund_proceeds`.
  """
  @spec product_rows(ctx(), q(), Date.t(), Date.t()) :: [map()]
  def product_rows(ctx, q, from, to) do
    """
    SELECT sku, MAX(title) AS title, MAX(apple_identifier) AS apple_identifier, app_id, product_kind AS kind,
           CASE WHEN platform = 'android' THEN 'google_play' ELSE 'apple' END AS store,
           COALESCE(proceeds_currency, '') AS currency,
           CASE WHEN platform = 'android' OR proceeds_currency IS NOT NULL THEN COALESCE(customer_currency, proceeds_currency, '') ELSE '' END AS customer_currency,
           SUM(units)::bigint AS units,
           SUM(CASE WHEN units > 0 THEN units ELSE 0 END)::bigint AS gross,
           SUM(CASE WHEN units < 0 THEN -units ELSE 0 END)::bigint AS refund_units,
           COUNT(*)::bigint AS tx,
           CASE WHEN $6::boolean THEN SUM(proceeds_total)::text END AS proceeds,
           CASE WHEN $6::boolean THEN SUM(CASE WHEN proceeds_total < 0 THEN -proceeds_total ELSE 0 END)::text END AS refund_proceeds,
           CASE WHEN $6::boolean THEN SUM(customer_total)::text END AS customer_total
    FROM sales_facts
    WHERE report_date BETWEEN $1::date AND $2::date AND app_id IS NOT NULL
      AND ($3::text[] IS NULL OR app_id = ANY($3))
      AND ($4::text IS NULL OR country_code = $4)
      AND ($5::text IS NULL OR platform = $5)
      AND ($7::text IS NULL OR CASE WHEN platform = 'android' THEN 'google_play' ELSE 'apple' END = $7)
      AND ($8::text[] IS NULL OR product_kind = ANY($8))
    GROUP BY sku, app_id, product_kind, CASE WHEN platform = 'android' THEN 'google_play' ELSE 'apple' END, COALESCE(proceeds_currency, ''),
             CASE WHEN platform = 'android' OR proceeds_currency IS NOT NULL THEN COALESCE(customer_currency, proceeds_currency, '') ELSE '' END
    """
    |> sql([from, to, q.apps, q.country, q.platform, ctx.financial?, q.store, Map.get(q, :kinds)])
    |> Enum.map(&money_row/1)
  end

  @doc "Products known from the reports (`sales_products`) by SKU: `kind`, `parent_sku`, `title`, `apple_identifier`."
  @spec products(ctx()) :: %{String.t() => map()}
  def products(_ctx) do
    "SELECT sku, kind, parent_sku, title, apple_identifier, app_id FROM sales_products"
    |> sql([])
    |> Map.new(fn row -> {row["sku"], atomize(row)} end)
  end

  @doc "Days (any app) with sales rows in the range, per store; they count as imported days."
  @spec sales_row_days(ctx(), Date.t(), Date.t()) :: %{String.t() => MapSet.t(Date.t())}
  def sales_row_days(_ctx, from, to) do
    """
    SELECT DISTINCT CASE WHEN platform = 'android' THEN 'google_play' ELSE 'apple' END AS store, report_date
    FROM sales_daily WHERE report_date BETWEEN $1::date AND $2::date
    """
    |> sql([from, to])
    |> Enum.group_by(& &1["store"], & &1["report_date"])
    |> Map.new(fn {store, days} -> {store, MapSet.new(days)} end)
  end

  @doc "Days with a complete or 'not available' (no sales that day) sales import."
  @spec import_days(ctx(), Date.t(), Date.t()) :: MapSet.t(Date.t())
  def import_days(_ctx, from, to) do
    """
    SELECT DISTINCT period_start FROM sales_imports
    WHERE kind = 'sales' AND frequency = 'DAILY' AND status IN ('complete', 'not_available')
      AND period_start BETWEEN $1::date AND $2::date
    """
    |> sql([from, to])
    |> MapSet.new(& &1["period_start"])
  end

  @doc "First days of the months with a complete Google Play sales-file import (`google_sales`) that touch `from..to`."
  @spec google_sales_months(ctx(), Date.t(), Date.t()) :: [Date.t()]
  def google_sales_months(_ctx, from, to) do
    """
    SELECT DISTINCT period_start FROM sales_imports
    WHERE kind = 'google_sales' AND status = 'complete'
      AND period_start >= date_trunc('month', $1::date)::date AND period_start <= $2::date
    ORDER BY period_start
    """
    |> sql([from, to])
    |> Enum.map(& &1["period_start"])
  end

  @doc "All sources with the fields needed for availability (no credentials, no error texts)."
  @spec sources(ctx()) :: [map()]
  def sources(_ctx) do
    """
    SELECT id, COALESCE(store, 'apple') AS store, status, enabled, demo, sales_enabled, subscriptions_enabled, finance_enabled, analytics_enabled,
           sales_synced_through, history_from, finance_synced_through, last_success_at, rate_limited_until,
           last_error_at, capabilities_json, analytics_json
    FROM sales_sources ORDER BY created_at
    """
    |> sql([])
    |> Enum.map(fn row ->
      row
      |> atomize()
      |> Map.update(:last_success_at, nil, &to_utc/1)
      |> Map.update(:rate_limited_until, nil, &to_utc/1)
      |> Map.update(:last_error_at, nil, &to_utc/1)
    end)
  end

  # ------------------------------------------------------------------------------------------------ engagement

  @doc """
  Apple analytics counts per app, day and measure (`impression`, `page_view`, `first_time_download`, `redownload`);
  every row carries `store: "apple"`. Analytics rows have no platform: with a platform filter nothing is returned
  (never a wrong attribution); the Google Play store filter returns nothing either.
  """
  @spec engagement_rows(ctx(), q(), Date.t(), Date.t()) :: [map()]
  def engagement_rows(_ctx, q, _from, _to) when app_level_excluded(q), do: []
  def engagement_rows(_ctx, %{platform: platform}, _from, _to) when is_binary(platform), do: []
  def engagement_rows(_ctx, %{store: "google_play"}, _from, _to), do: []

  def engagement_rows(_ctx, q, from, to) do
    """
    SELECT app_id, metric_date AS date, measure, SUM(count)::bigint AS count
    FROM sales_engagement
    WHERE metric_date BETWEEN $1::date AND $2::date AND app_id IS NOT NULL
      AND ($3::text[] IS NULL OR app_id = ANY($3))
      AND ($4::text IS NULL OR territory = $4)
      AND measure IN ('impression', 'page_view', 'first_time_download', 'redownload')
    GROUP BY app_id, metric_date, measure
    """
    |> sql([from, to, q.apps, q.country])
    |> Enum.map(fn row ->
      row |> atomize() |> Map.update!(:measure, &String.to_existing_atom/1) |> Map.put(:store, "apple")
    end)
  end

  @doc """
  Google Play install statistics per app, day and measure (`install_user`, `uninstall_user`, `install_device`,
  `uninstall_device`, `update_device`; every row carries `store: "google_play"`).

  `overview` rows (all countries) and `country` rows (per territory) describe **the same installs at two
  granularities**, so only one of them is ever read: `overview` without a country filter, `country` rows of the
  chosen territory with one. The `active_device` snapshot is not additive and has its own query
  (`google_active_devices/4`). Nothing is returned for the App Store filter or a platform other than `android`.
  """
  @spec google_engagement_rows(ctx(), q(), Date.t(), Date.t()) :: [map()]
  def google_engagement_rows(_ctx, q, _from, _to) when app_level_excluded(q), do: []
  def google_engagement_rows(_ctx, %{store: "apple"}, _from, _to), do: []
  def google_engagement_rows(_ctx, %{platform: platform}, _from, _to) when platform not in [nil, "android"], do: []

  def google_engagement_rows(_ctx, q, from, to) do
    """
    SELECT app_id, metric_date AS date, measure, SUM(count)::bigint AS count
    FROM sales_engagement
    WHERE metric_date BETWEEN $1::date AND $2::date AND app_id IS NOT NULL
      AND ($3::text[] IS NULL OR app_id = ANY($3))
      AND measure IN ('install_user', 'uninstall_user', 'install_device', 'uninstall_device', 'update_device')
      AND (($4::text IS NULL AND source_type = 'overview') OR ($4::text IS NOT NULL AND source_type = 'country' AND territory = $4))
    GROUP BY app_id, metric_date, measure
    """
    |> sql([from, to, q.apps, q.country])
    |> Enum.map(fn row ->
      row |> atomize() |> Map.update!(:measure, &String.to_existing_atom/1) |> Map.put(:store, "google_play")
    end)
  end

  @doc """
  The latest `active_device` snapshot (overview rows) of each app in the range: `%{app_id, date, count}`. A snapshot
  is a state of one day and not additive over days; callers may add the values of different apps of the same day only.
  """
  @spec google_active_devices(ctx(), q(), Date.t(), Date.t()) :: [map()]
  def google_active_devices(_ctx, q, _from, _to) when app_level_excluded(q), do: []
  def google_active_devices(_ctx, %{store: "apple"}, _from, _to), do: []
  def google_active_devices(_ctx, %{platform: platform}, _from, _to) when platform not in [nil, "android"], do: []

  def google_active_devices(_ctx, q, from, to) do
    """
    SELECT DISTINCT ON (app_id) app_id, metric_date AS date, SUM(count) OVER (PARTITION BY app_id, metric_date)::bigint AS count
    FROM sales_engagement
    WHERE metric_date BETWEEN $1::date AND $2::date AND app_id IS NOT NULL
      AND ($3::text[] IS NULL OR app_id = ANY($3))
      AND measure = 'active_device' AND source_type = 'overview'
    ORDER BY app_id, metric_date DESC
    """
    |> sql([from, to, q.apps])
    |> Enum.map(&atomize/1)
  end

  @doc "Apple analytics counts per territory and measure."
  @spec engagement_by_country(ctx(), q(), Date.t(), Date.t()) :: [map()]
  def engagement_by_country(_ctx, q, _from, _to) when app_level_excluded(q), do: []
  def engagement_by_country(_ctx, %{platform: platform}, _from, _to) when is_binary(platform), do: []
  def engagement_by_country(_ctx, %{store: "google_play"}, _from, _to), do: []

  def engagement_by_country(_ctx, q, from, to) do
    """
    SELECT COALESCE(territory, '') AS country, measure, SUM(count)::bigint AS count
    FROM sales_engagement
    WHERE metric_date BETWEEN $1::date AND $2::date AND app_id IS NOT NULL
      AND ($3::text[] IS NULL OR app_id = ANY($3))
      AND ($4::text IS NULL OR territory = $4)
      AND measure IN ('impression', 'page_view', 'first_time_download', 'redownload')
    GROUP BY COALESCE(territory, ''), measure
    """
    |> sql([from, to, q.apps, q.country])
    |> Enum.map(fn row -> row |> atomize() |> Map.update!(:measure, &String.to_existing_atom/1) end)
  end

  @doc """
  Google Play install statistics per territory (the `country` rows only; they are the per-territory view of the
  `overview` totals) and measure, without the `active_device` snapshot.
  """
  @spec google_engagement_by_country(ctx(), q(), Date.t(), Date.t()) :: [map()]
  def google_engagement_by_country(_ctx, q, _from, _to) when app_level_excluded(q), do: []
  def google_engagement_by_country(_ctx, %{store: "apple"}, _from, _to), do: []

  def google_engagement_by_country(_ctx, %{platform: platform}, _from, _to) when platform not in [nil, "android"],
    do: []

  def google_engagement_by_country(_ctx, q, from, to) do
    """
    SELECT COALESCE(territory, '') AS country, measure, SUM(count)::bigint AS count
    FROM sales_engagement
    WHERE metric_date BETWEEN $1::date AND $2::date AND app_id IS NOT NULL
      AND ($3::text[] IS NULL OR app_id = ANY($3))
      AND ($4::text IS NULL OR territory = $4)
      AND source_type = 'country'
      AND measure IN ('install_user', 'uninstall_user', 'install_device', 'uninstall_device', 'update_device')
    GROUP BY COALESCE(territory, ''), measure
    """
    |> sql([from, to, q.apps, q.country])
    |> Enum.map(fn row -> row |> atomize() |> Map.update!(:measure, &String.to_existing_atom/1) end)
  end

  # ------------------------------------------------------------------------------------------------ subscriptions

  @doc """
  Subscription event quantities per day and event name. The subscription reports are Apple's: the Google Play store
  filter and the platform `android` return nothing (never an App Store figure under a Google Play filter).
  """
  @spec subscription_events(ctx(), q(), Date.t(), Date.t()) :: [map()]
  def subscription_events(_ctx, q, _from, _to) when subscriptions_excluded(q), do: []
  def subscription_events(_ctx, %{store: "google_play"}, _from, _to), do: []
  def subscription_events(_ctx, %{platform: "android"}, _from, _to), do: []

  def subscription_events(_ctx, q, from, to) do
    """
    SELECT event_date AS date, event, COALESCE(subscription_apple_id, '') AS subscription_apple_id,
           MAX(subscription_name) AS name, SUM(quantity)::bigint AS quantity
    FROM sales_subscription_events
    WHERE event_date BETWEEN $1::date AND $2::date AND app_id IS NOT NULL
      AND ($3::text[] IS NULL OR app_id = ANY($3))
      AND ($4::text IS NULL OR country_code = $4)
    GROUP BY event_date, event, COALESCE(subscription_apple_id, '')
    """
    |> sql([from, to, q.apps, q.country])
    |> Enum.map(&atomize/1)
  end

  @doc "Subscription state counts per day (summed over subscriptions and countries); Apple only like the events."
  @spec subscription_states(ctx(), q(), Date.t(), Date.t()) :: [map()]
  def subscription_states(_ctx, q, _from, _to) when subscriptions_excluded(q), do: []
  def subscription_states(_ctx, %{store: "google_play"}, _from, _to), do: []
  def subscription_states(_ctx, %{platform: "android"}, _from, _to), do: []

  def subscription_states(_ctx, q, from, to) do
    """
    SELECT report_date AS date, SUM(active_standard)::bigint AS active_standard, SUM(active_intro)::bigint AS active_intro,
           SUM(active_promo)::bigint AS active_promo, SUM(billing_retry)::bigint AS billing_retry,
           SUM(grace_period)::bigint AS grace_period, SUM(subscribers)::bigint AS subscribers
    FROM sales_subscription_states
    WHERE report_date BETWEEN $1::date AND $2::date AND app_id IS NOT NULL
      AND ($3::text[] IS NULL OR app_id = ANY($3))
      AND ($4::text IS NULL OR country_code = $4)
    GROUP BY report_date
    """
    |> sql([from, to, q.apps, q.country])
    |> Enum.map(&atomize/1)
  end

  # ------------------------------------------------------------------------------------------------ finance

  @doc """
  Finance lines grouped for the payout view; lines without an app stay apart per product (`product` = SKU, otherwise
  `nil`). Callers must have checked financial access and `app_ids == :all`.
  """
  @spec finance_rows(ctx(), nil | [String.t()], String.t(), String.t()) :: [map()]
  def finance_rows(_ctx, apps, from_month, to_month) do
    """
    SELECT fiscal_month, region_code, COALESCE(partner_share_currency, '') AS currency, app_id,
           CASE WHEN app_id IS NULL THEN sku END AS product, MAX(title) AS title, COALESCE(country_of_sale, '') AS country, COALESCE(sale_or_return, '') AS sale_or_return,
           COUNT(*)::bigint AS lines, COALESCE(SUM(quantity), 0)::bigint AS quantity,
           COALESCE(SUM(extended_partner_share), 0)::text AS earnings
    FROM sales_finance_lines
    WHERE store = 'apple' AND fiscal_month BETWEEN $1 AND $2 AND ($3::text[] IS NULL OR app_id = ANY($3))
    GROUP BY fiscal_month, region_code, COALESCE(partner_share_currency, ''), app_id,
             CASE WHEN app_id IS NULL THEN sku END, COALESCE(country_of_sale, ''), COALESCE(sale_or_return, '')
    """
    |> sql([from_month, to_month, apps])
    |> Enum.map(fn row -> row |> atomize() |> Map.update!(:earnings, &Money.to_decimal/1) end)
  end

  @doc """
  Google Play earnings lines grouped by calendar month, merchant currency, transaction type and app. Callers must have
  checked financial access and `app_ids == :all`. `earnings` is the sum of the amounts **with the sign of the report**;
  nothing is netted (the sign convention of fee and tax lines is not verified).
  """
  @spec google_finance_rows(ctx(), nil | [String.t()], String.t(), String.t()) :: [map()]
  def google_finance_rows(_ctx, apps, from_month, to_month) do
    """
    SELECT fiscal_month, COALESCE(partner_share_currency, '') AS currency, COALESCE(transaction_type, '') AS transaction_type,
           app_id, MAX(title) AS title, COUNT(*)::bigint AS lines, COALESCE(SUM(quantity), 0)::bigint AS quantity,
           COALESCE(SUM(extended_partner_share), 0)::text AS earnings
    FROM sales_finance_lines
    WHERE store = 'google_play' AND fiscal_month BETWEEN $1 AND $2 AND ($3::text[] IS NULL OR app_id = ANY($3))
    GROUP BY fiscal_month, COALESCE(partner_share_currency, ''), COALESCE(transaction_type, ''), app_id
    """
    |> sql([from_month, to_month, apps])
    |> Enum.map(fn row -> row |> atomize() |> Map.update!(:earnings, &Money.to_decimal/1) end)
  end

  @doc """
  Google Play earnings lines of the days `from..to` (the transaction date) by merchant currency and transaction type,
  for the store comparison. Callers must have checked financial access and `app_ids == :all`.
  """
  @spec google_finance_by_type(ctx(), nil | [String.t()], Date.t(), Date.t()) :: [map()]
  def google_finance_by_type(_ctx, apps, from, to) do
    """
    SELECT COALESCE(partner_share_currency, '') AS currency, COALESCE(transaction_type, '') AS transaction_type,
           COUNT(*)::bigint AS lines, COALESCE(SUM(extended_partner_share), 0)::text AS earnings
    FROM sales_finance_lines
    WHERE store = 'google_play' AND start_date BETWEEN $1::date AND $2::date AND ($3::text[] IS NULL OR app_id = ANY($3))
    GROUP BY COALESCE(partner_share_currency, ''), COALESCE(transaction_type, '')
    """
    |> sql([from, to, apps])
    |> Enum.map(fn row -> row |> atomize() |> Map.update!(:earnings, &Money.to_decimal/1) end)
  end

  @doc """
  Subscription fact units per store and subscription kind (`new`, `renew` or `""` for unknown): units (net) and rows.
  Subscriptions of both stores come from the facts, which carry the Apple `Subscription` column and the Google order
  number suffix.
  """
  @spec subscription_split(ctx(), q(), Date.t(), Date.t()) :: [map()]
  def subscription_split(_ctx, q, _from, _to) when subscriptions_excluded(q), do: []

  def subscription_split(_ctx, q, from, to) do
    """
    SELECT CASE WHEN platform = 'android' THEN 'google_play' ELSE 'apple' END AS store, COALESCE(subscription, '') AS subscription_kind,
           SUM(units)::bigint AS units, COUNT(*)::bigint AS tx
    FROM sales_facts
    WHERE report_date BETWEEN $1::date AND $2::date AND app_id IS NOT NULL AND product_kind = 'subscription'
      AND ($3::text[] IS NULL OR app_id = ANY($3))
      AND ($4::text IS NULL OR country_code = $4)
      AND ($5::text IS NULL OR platform = $5)
      AND ($6::text IS NULL OR CASE WHEN platform = 'android' THEN 'google_play' ELSE 'apple' END = $6)
    GROUP BY 1, 2
    """
    |> sql([from, to, q.apps, q.country, q.platform, q.store])
    |> Enum.map(&atomize/1)
  end

  # ------------------------------------------------------------------------------------------------ counts for availability

  @doc """
  Row counts and date bounds used for availability: sales rows of the scope in the range, any analytics (Apple
  measures), install statistics (Google measures), subscription and finance rows of the scope in the range. The store
  filter of `q` restricts the sales rows, the analytics families and the finance lines to that store.
  """
  @spec presence(ctx(), q(), Date.t(), Date.t()) :: map()
  def presence(ctx, q, from, to) do
    row =
      """
      SELECT
        (SELECT COUNT(*) FROM sales_daily WHERE report_date BETWEEN $1::date AND $2::date
           AND ($3::text[] IS NULL OR app_id = ANY($3)) AND ($4::text IS NULL OR country_code = $4)
           AND ($5::text IS NULL OR platform = $5)
           AND ($7::text IS NULL OR CASE WHEN platform = 'android' THEN 'google_play' ELSE 'apple' END = $7))::bigint AS sales_rows,
        (SELECT MAX(report_date) FROM sales_daily WHERE report_date <= $2::date
           AND ($3::text[] IS NULL OR app_id = ANY($3))
           AND ($7::text IS NULL OR CASE WHEN platform = 'android' THEN 'google_play' ELSE 'apple' END = $7)) AS sales_max_date,
        (SELECT COUNT(*) FROM sales_engagement WHERE metric_date BETWEEN $1::date AND $2::date AND app_id IS NOT NULL
           AND ($3::text[] IS NULL OR app_id = ANY($3)) AND $7::text IS DISTINCT FROM 'google_play'
           AND measure IN ('impression', 'page_view', 'first_time_download', 'redownload'))::bigint AS analytics_rows,
        (SELECT MAX(metric_date) FROM sales_engagement WHERE metric_date <= $2::date AND app_id IS NOT NULL
           AND ($3::text[] IS NULL OR app_id = ANY($3)) AND $7::text IS DISTINCT FROM 'google_play'
           AND measure IN ('impression', 'page_view', 'first_time_download', 'redownload')) AS analytics_max_date,
        (SELECT COUNT(*) FROM sales_engagement WHERE metric_date BETWEEN $1::date AND $2::date AND app_id IS NOT NULL
           AND ($3::text[] IS NULL OR app_id = ANY($3)) AND $7::text IS DISTINCT FROM 'apple'
           AND source_type = 'overview'
           AND measure IN ('install_user', 'uninstall_user', 'install_device', 'uninstall_device', 'update_device'))::bigint AS install_rows,
        (SELECT MAX(metric_date) FROM sales_engagement WHERE metric_date <= $2::date AND app_id IS NOT NULL
           AND ($3::text[] IS NULL OR app_id = ANY($3)) AND $7::text IS DISTINCT FROM 'apple'
           AND source_type = 'overview'
           AND measure IN ('install_user', 'uninstall_user', 'install_device', 'uninstall_device', 'update_device')) AS install_max_date,
        (SELECT COUNT(*) FROM sales_subscription_events WHERE event_date BETWEEN $1::date AND $2::date AND app_id IS NOT NULL
           AND ($3::text[] IS NULL OR app_id = ANY($3)) AND $7::text IS DISTINCT FROM 'google_play'
           AND $5::text IS DISTINCT FROM 'android')::bigint
        + (SELECT COUNT(*) FROM sales_subscription_states WHERE report_date BETWEEN $1::date AND $2::date AND app_id IS NOT NULL
           AND ($3::text[] IS NULL OR app_id = ANY($3)) AND $7::text IS DISTINCT FROM 'google_play'
           AND $5::text IS DISTINCT FROM 'android')::bigint AS subscription_rows,
        (SELECT COUNT(*) FROM sales_finance_lines WHERE $6::boolean AND ($3::text[] IS NULL OR app_id = ANY($3))
           AND ($7::text IS NULL OR store = $7))::bigint AS finance_rows
      """
      |> sql([from, to, q.apps, q.country, q.platform, ctx.financial?, q.store])
      |> List.first()

    atomize(row)
  end

  # ------------------------------------------------------------------------------------------------ reviews, releases

  @doc """
  Reviews per app and Pacific day: `n`, `sum` and `sum_sq` of the ratings (so averages and variances can be pooled)
  and `negative` (1 and 2 stars). Spam, nonsense, wrong-app and duplicate reviews are excluded. `source` restricts
  to a store (`"app_store"`, `"google_play"`).
  """
  @spec review_rows(ctx(), [String.t()] | nil, Date.t(), Date.t(), String.t() | nil) :: [map()]
  def review_rows(_ctx, apps, from, to, source) do
    """
    SELECT app_id, day, source, COUNT(*)::bigint AS n, SUM(rating)::bigint AS sum, SUM(rating * rating)::bigint AS sum_sq,
           SUM(CASE WHEN rating <= 2 THEN 1 ELSE 0 END)::bigint AS negative
    FROM (
      SELECT app_id, rating, source,
             ((COALESCE(apple_created_at, created_at) AT TIME ZONE 'UTC') AT TIME ZONE 'America/Los_Angeles')::date AS day
      FROM reviews
      WHERE ($1::text[] IS NULL OR app_id = ANY($1))
        AND ($5::text IS NULL OR source = $5)
        AND spam_state <> ALL($4::text[])
        AND COALESCE(apple_created_at, created_at) >= ($2::date - 1)
        AND COALESCE(apple_created_at, created_at) < ($3::date + 2)
    ) r
    WHERE day BETWEEN $2::date AND $3::date
    GROUP BY app_id, day, source
    """
    |> sql([apps, from, to, @excluded_spam, source])
    |> Enum.map(&atomize/1)
  end

  @doc """
  Number of reviews of the apps up to (and including) the day, optionally of one review `source`
  (`"app_store"`/`"google_play"`); `0` means no review data exists yet.
  """
  @spec reviews_until(ctx(), [String.t()] | nil, Date.t(), String.t() | nil) :: non_neg_integer()
  def reviews_until(_ctx, apps, to, source \\ nil) do
    """
    SELECT COUNT(*)::bigint AS n FROM reviews
    WHERE ($1::text[] IS NULL OR app_id = ANY($1)) AND COALESCE(apple_created_at, created_at) < ($2::date + 2)
      AND ($3::text IS NULL OR source = $3)
    """
    |> sql([apps, to, source])
    |> List.first()
    |> Map.fetch!("n")
  end

  @doc "Release markers (one per app, version, platform and store) with their first known release time."
  @spec releases(ctx(), [String.t()] | nil, Date.t(), Date.t()) :: [map()]
  def releases(_ctx, apps, from, to) do
    """
    SELECT r.app_id, a.name AS app_name, r.version, r.platform, r.source, MIN(r.released_at) AS released_at
    FROM release_notes r JOIN apps a ON a.id = r.app_id
    WHERE r.released_at IS NOT NULL AND ($1::text[] IS NULL OR r.app_id = ANY($1))
      AND r.released_at >= ($2::date - 1) AND r.released_at < ($3::date + 2)
    GROUP BY r.app_id, a.name, r.version, r.platform, r.source
    ORDER BY MIN(r.released_at) DESC, r.version
    """
    |> sql([apps, from, to])
    |> Enum.map(fn row -> row |> atomize() |> Map.update!(:released_at, &to_utc/1) end)
    |> Enum.filter(fn row ->
      day = Filters.pacific_date(row.released_at)
      Date.compare(day, from) != :lt and Date.compare(day, to) != :gt
    end)
  end

  @doc "Incidents created in the range (markers only: title, severity, status, version)."
  @spec incidents(ctx(), [String.t()] | nil, Date.t(), Date.t()) :: [map()]
  def incidents(_ctx, apps, from, to) do
    """
    SELECT i.id, i.app_id, a.name AS app_name, i.title, i.severity, i.status, i.app_version, i.created_at, i.resolved_at
    FROM incidents i JOIN apps a ON a.id = i.app_id
    WHERE ($1::text[] IS NULL OR i.app_id = ANY($1))
      AND i.created_at >= ($2::date - 1) AND i.created_at < ($3::date + 2)
    ORDER BY i.created_at DESC
    """
    |> sql([apps, from, to])
    |> Enum.map(fn row ->
      row |> atomize() |> Map.update!(:created_at, &to_utc/1) |> Map.update!(:resolved_at, &to_utc/1)
    end)
    |> Enum.filter(fn row ->
      day = Filters.pacific_date(row.created_at)
      Date.compare(day, from) != :lt and Date.compare(day, to) != :gt
    end)
  end

  # ------------------------------------------------------------------------------------------------ helpers

  @doc "Converts a naive UTC timestamp to a `DateTime` (`nil` stays `nil`)."
  @spec to_utc(NaiveDateTime.t() | DateTime.t() | nil) :: DateTime.t() | nil
  def to_utc(nil), do: nil
  def to_utc(%NaiveDateTime{} = naive), do: DateTime.from_naive!(naive, "Etc/UTC")
  def to_utc(%DateTime{} = dt), do: dt

  defp atomize(row), do: Map.new(row, fn {key, value} -> {String.to_existing_atom(key), value} end)

  defp money_row(row) do
    row
    |> atomize()
    |> Map.update!(:currency, &(&1 || ""))
    |> Map.update!(:customer_currency, &(&1 || ""))
    |> Map.update!(:proceeds, &Money.to_decimal/1)
    |> Map.update!(:refund_proceeds, &Money.to_decimal/1)
    |> Map.update!(:customer_total, &Money.to_decimal/1)
  end
end
