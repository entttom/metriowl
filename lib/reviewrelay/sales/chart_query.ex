defmodule ReviewRelay.Sales.ChartQuery do
  @moduledoc """
  SQL of the configurable charts (`ReviewRelay.Sales.Charts`) and of the earnings read model
  (`ReviewRelay.Sales.Earnings`): raw, parameterised SQL through `ReviewRelay.Insights.SQL` like
  `ReviewRelay.Sales.Query`, whose `t:ReviewRelay.Sales.Query.ctx/0` and `t:ReviewRelay.Sales.Query.q/0` every function
  takes (app scope, financial flag). Money is only selected for financial contexts; money sums are read as text and
  parsed to `Decimal`.

  The time unit (`unit`: `"day"`, `"week"`, `"month"`, `"year"`) and the split dimension (`dim`: `"none"`, `"app"`,
  `"store"`, `"country"`, `"kind"`, `"product"`) are **parameters** of the statements (`date_trunc($n, …)`,
  `CASE $n WHEN …`), never interpolated. Rows carry `date` (start of the unit: the ISO week starts on Monday), `app_id`,
  `dim` (`""` when the dimension is not part of the statement) and the measures.
  """

  alias ReviewRelay.Insights.SQL
  alias ReviewRelay.Repo
  alias ReviewRelay.Sales.Money

  @units ~w(day week month year)
  @dims ~w(none app store country kind product)

  @doc "Allowed time units."
  def units, do: @units

  @doc "Allowed split dimensions."
  def dims, do: @dims

  defmacrop sql(statement, params) do
    quote do
      unquote(statement) |> then(&Repo.query!(&1, unquote(params))) |> SQL.rows()
    end
  end

  # ------------------------------------------------------------------------------------------------ earnings

  @doc """
  App Store earnings by unit, app, dimension (`country` or `kind`, else `""`) and currency of proceeds:
  `earnings` = proceeds of the positive rows (before refunds), `refunds` = proceeds of the refunded rows (positive).
  Financial contexts only (`[]` otherwise).
  """
  def apple_earnings(%{financial?: false}, _q, _from, _to, _unit, _dim), do: []
  def apple_earnings(_ctx, %{store: "google_play"}, _from, _to, _unit, _dim), do: []
  def apple_earnings(_ctx, %{platform: "android"}, _from, _to, _unit, _dim), do: []

  def apple_earnings(_ctx, q, from, to, unit, "product") do
    """
    SELECT date_trunc($8::text, report_date::timestamp)::date AS date, app_id, COALESCE(sku, '') AS dim,
           MAX(title) AS title, proceeds_currency AS currency,
           SUM(GREATEST(proceeds_total, 0))::text AS earnings, SUM(GREATEST(-proceeds_total, 0))::text AS refunds
    FROM sales_facts
    WHERE report_date BETWEEN $1::date AND $2::date AND app_id IS NOT NULL
      AND COALESCE(platform, '') <> 'android' AND proceeds_total IS NOT NULL AND COALESCE(proceeds_currency, '') <> ''
      AND ($3::text[] IS NULL OR app_id = ANY($3))
      AND ($4::text IS NULL OR country_code = $4)
      AND ($5::text IS NULL OR platform = $5)
      AND ($6::text IS NULL OR $6 = 'apple')
      AND ($7::text[] IS NULL OR product_kind = ANY($7))
    GROUP BY 1, 2, 3, 5
    """
    |> sql([from, to, q.apps, q.country, q.platform, q.store, Map.get(q, :kinds), unit])
    |> Enum.map(&money(&1, ~w(earnings refunds)))
  end

  def apple_earnings(_ctx, q, from, to, unit, dim) do
    """
    SELECT date_trunc($8::text, report_date::timestamp)::date AS date, app_id,
           CASE $9::text WHEN 'country' THEN COALESCE(country_code, '') WHEN 'kind' THEN kind ELSE '' END AS dim,
           '' AS title, proceeds_currency AS currency,
           SUM(proceeds + COALESCE(refund_proceeds, 0))::text AS earnings, SUM(COALESCE(refund_proceeds, 0))::text AS refunds
    FROM sales_daily
    WHERE report_date BETWEEN $1::date AND $2::date
      AND COALESCE(platform, '') <> 'android' AND proceeds IS NOT NULL AND COALESCE(proceeds_currency, '') <> ''
      AND ($3::text[] IS NULL OR app_id = ANY($3))
      AND ($4::text IS NULL OR country_code = $4)
      AND ($5::text IS NULL OR platform = $5)
      AND ($6::text IS NULL OR $6 = 'apple')
      AND ($7::text[] IS NULL OR kind = ANY($7))
    GROUP BY 1, 2, 3, 5
    """
    |> sql([from, to, q.apps, q.country, q.platform, q.store, Map.get(q, :kinds), unit, dim])
    |> Enum.map(&money(&1, ~w(earnings refunds)))
  end

  @doc """
  Google Play customer billing per day, app, buyer country, buyer currency and dimension (`kind` = product kind,
  `product` = SKU, else `""`): `earnings` = charged amounts of the charges, `refunds` = amounts of the refund rows
  (positive). The basis of the estimate (`ReviewRelay.Sales.Earnings`). Financial contexts only.
  """
  def google_billing(%{financial?: false}, _q, _from, _to, _dim), do: []
  def google_billing(_ctx, %{store: "apple"}, _from, _to, _dim), do: []
  def google_billing(_ctx, %{platform: platform}, _from, _to, _dim) when platform not in [nil, "android"], do: []

  def google_billing(_ctx, q, from, to, dim) do
    """
    SELECT report_date AS date, app_id, COALESCE(country_code, '') AS country, COALESCE(customer_currency, '') AS currency,
           CASE $7::text WHEN 'product' THEN COALESCE(sku, '') WHEN 'kind' THEN product_kind ELSE '' END AS dim,
           MAX(title) AS title,
           SUM(CASE WHEN units > 0 THEN customer_total ELSE 0 END)::text AS earnings,
           SUM(CASE WHEN units < 0 THEN -customer_total ELSE 0 END)::text AS refunds
    FROM sales_facts
    WHERE report_date BETWEEN $1::date AND $2::date AND app_id IS NOT NULL AND platform = 'android'
      AND customer_total IS NOT NULL AND COALESCE(customer_currency, '') <> ''
      AND ($3::text[] IS NULL OR app_id = ANY($3))
      AND ($4::text IS NULL OR country_code = $4)
      AND ($5::text IS NULL OR $5 = 'google_play')
      AND ($6::text[] IS NULL OR product_kind = ANY($6))
    GROUP BY 1, 2, 3, 4, 5
    """
    |> sql([from, to, q.apps, q.country, q.store, Map.get(q, :kinds), dim])
    |> Enum.map(&money(&1, ~w(earnings refunds)))
  end

  @doc """
  Google Play earnings report lines per transaction day, app, buyer country, merchant currency and dimension
  (`kind` = the raw product type, `product` = SKU; `kind` also carries the raw product type): `earnings` = sum of every non-refund line (charge, Google fee,
  tax, with the sign of the report), `refunds` = minus the sum of the refund lines. Financial contexts only.
  """
  def google_settled(%{financial?: false}, _q, _from, _to, _dim), do: []
  def google_settled(_ctx, %{store: "apple"}, _from, _to, _dim), do: []
  def google_settled(_ctx, %{platform: platform}, _from, _to, _dim) when platform not in [nil, "android"], do: []

  def google_settled(_ctx, q, from, to, dim) do
    """
    SELECT start_date AS date, app_id, COALESCE(country_of_sale, '') AS country, COALESCE(partner_share_currency, '') AS currency,
           CASE $6::text WHEN 'product' THEN COALESCE(sku, '') WHEN 'kind' THEN COALESCE(product_type_identifier, '') ELSE '' END AS dim,
           COALESCE(product_type_identifier, '') AS kind, MAX(title) AS title,
           SUM(CASE WHEN lower(transaction_type) LIKE '%refund%' THEN 0 ELSE extended_partner_share END)::text AS earnings,
           SUM(CASE WHEN lower(transaction_type) LIKE '%refund%' THEN -extended_partner_share ELSE 0 END)::text AS refunds
    FROM sales_finance_lines
    WHERE store = 'google_play' AND start_date BETWEEN $1::date AND $2::date AND app_id IS NOT NULL
      AND extended_partner_share IS NOT NULL AND COALESCE(partner_share_currency, '') <> ''
      AND ($3::text[] IS NULL OR app_id = ANY($3))
      AND ($4::text IS NULL OR country_of_sale = $4)
      AND ($5::text IS NULL OR $5 = 'google_play')
    GROUP BY 1, 2, 3, 4, 5, 6
    """
    |> sql([from, to, q.apps, q.country, q.store, dim])
    |> Enum.map(&money(&1, ~w(earnings refunds)))
  end

  @doc "Calendar months (`YYYY-MM`) with Google Play earnings report lines, newest first."
  def google_settled_months(_ctx) do
    "SELECT DISTINCT fiscal_month FROM sales_finance_lines WHERE store = 'google_play' ORDER BY fiscal_month DESC"
    |> sql([])
    |> Enum.map(& &1["fiscal_month"])
  end

  @doc """
  Numerators of the Google Play estimate: net amount of the non-refund earnings lines of `months` per app, buyer
  country and merchant currency.
  """
  def google_quote_net(_ctx, []), do: []

  def google_quote_net(_ctx, months) do
    """
    SELECT app_id, COALESCE(country_of_sale, '') AS country, COALESCE(partner_share_currency, '') AS currency,
           SUM(extended_partner_share)::text AS earnings
    FROM sales_finance_lines
    WHERE store = 'google_play' AND fiscal_month = ANY($1) AND app_id IS NOT NULL
      AND extended_partner_share IS NOT NULL AND lower(transaction_type) NOT LIKE '%refund%'
      AND COALESCE(partner_share_currency, '') <> ''
    GROUP BY 1, 2, 3
    """
    |> sql([months])
    |> Enum.map(&money(&1, ~w(earnings)))
  end

  @doc "Denominators of the Google Play estimate: charged amounts of `months` per app, buyer country and currency."
  def google_quote_billing(_ctx, []), do: []

  def google_quote_billing(_ctx, months) do
    """
    SELECT app_id, COALESCE(country_code, '') AS country, COALESCE(customer_currency, '') AS currency,
           SUM(CASE WHEN units > 0 THEN customer_total ELSE 0 END)::text AS earnings
    FROM sales_facts
    WHERE platform = 'android' AND app_id IS NOT NULL AND to_char(report_date, 'YYYY-MM') = ANY($1)
      AND customer_total IS NOT NULL AND COALESCE(customer_currency, '') <> ''
    GROUP BY 1, 2, 3
    """
    |> sql([months])
    |> Enum.map(&money(&1, ~w(earnings)))
  end

  @doc """
  Payouts (finance and earnings reports) per month, store, app, dimension (`country`, else `""`) and currency:
  `earnings` = non-refund lines, `refunds` = minus the refund lines. Apple months are Apple fiscal months.
  Financial contexts only.
  """
  def payouts(%{financial?: false}, _q, _from_month, _to_month, _dim), do: []

  def payouts(_ctx, q, from_month, to_month, dim) do
    """
    SELECT to_date(fiscal_month || '-01', 'YYYY-MM-DD') AS date, store, COALESCE(app_id, '') AS app_id,
           CASE $6::text WHEN 'country' THEN COALESCE(country_of_sale, '') ELSE '' END AS dim, '' AS title,
           COALESCE(partner_share_currency, '') AS currency,
           SUM(CASE WHEN COALESCE(sale_or_return, '') = 'R' OR lower(COALESCE(transaction_type, '')) LIKE '%refund%' THEN 0 ELSE extended_partner_share END)::text AS earnings,
           SUM(CASE WHEN COALESCE(sale_or_return, '') = 'R' OR lower(COALESCE(transaction_type, '')) LIKE '%refund%' THEN -extended_partner_share ELSE 0 END)::text AS refunds
    FROM sales_finance_lines
    WHERE fiscal_month BETWEEN $1 AND $2 AND extended_partner_share IS NOT NULL
      AND COALESCE(partner_share_currency, '') <> '' AND fiscal_month ~ '^[0-9]{4}-[0-9]{2}$'
      AND ($3::text[] IS NULL OR app_id = ANY($3))
      AND ($4::text IS NULL OR country_of_sale = $4)
      AND ($5::text IS NULL OR store = $5)
    GROUP BY 1, 2, 3, 4, 6
    """
    |> sql([from_month, to_month, q.apps, q.country, q.store, dim])
    |> Enum.map(&money(&1, ~w(earnings refunds)))
  end

  # ------------------------------------------------------------------------------------------------ counts

  @doc """
  Unit counts per unit of time, app, store, dimension and row kind: `units` (net), `gross` (positive units), `paid`
  (the row carries a currency: a paid Apple download). `product` reads the facts by SKU.
  """
  def counts(_ctx, q, from, to, unit, "product") do
    """
    SELECT date_trunc($8::text, report_date::timestamp)::date AS date, app_id,
           CASE WHEN platform = 'android' THEN 'google_play' ELSE 'apple' END AS store, COALESCE(sku, '') AS dim,
           MAX(title) AS title, product_kind AS kind,
           (COALESCE(proceeds_currency, '') <> '' OR platform = 'android') AS paid,
           SUM(units)::bigint AS units, SUM(GREATEST(units, 0))::bigint AS gross
    FROM sales_facts
    WHERE report_date BETWEEN $1::date AND $2::date AND app_id IS NOT NULL
      AND ($3::text[] IS NULL OR app_id = ANY($3))
      AND ($4::text IS NULL OR country_code = $4)
      AND ($5::text IS NULL OR platform = $5)
      AND ($6::text IS NULL OR CASE WHEN platform = 'android' THEN 'google_play' ELSE 'apple' END = $6)
      AND ($7::text[] IS NULL OR product_kind = ANY($7))
    GROUP BY 1, 2, 3, 4, 6, 7
    """
    |> sql([from, to, q.apps, q.country, q.platform, q.store, Map.get(q, :kinds), unit])
    |> Enum.map(&atomize/1)
  end

  def counts(_ctx, q, from, to, unit, dim) do
    """
    SELECT date_trunc($8::text, report_date::timestamp)::date AS date, app_id,
           CASE WHEN platform = 'android' THEN 'google_play' ELSE 'apple' END AS store,
           CASE $9::text WHEN 'country' THEN COALESCE(country_code, '') WHEN 'kind' THEN kind ELSE '' END AS dim,
           '' AS title, kind,
           (COALESCE(proceeds_currency, '') <> '' OR COALESCE(customer_currency, '') <> '' OR platform = 'android') AS paid,
           SUM(units)::bigint AS units, SUM(gross_units)::bigint AS gross
    FROM sales_daily
    WHERE report_date BETWEEN $1::date AND $2::date
      AND ($3::text[] IS NULL OR app_id = ANY($3))
      AND ($4::text IS NULL OR country_code = $4)
      AND ($5::text IS NULL OR platform = $5)
      AND ($6::text IS NULL OR CASE WHEN platform = 'android' THEN 'google_play' ELSE 'apple' END = $6)
      AND ($7::text[] IS NULL OR kind = ANY($7))
    GROUP BY 1, 2, 3, 4, 6, 7
    """
    |> sql([from, to, q.apps, q.country, q.platform, q.store, Map.get(q, :kinds), unit, dim])
    |> Enum.map(&atomize/1)
  end

  @doc "Google Play daily user installs per unit, app and dimension (`country` uses the country rows)."
  def installs(_ctx, %{store: "apple"}, _from, _to, _unit, _dim), do: []
  def installs(_ctx, %{platform: platform}, _from, _to, _unit, _dim) when platform not in [nil, "android"], do: []

  def installs(_ctx, %{kinds: kinds}, _from, _to, _unit, _dim)
      when is_list(kinds) and kinds != ~w(download redownload update), do: []

  def installs(_ctx, q, from, to, unit, dim) do
    """
    SELECT date_trunc($5::text, metric_date::timestamp)::date AS date, app_id,
           CASE WHEN $6::text = 'country' THEN COALESCE(territory, '') ELSE '' END AS dim,
           SUM(count)::bigint AS units
    FROM sales_engagement
    WHERE metric_date BETWEEN $1::date AND $2::date AND app_id IS NOT NULL AND measure = 'install_user'
      AND ($3::text[] IS NULL OR app_id = ANY($3))
      AND (
        ($6::text <> 'country' AND $4::text IS NULL AND source_type = 'overview')
        OR (($6::text = 'country' OR $4::text IS NOT NULL) AND source_type = 'country' AND ($4::text IS NULL OR territory = $4))
      )
    GROUP BY 1, 2, 3
    """
    |> sql([from, to, q.apps, q.country, unit, dim])
    |> Enum.map(&atomize/1)
  end

  # ------------------------------------------------------------------------------------------------ subscriptions

  @doc "Active subscriptions (standard + intro + promo) per day, app and dimension (`country`, `product`). Apple only."
  def active_subscriptions(_ctx, %{store: "google_play"}, _from, _to, _dim), do: []
  def active_subscriptions(_ctx, %{platform: "android"}, _from, _to, _dim), do: []

  def active_subscriptions(_ctx, %{kinds: kinds}, _from, _to, _dim) when is_list(kinds) and kinds != ["subscription"],
    do: []

  def active_subscriptions(_ctx, q, from, to, dim) do
    """
    SELECT report_date AS date, app_id,
           CASE $5::text WHEN 'country' THEN COALESCE(country_code, '') WHEN 'product' THEN COALESCE(subscription_apple_id, '') ELSE '' END AS dim,
           MAX(subscription_name) AS title,
           SUM(active_standard + active_intro + active_promo)::bigint AS units
    FROM sales_subscription_states
    WHERE report_date BETWEEN $1::date AND $2::date AND app_id IS NOT NULL
      AND ($3::text[] IS NULL OR app_id = ANY($3))
      AND ($4::text IS NULL OR country_code = $4)
    GROUP BY 1, 2, 3
    """
    |> sql([from, to, q.apps, q.country, dim])
    |> Enum.map(&atomize/1)
  end

  @doc "Cancelled subscriptions (Apple events starting with `Cancel`) per unit, app and dimension. Apple only."
  def cancellations(_ctx, %{store: "google_play"}, _from, _to, _unit, _dim), do: []
  def cancellations(_ctx, %{platform: "android"}, _from, _to, _unit, _dim), do: []

  def cancellations(_ctx, %{kinds: kinds}, _from, _to, _unit, _dim) when is_list(kinds) and kinds != ["subscription"],
    do: []

  def cancellations(_ctx, q, from, to, unit, dim) do
    """
    SELECT date_trunc($5::text, event_date::timestamp)::date AS date, app_id,
           CASE $6::text WHEN 'country' THEN COALESCE(country_code, '') WHEN 'product' THEN COALESCE(subscription_apple_id, '') ELSE '' END AS dim,
           MAX(subscription_name) AS title, SUM(quantity)::bigint AS units
    FROM sales_subscription_events
    WHERE event_date BETWEEN $1::date AND $2::date AND app_id IS NOT NULL AND lower(event) LIKE 'cancel%'
      AND ($3::text[] IS NULL OR app_id = ANY($3))
      AND ($4::text IS NULL OR country_code = $4)
    GROUP BY 1, 2, 3
    """
    |> sql([from, to, q.apps, q.country, unit, dim])
    |> Enum.map(&atomize/1)
  end

  @doc "New subscriptions (positive units of subscription rows marked `new`) per unit, app, store and dimension."
  def new_subscriptions(_ctx, %{kinds: kinds}, _from, _to, _unit, _dim)
      when is_list(kinds) and kinds != ["subscription"], do: []

  def new_subscriptions(_ctx, q, from, to, unit, dim) do
    """
    SELECT date_trunc($7::text, report_date::timestamp)::date AS date, app_id,
           CASE WHEN platform = 'android' THEN 'google_play' ELSE 'apple' END AS store,
           CASE $8::text WHEN 'country' THEN COALESCE(country_code, '') WHEN 'product' THEN COALESCE(sku, '') ELSE '' END AS dim,
           MAX(title) AS title, SUM(GREATEST(units, 0))::bigint AS units
    FROM sales_facts
    WHERE report_date BETWEEN $1::date AND $2::date AND app_id IS NOT NULL
      AND product_kind = 'subscription' AND subscription = 'new'
      AND ($3::text[] IS NULL OR app_id = ANY($3))
      AND ($4::text IS NULL OR country_code = $4)
      AND ($5::text IS NULL OR platform = $5)
      AND ($6::text IS NULL OR CASE WHEN platform = 'android' THEN 'google_play' ELSE 'apple' END = $6)
    GROUP BY 1, 2, 3, 4
    """
    |> sql([from, to, q.apps, q.country, q.platform, q.store, unit, dim])
    |> Enum.map(&atomize/1)
  end

  @doc """
  Apple subscription proceeds per day, app, dimension, currency and subscription period (`period`, e.g. `1 Month`),
  the basis of the monthly recurring revenue. Financial contexts only.
  """
  def subscription_proceeds(%{financial?: false}, _q, _from, _to, _dim), do: []
  def subscription_proceeds(_ctx, %{store: "google_play"}, _from, _to, _dim), do: []
  def subscription_proceeds(_ctx, %{platform: "android"}, _from, _to, _dim), do: []

  def subscription_proceeds(_ctx, %{kinds: kinds}, _from, _to, _dim) when is_list(kinds) and kinds != ["subscription"],
    do: []

  def subscription_proceeds(_ctx, q, from, to, dim) do
    """
    SELECT report_date AS date, app_id,
           CASE $5::text WHEN 'country' THEN COALESCE(country_code, '') WHEN 'product' THEN COALESCE(sku, '') ELSE '' END AS dim,
           MAX(title) AS title, proceeds_currency AS currency, COALESCE(period, '') AS period,
           SUM(proceeds_total)::text AS earnings
    FROM sales_facts
    WHERE report_date BETWEEN $1::date AND $2::date AND app_id IS NOT NULL AND product_kind = 'subscription'
      AND COALESCE(platform, '') <> 'android' AND proceeds_total IS NOT NULL AND COALESCE(proceeds_currency, '') <> ''
      AND ($3::text[] IS NULL OR app_id = ANY($3))
      AND ($4::text IS NULL OR country_code = $4)
    GROUP BY 1, 2, 3, 5, 6
    """
    |> sql([from, to, q.apps, q.country, dim])
    |> Enum.map(&money(&1, ~w(earnings)))
  end

  # ------------------------------------------------------------------------------------------------ reviews

  @doc """
  Reviews per Pacific day and app: `n`, `sum` of the ratings and `ones` (1-star reviews). Spam, nonsense, wrong-app
  and duplicate reviews are excluded.
  """
  def review_days(_ctx, apps, from, to) do
    """
    SELECT day AS date, app_id, COUNT(*)::bigint AS n, SUM(rating)::bigint AS sum,
           SUM(CASE WHEN rating = 1 THEN 1 ELSE 0 END)::bigint AS ones
    FROM (
      SELECT app_id, rating,
             ((COALESCE(apple_created_at, created_at) AT TIME ZONE 'UTC') AT TIME ZONE 'America/Los_Angeles')::date AS day
      FROM reviews
      WHERE ($1::text[] IS NULL OR app_id = ANY($1))
        AND spam_state <> ALL($4::text[])
        AND COALESCE(apple_created_at, created_at) >= ($2::date - 1)
        AND COALESCE(apple_created_at, created_at) < ($3::date + 2)
    ) r
    WHERE day BETWEEN $2::date AND $3::date
    GROUP BY 1, 2
    """
    |> sql([apps, from, to, ~w(spam nonsense wrong_app duplicate)])
    |> Enum.map(&atomize/1)
  end

  @doc "The newest reviews of a Pacific day range (for the day detail): id, app, rating, title, excerpt."
  def reviews_of(_ctx, apps, from, to, limit) do
    """
    SELECT id, app_id, rating, title, body
    FROM (
      SELECT id, app_id, rating, COALESCE(title, '') AS title, COALESCE(body, '') AS body,
             COALESCE(apple_created_at, created_at) AS at,
             ((COALESCE(apple_created_at, created_at) AT TIME ZONE 'UTC') AT TIME ZONE 'America/Los_Angeles')::date AS day
      FROM reviews
      WHERE ($1::text[] IS NULL OR app_id = ANY($1))
        AND spam_state <> ALL($4::text[])
        AND COALESCE(apple_created_at, created_at) >= ($2::date - 1)
        AND COALESCE(apple_created_at, created_at) < ($3::date + 2)
    ) r
    WHERE day BETWEEN $2::date AND $3::date
    ORDER BY rating ASC, at DESC
    LIMIT $5
    """
    |> sql([apps, from, to, ~w(spam nonsense wrong_app duplicate), limit])
    |> Enum.map(&atomize/1)
  end

  @doc "The first day with any sales row of the tenant (`nil` without data)."
  def first_sales_day(_ctx) do
    case sql("SELECT MIN(report_date) AS date FROM sales_daily", []) do
      [%{"date" => date}] -> date
      _ -> nil
    end
  end

  # ------------------------------------------------------------------------------------------------ helpers

  @columns %{
    "date" => :date,
    "app_id" => :app_id,
    "dim" => :dim,
    "title" => :title,
    "currency" => :currency,
    "earnings" => :earnings,
    "refunds" => :refunds,
    "country" => :country,
    "store" => :store,
    "kind" => :kind,
    "paid" => :paid,
    "units" => :units,
    "gross" => :gross,
    "period" => :period,
    "n" => :n,
    "sum" => :sum,
    "ones" => :ones,
    "id" => :id,
    "rating" => :rating,
    "body" => :body
  }

  defp atomize(row), do: Map.new(row, fn {key, value} -> {Map.get(@columns, key, key), value} end)

  defp money(row, keys) do
    row = atomize(row)
    Enum.reduce(keys, row, fn key, acc -> Map.update!(acc, Map.fetch!(@columns, key), &decimal/1) end)
  end

  defp decimal(value), do: Money.to_decimal(value) || Decimal.new(0)
end
