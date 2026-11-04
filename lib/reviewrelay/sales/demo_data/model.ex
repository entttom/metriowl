defmodule ReviewRelay.Sales.DemoData.Model do
  @moduledoc """
  The synthetic sales model of the demo workspace (pure, deterministic, no database). **All figures are invented** and
  generated from hashes of `{app, date, country, tag}` - no random state is touched, so the same dates give the same
  data and the `ReviewRelay.DemoSeed` generator is not disturbed.

  ## The story the data tells (aligned with the release notes and review clusters the demo seed creates)

  * **Pulse Fitness** (free app with one in-app purchase and a monthly and a yearly subscription, ten countries,
    EUR/USD/GBP): slow growth, strong weekly rhythm (weekends about 15 % lower), release 3.9.0 (58 days ago) lifts
    downloads by about 28 %, 3.9.1 (30 days ago) by 3 %. Release 4.0.0 (11 days ago) brings +25 % downloads at first,
    but in-app purchases and new subscriptions fall by 40 %, refunds rise and the page view to download rate falls by
    30 % from nine days ago (more traffic, worse conversion) - next to the crash reviews of the demo.
  * **Kochbuch Pro** (paid app, one in-app purchase): steady, release 5.2.0 (40 days ago) coincides with a 27 % lower
    download level.
  * **Haushaltsbuch Plus** is Android only and has no Apple sales (the empty state).

  Facts (the normalised report rows) exist for the last 90 days only, the daily aggregation for the whole year;
  analytics (impressions, page views) for the last 180 days and three territories.
  """

  alias ReviewRelay.Sales.Money

  @countries [
    {"DE", 0.30, "EUR", 0.19},
    {"AT", 0.08, "EUR", 0.20},
    {"FR", 0.08, "EUR", 0.20},
    {"ES", 0.06, "EUR", 0.21},
    {"IT", 0.05, "EUR", 0.22},
    {"NL", 0.06, "EUR", 0.21},
    {"BE", 0.03, "EUR", 0.21},
    {"IE", 0.02, "EUR", 0.23},
    {"US", 0.20, "USD", 0.0},
    {"GB", 0.12, "GBP", 0.20}
  ]

  @weekday {1.05, 1.08, 1.05, 1.0, 0.95, 0.85, 0.88}

  @products %{
    pulse: [
      %{key: :app, sku: "PULSE-APP", title: "Pulse Fitness", kind: "app", type_id: "1F", parent: nil, prices: nil},
      %{
        key: :plan,
        sku: "PULSE-PLAN",
        title: "Trainingsplan-Paket",
        kind: "iap",
        type_id: "IA1",
        parent: "PULSE-APP",
        prices: %{"EUR" => 4.99, "USD" => 4.99, "GBP" => 4.49}
      },
      %{
        key: :sub_m,
        sku: "PULSE-SUB-M",
        title: "Pulse Premium Monatlich",
        kind: "subscription",
        type_id: "IAY",
        parent: "PULSE-APP",
        prices: %{"EUR" => 6.99, "USD" => 6.99, "GBP" => 5.99}
      },
      %{
        key: :sub_y,
        sku: "PULSE-SUB-Y",
        title: "Pulse Premium Jährlich",
        kind: "subscription",
        type_id: "IAY",
        parent: "PULSE-APP",
        prices: %{"EUR" => 49.99, "USD" => 49.99, "GBP" => 44.99}
      }
    ],
    cook: [
      %{
        key: :app,
        sku: "COOK-APP",
        title: "Kochbuch Pro",
        kind: "app",
        type_id: "1",
        parent: nil,
        prices: %{"EUR" => 3.99, "USD" => 3.99, "GBP" => 3.49}
      },
      %{
        key: :pack,
        sku: "COOK-PACK",
        title: "Rezept-Pack Backen",
        kind: "iap",
        type_id: "IA1",
        parent: "COOK-APP",
        prices: %{"EUR" => 2.99, "USD" => 2.99, "GBP" => 2.49}
      }
    ]
  }

  @type input :: %{today: Date.t(), apps: %{pulse: map(), cook: map()}, days: pos_integer()}

  @doc "The product definitions per app key (`:pulse`, `:cook`)."
  @spec products() :: %{atom() => [map()]}
  def products, do: @products

  @doc "Countries with share, currency and VAT rate."
  def countries, do: @countries

  @doc """
  Builds the whole model for `days` days ending yesterday (`today` is the Pacific day of the seed). Returns
  `%{lines, daily, engagement, events, states}`; `lines` are the report rows (one per SKU, day, country and sign),
  `daily` their aggregation as `sales_daily` rows, the rest are analytics and subscription rows.
  """
  @spec build(input()) :: map()
  def build(%{today: today, apps: apps, days: days}) do
    dates = for age <- days..1//-1, do: {age, Date.add(today, -age)}

    per_day =
      for {age, date} <- dates, key <- [:pulse, :cook], reduce: [] do
        acc -> [day(key, apps[key], age, date) | acc]
      end

    lines = per_day |> Enum.flat_map(& &1.lines)
    expected = per_day |> Enum.flat_map(& &1.expected)

    %{
      lines: lines,
      daily: daily(lines),
      engagement: engagement(expected, days),
      events: events(lines),
      states: states(lines, dates, apps.pulse.id)
    }
  end

  # ------------------------------------------------------------------------------------------------ one day

  defp day(key, app, age, date) do
    first_total = first_downloads(key, age) * elem(@weekday, Date.day_of_week(date) - 1)

    per_country =
      for {country, share, cur, vat} <- @countries do
        expected = first_total * share * noise({key, date, country, :first}, 0.10)
        %{country: country, cur: cur, vat: vat, share: share, first: expected}
      end

    lines =
      Enum.flat_map(per_country, &country_lines(key, app, age, date, &1)) |> Enum.map(&Map.put(&1, :app_id, app.id))

    expected =
      per_country
      |> Enum.filter(&(&1.country in ["DE", "US", "GB"]))
      |> Enum.map(&%{app_id: app.id, key: key, date: date, age: age, country: &1.country, first: &1.first})

    %{lines: lines, expected: expected}
  end

  # Expected first-time downloads per day (all countries, weekday factor not yet applied).
  defp first_downloads(:pulse, age) do
    trend = 1 + 0.18 * (365 - age) / 365
    150 * trend * (1 + 0.28 * ramp(58 - age)) * (1 + 0.03 * ramp(30 - age)) * v400(age)
  end

  defp first_downloads(:cook, age), do: 52 * (1 + 0.10 * (365 - age) / 365) * (1 - 0.27 * ramp(40 - age))

  defp v400(age) when age > 11, do: 1.0
  defp v400(age), do: if(11 - age <= 3, do: 1.25, else: 1.15)

  # 0 before the release day, then a three day ramp up to 1.
  defp ramp(since) when since < 0, do: 0.0
  defp ramp(since), do: min(1.0, (since + 1) / 3)

  defp purchase_factor(age), do: if(age <= 11, do: 0.6, else: 1.0)

  defp refund_rate(:pulse, age), do: if(age <= 11, do: 0.06, else: 0.015)
  defp refund_rate(:cook, _age), do: 0.02

  defp country_lines(:pulse, app, age, date, c) do
    [app_p, plan, sub_m, sub_y] = @products.pulse
    first = c.first
    pf = purchase_factor(age)
    base_first = first / noise({:pulse, date, c.country, :first}, 0.10) / (v400(age) * (1 + 0.03 * ramp(30 - age)))
    top5? = c.country in ["DE", "AT", "US", "GB", "FR"]

    app_lines =
      [
        line(
          app,
          date,
          c,
          app_p,
          "download",
          units({:pulse, date, c.country, :dl}, first),
          nil,
          app_version(:pulse, age)
        ),
        line(app, date, c, app_p, "redownload", units({:pulse, date, c.country, :re}, first * 0.22), nil, nil)
      ] ++
        if(c.country in ["DE", "US", "GB", "AT", "FR"],
          do: [line(app, date, c, app_p, "update", units({:pulse, date, c.country, :up}, first * 1.5), nil, nil)],
          else: []
        )

    plan_units = units({:pulse, date, c.country, :plan}, first * 0.08 * pf)
    sub_new = first * 0.04 * pf
    sub_renew = base_first * 0.045

    purchases =
      [line(app, date, c, plan, "iap", plan_units, nil, nil)] ++
        if top5? do
          [
            line(
              app,
              date,
              c,
              sub_m,
              "subscription",
              units({:pulse, date, c.country, :subm}, sub_new * 0.7),
              "new",
              nil
            ),
            line(
              app,
              date,
              c,
              sub_y,
              "subscription",
              units({:pulse, date, c.country, :suby}, sub_new * 0.3),
              "new",
              nil
            ),
            line(
              app,
              date,
              c,
              sub_m,
              "subscription",
              units({:pulse, date, c.country, :renm}, sub_renew * 0.85),
              "renew",
              nil
            ),
            line(
              app,
              date,
              c,
              sub_y,
              "subscription",
              units({:pulse, date, c.country, :reny}, sub_renew * 0.15),
              "renew",
              nil
            )
          ]
        else
          []
        end

    (app_lines ++ purchases ++ refunds(purchases, {:pulse, date, c.country}, refund_rate(:pulse, age)))
    |> Enum.reject(&(&1.units == 0))
  end

  defp country_lines(:cook, app, age, date, c) do
    [app_p, pack] = @products.cook
    first = c.first

    paid =
      line(app, date, c, app_p, "download", units({:cook, date, c.country, :dl}, first), nil, app_version(:cook, age))

    purchases = [paid, line(app, date, c, pack, "iap", units({:cook, date, c.country, :pack}, first * 0.03), nil, nil)]

    others =
      [line(app, date, c, app_p, "redownload", units({:cook, date, c.country, :re}, first * 0.14), nil, nil)] ++
        if(c.country in ["DE", "US", "GB", "AT"],
          do: [line(app, date, c, app_p, "update", units({:cook, date, c.country, :up}, first * 1.2), nil, nil)],
          else: []
        )

    (purchases ++ others ++ refunds(purchases, {:cook, date, c.country}, refund_rate(:cook, age)))
    |> Enum.reject(&(&1.units == 0))
  end

  defp app_version(:pulse, age) when age <= 11, do: "4.0.0"
  defp app_version(:pulse, age) when age <= 30, do: "3.9.1"
  defp app_version(:pulse, age) when age <= 58, do: "3.9.0"
  defp app_version(:pulse, _age), do: "3.8.2"
  defp app_version(:cook, age) when age <= 40, do: "5.2.0"
  defp app_version(:cook, _age), do: "5.1.4"

  defp refunds(purchases, seed, rate) do
    for %{units: units} = purchase <- purchases,
        units > 0,
        refunded = units({seed, purchase.sku, :refund}, units * rate),
        refunded > 0 do
      %{purchase | units: -refunded, refund?: true}
    end
  end

  # One report row. Proceeds per unit are 70 % of the net price (customer price without VAT), rounded to cents.
  defp line(_app, date, c, product, kind, units, subscription, version) do
    price = product.prices && Map.fetch!(product.prices, c.cur)
    paid? = not is_nil(price)

    %{
      date: date,
      country: c.country,
      sku: product.sku,
      title: product.title,
      product_kind: kind,
      type_id: type_id(product, kind),
      units: units,
      currency: if(paid?, do: c.cur, else: ""),
      ppu: if(paid?, do: ppu(price, c.vat), else: nil),
      cprice: if(paid?, do: Money.to_decimal(price)),
      subscription: subscription,
      version: version,
      refund?: false,
      parent: product.parent
    }
  end

  defp type_id(%{kind: "app"} = product, "redownload"), do: if(product.type_id == "1F", do: "3F", else: "3")
  defp type_id(%{kind: "app"} = product, "update"), do: if(product.type_id == "1F", do: "7F", else: "7")
  defp type_id(product, _kind), do: product.type_id

  defp ppu(price, vat), do: (price / (1 + vat) * 0.70) |> Decimal.from_float() |> Decimal.round(2)

  # ------------------------------------------------------------------------------------------------ aggregation

  defp daily(lines) do
    lines
    |> Enum.group_by(&{&1.app_id, &1.date, &1.country, &1.product_kind, &1.currency})
    |> Enum.map(fn {{app_id, date, country, kind, currency}, rows} ->
      total = fn row -> if row.ppu, do: Decimal.mult(row.ppu, row.units), else: Decimal.new(0) end
      customer = fn row -> if row.cprice, do: Decimal.mult(row.cprice, row.units), else: Decimal.new(0) end
      negatives = Enum.filter(rows, &(&1.units < 0))

      %{
        app_id: app_id,
        report_date: date,
        country_code: country,
        platform: "ios",
        kind: kind,
        proceeds_currency: currency,
        units: rows |> Enum.map(& &1.units) |> Enum.sum(),
        gross_units: rows |> Enum.filter(&(&1.units > 0)) |> Enum.map(& &1.units) |> Enum.sum(),
        refund_units: negatives |> Enum.map(&abs(&1.units)) |> Enum.sum(),
        transactions: length(rows),
        proceeds: rows |> Enum.map(total) |> sum_decimals(),
        refund_proceeds: negatives |> Enum.map(&Decimal.abs(total.(&1))) |> sum_decimals(),
        customer_total: rows |> Enum.map(customer) |> sum_decimals()
      }
    end)
    |> Enum.sort_by(&{&1.report_date, &1.app_id, &1.country_code, &1.kind, &1.proceeds_currency})
  end

  defp sum_decimals(list), do: Enum.reduce(list, Decimal.new(0), &Decimal.add/2)

  # ------------------------------------------------------------------------------------------------ analytics

  defp engagement(expected, days) do
    expected
    |> Enum.filter(&(&1.age <= min(days, 180)))
    |> Enum.flat_map(fn e ->
      rate = download_rate(e.key, e.age) * noise({e.key, e.date, e.country, :rate}, 0.05)
      first = max(e.first * 0.93, 1.0)
      page_views = first / rate
      impressions = page_views / (0.18 * noise({e.key, e.date, e.country, :view}, 0.05))
      redownloads = e.first * if(e.key == :pulse, do: 0.22, else: 0.14) * 0.9

      base = [
        eng(e, "impression", nil, impressions),
        eng(e, "page_view", nil, page_views),
        eng(e, "redownload", nil, redownloads)
      ]

      downloads =
        if e.country == "DE",
          do: [
            eng(e, "first_time_download", "App Store Search", first * 0.45),
            eng(e, "first_time_download", "App Store Browse", first * 0.35),
            eng(e, "first_time_download", "Web Referrer", first * 0.20)
          ],
          else: [eng(e, "first_time_download", nil, first)]

      base ++ downloads
    end)
  end

  # Page view to download rate: Pulse 4.0.0 (new product page) converts 30 % worse from nine days ago.
  defp download_rate(:pulse, age), do: if(age <= 9, do: 0.12 * 0.70, else: 0.12)
  defp download_rate(:cook, _age), do: 0.10

  defp eng(e, measure, source_type, value) do
    %{
      app_id: e.app_id,
      date: e.date,
      territory: e.country,
      measure: measure,
      source_type: source_type,
      count: stochastic({e.key, e.date, e.country, measure, source_type}, value)
    }
  end

  # ------------------------------------------------------------------------------------------------ subscriptions

  defp events(lines) do
    lines
    |> Enum.filter(&(&1.product_kind == "subscription"))
    |> Enum.group_by(&{&1.date, &1.sku})
    |> Enum.flat_map(fn {{date, sku}, rows} ->
      new = rows |> Enum.filter(&(&1.subscription == "new" and &1.units > 0)) |> Enum.map(& &1.units) |> Enum.sum()
      renew = rows |> Enum.filter(&(&1.subscription == "renew" and &1.units > 0)) |> Enum.map(& &1.units) |> Enum.sum()
      cancel = stochastic({date, sku, :cancel}, new * 0.7 + renew * 0.12)
      react = stochastic({date, sku, :react}, new * 0.08)

      [{"Subscribe", new}, {"Renew", renew}, {"Cancel", cancel}, {"Reactivate", react}]
      |> Enum.reject(fn {_event, quantity} -> quantity == 0 end)
      |> Enum.map(fn {event, quantity} -> %{date: date, sku: sku, event: event, quantity: quantity} end)
    end)
  end

  # Running subscriber counts per subscription product from the events.
  defp states(lines, dates, app_id) do
    by_day = events(lines) |> Enum.group_by(&{&1.date, &1.sku}, &{&1.event, &1.quantity})
    start = %{"PULSE-SUB-M" => 900, "PULSE-SUB-Y" => 350}

    {rows, _} =
      Enum.reduce(dates, {[], start}, fn {_age, date}, {acc, counts} ->
        {new_rows, new_counts} =
          Enum.reduce(counts, {[], counts}, fn {sku, subscribers}, {rows, state} ->
            events = Map.get(by_day, {date, sku}, [])
            q = fn name -> events |> Enum.filter(&(elem(&1, 0) == name)) |> Enum.map(&elem(&1, 1)) |> Enum.sum() end
            total = max(subscribers + q.("Subscribe") + q.("Reactivate") - q.("Cancel"), 0)
            row = state_row(app_id, date, sku, total)
            {[row | rows], Map.put(state, sku, total)}
          end)

        {new_rows ++ acc, new_counts}
      end)

    Enum.reverse(rows)
  end

  defp state_row(app_id, date, sku, total) do
    %{
      app_id: app_id,
      date: date,
      sku: sku,
      subscribers: total,
      active_standard: round(total * 0.86),
      active_intro: round(total * 0.09),
      active_promo: round(total * 0.01),
      billing_retry: round(total * 0.03),
      grace_period: round(total * 0.01)
    }
  end

  # ------------------------------------------------------------------------------------------------ deterministic noise

  # A deterministic uniform number in [0, 1) for a term.
  defp uniform(term), do: :erlang.phash2(term, 1_000_000) / 1_000_000

  # Multiplicative noise `1 +- amplitude`.
  defp noise(term, amplitude), do: 1 + (uniform(term) - 0.5) * 2 * amplitude

  # Rounds so that small expectations still occur on some days (deterministic stochastic rounding).
  defp stochastic(_term, value) when value <= 0, do: 0

  defp stochastic(term, value) do
    base = trunc(value)
    if uniform({term, :round}) < value - base, do: base + 1, else: base
  end

  defp units(term, value), do: stochastic(term, value * noise({term, :n}, 0.08))
end
