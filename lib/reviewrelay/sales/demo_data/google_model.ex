defmodule ReviewRelay.Sales.DemoData.GoogleModel do
  @moduledoc """
  The synthetic Google Play side of the demo workspace (pure, deterministic, no database, no random state). **All
  figures are invented.** The layout mirrors what a real Google Play source stores (see `docs/SALES.md`, *Google
  Play*), so every view that reads Google data can be tried in the demo:

  * `lines` - purchases and refunds per day, buyer country, product and sign (the demo expands the last 90 days to one
    fact per order row, `units` +1 / -1); money is the **customer price incl. taxes in the buyer currency**, there are
    no proceeds. A free install is never a sales line.
  * `daily` - their aggregation as `sales_daily` rows (`proceeds_currency ""`, `customer_currency` = buyer currency,
    `proceeds` / `refund_proceeds` `nil`).
  * `engagement` - install statistics: `install_user`, `uninstall_user`, `install_device`, `uninstall_device`,
    `update_device`, `active_device` as `overview` rows (all countries) **and** `country` rows. They describe the same
    installs; the overview count is exactly the sum of the country rows, and the readers never add both.
  * `finance` - earnings-report lines per closed calendar month (`Charge`, `Charge refund`, `Google fee`, `Tax`) in the
    merchant currency (EUR). The conversion factors used to invent merchant amounts from buyer-currency prices exist
    only here, in the sample data; the application never converts currencies.

  ## The story (aligned with the demo release notes and review clusters)

  * **Kochbuch Pro (Android)**, a paid app: version 5.2.1 (6 days ago, "Login with Google") coincides with about 35 %
    fewer purchases and installs, more uninstalls and a higher refund rate - next to the login reviews of the demo.
  * **Haushaltsbuch Plus** (Android only, free with in-app purchase and subscriptions): version 2.15.0 (50 days ago)
    lifts installs by about 28 %, 2.15.3 (20 days ago) by 3 %; in the last nine days purchases and new subscriptions
    fall by half while the bank-sync reviews of the demo pile up.
  """

  alias ReviewRelay.Sales.Money

  # {country, buyer currency, VAT/sales tax in the price, merchant factor (invented, EUR per buyer-currency unit)}
  @countries %{
    "DE" => {"EUR", 0.19, 1.0},
    "AT" => {"EUR", 0.20, 1.0},
    "CH" => {"CHF", 0.081, 1.04},
    "GB" => {"GBP", 0.20, 1.16},
    "US" => {"USD", 0.0, 0.93},
    "PL" => {"PLN", 0.23, 0.23}
  }

  @shares %{
    cook: [{"DE", 0.40}, {"AT", 0.10}, {"CH", 0.10}, {"GB", 0.15}, {"US", 0.20}, {"PL", 0.05}],
    budget: [{"DE", 0.55}, {"AT", 0.12}, {"CH", 0.13}, {"GB", 0.08}, {"US", 0.07}, {"PL", 0.05}]
  }

  @weekday {1.04, 1.06, 1.04, 1.0, 0.96, 0.9, 0.92}

  @doc "The merchant currency of the demo account."
  def merchant_currency, do: "EUR"

  @doc "Products per app key (`:cook`, `:budget`); the package name is the SKU of a paid app and the parent of the others."
  @spec products(atom(), String.t()) :: [map()]
  def products(:cook, package) do
    [
      %{
        key: :app,
        sku: package,
        title: "Kochbuch Pro",
        kind: "download",
        type: "paidapp",
        prices: %{"EUR" => 3.99, "CHF" => 4.5, "GBP" => 3.49, "USD" => 3.99, "PLN" => 16.99}
      },
      %{
        key: :pack,
        sku: "kochbuch.pack.backen",
        title: "Rezept-Pack Backen",
        kind: "iap",
        type: "inapp",
        prices: %{"EUR" => 2.99, "CHF" => 3.3, "GBP" => 2.49, "USD" => 2.99, "PLN" => 11.99}
      }
    ]
  end

  def products(:budget, _package) do
    [
      %{
        key: :bank,
        sku: "haushaltsbuch.bank_plus",
        title: "Bank-Anbindung Plus",
        kind: "iap",
        type: "inapp",
        prices: %{"EUR" => 4.99, "CHF" => 5.5, "GBP" => 4.49, "USD" => 4.99, "PLN" => 19.99}
      },
      %{
        key: :sub_m,
        sku: "haushaltsbuch.premium.monthly",
        title: "Haushaltsbuch Premium monatlich",
        kind: "subscription",
        type: "subs",
        prices: %{"EUR" => 3.49, "CHF" => 3.9, "GBP" => 2.99, "USD" => 3.49, "PLN" => 14.99}
      },
      %{
        key: :sub_y,
        sku: "haushaltsbuch.premium.yearly",
        title: "Haushaltsbuch Premium jährlich",
        kind: "subscription",
        type: "subs",
        prices: %{"EUR" => 29.99, "CHF" => 33.0, "GBP" => 26.99, "USD" => 29.99, "PLN" => 119.0}
      }
    ]
  end

  @doc "Countries of an app key with their buyer currency."
  @spec countries(atom()) :: [{String.t(), String.t()}]
  def countries(key),
    do: for({country, _} <- Map.fetch!(@shares, key), do: {country, elem(Map.fetch!(@countries, country), 0)})

  @type input :: %{today: Date.t(), apps: %{atom() => map()}, days: pos_integer(), engagement_days: pos_integer()}

  @doc """
  Builds the model for the apps of `input.apps` (`:cook`, `:budget`) that have a `google_package_name`, for `days` days
  ending yesterday. Returns `%{lines, daily, engagement, finance}`.
  """
  @spec build(input()) :: map()
  def build(%{today: today, apps: apps, days: days, engagement_days: engagement_days}) do
    keys = for key <- [:cook, :budget], app = apps[key], is_binary(Map.get(app, :google_package_name)), do: key
    dates = for age <- days..1//-1, do: {age, Date.add(today, -age)}

    per_day =
      for key <- keys, {age, date} <- dates do
        app = apps[key]
        products = products(key, app.google_package_name)
        day(key, app, products, age, date)
      end

    lines = Enum.flat_map(per_day, & &1.lines)

    engagement =
      per_day
      |> Enum.filter(&(&1.age <= engagement_days))
      |> Enum.flat_map(&engagement_rows/1)

    %{
      keys: keys,
      lines: lines,
      daily: daily(lines),
      engagement: engagement,
      finance: finance(lines, apps, today)
    }
  end

  # ------------------------------------------------------------------------------------------------ one day

  defp day(key, app, products, age, date) do
    weekday = elem(@weekday, Date.day_of_week(date) - 1)
    shares = Map.fetch!(@shares, key)

    country_days =
      for {country, share} <- shares do
        installs = installs_expected(key, age) * weekday * share * noise({key, date, country, :installs}, 0.08)
        %{country: country, share: share, installs: installs}
      end

    lines =
      Enum.flat_map(country_days, fn c -> country_lines(key, app, products, age, date, weekday, c) end)

    %{key: key, app: app, age: age, date: date, countries: country_days, lines: lines}
  end

  # Expected daily user installs (all countries, weekday factor not yet applied).
  defp installs_expected(:cook, age), do: 30 * (1 + 0.12 * (365 - age) / 365) * (1 - 0.35 * after_release(6, age))

  defp installs_expected(:budget, age) do
    95 * (1 + 0.20 * (365 - age) / 365) * (1 + 0.28 * ramp(50 - age)) * (1 + 0.03 * ramp(20 - age))
  end

  # 1 from the release day on (age <= release age), 0 before.
  defp after_release(release_age, age), do: if(age <= release_age, do: 1.0, else: 0.0)

  # 0 before the release day, then a three day ramp up to 1.
  defp ramp(since) when since < 0, do: 0.0
  defp ramp(since), do: min(1.0, (since + 1) / 3)

  defp country_lines(:cook, app, [paid, pack], age, date, weekday, c) do
    purchases = 22 * (1 + 0.12 * (365 - age) / 365) * weekday * c.share * (1 - 0.35 * after_release(6, age))
    refund_rate = if(age <= 6, do: 0.10, else: 0.03)

    rows = [
      line(app, date, c.country, paid, count({:cook, date, c.country, :paid}, purchases), nil),
      line(app, date, c.country, pack, count({:cook, date, c.country, :pack}, purchases * 0.05), nil)
    ]

    (rows ++ refunds(rows, {:cook, date, c.country}, refund_rate)) |> Enum.reject(&(&1.units == 0))
  end

  defp country_lines(:budget, app, [bank, sub_m, sub_y], age, date, weekday, c) do
    # Purchases and new subscriptions halve in the last nine days (the bank-sync problem); renewals are unaffected.
    dip = 1 - 0.5 * after_release(8, age)
    installs = c.installs

    rows = [
      line(app, date, c.country, bank, count({:budget, date, c.country, :bank}, installs * 0.05 * dip), nil),
      line(app, date, c.country, sub_m, count({:budget, date, c.country, :subm}, installs * 0.028 * dip), "new"),
      line(app, date, c.country, sub_y, count({:budget, date, c.country, :suby}, installs * 0.008 * dip), "new"),
      line(
        app,
        date,
        c.country,
        sub_m,
        count({:budget, date, c.country, :renm}, 5.5 * c.share * weekday * (1 + 0.1 * (365 - age) / 365)),
        "renew"
      ),
      line(
        app,
        date,
        c.country,
        sub_y,
        count({:budget, date, c.country, :reny}, 0.5 * c.share * weekday),
        "renew"
      )
    ]

    (rows ++ refunds(rows, {:budget, date, c.country}, 0.02)) |> Enum.reject(&(&1.units == 0))
  end

  defp refunds(rows, seed, rate) do
    for %{units: units} = row <- rows,
        units > 0,
        refunded = count({seed, row.sku, :refund}, units * rate),
        refunded > 0 do
      %{row | units: -refunded, refund?: true}
    end
  end

  # One line: `units` orders of one product on one day in one buyer country (negative: refunds).
  defp line(app, date, country, product, units, subscription) do
    {currency, _vat, _fx} = Map.fetch!(@countries, country)

    %{
      app_id: app.id,
      date: date,
      country: country,
      sku: product.sku,
      title: product.title,
      product_kind: product.kind,
      type: product.type,
      units: units,
      currency: currency,
      price: Money.to_decimal(Map.fetch!(product.prices, currency)),
      subscription: subscription,
      refund?: false,
      package: app.google_package_name
    }
  end

  # ------------------------------------------------------------------------------------------------ aggregation

  defp daily(lines) do
    lines
    |> Enum.group_by(&{&1.app_id, &1.date, &1.country, &1.product_kind, &1.currency})
    |> Enum.map(fn {{app_id, date, country, kind, currency}, rows} ->
      total = fn row -> Decimal.mult(row.price, row.units) end
      positive = Enum.filter(rows, &(&1.units > 0))
      negative = Enum.filter(rows, &(&1.units < 0))
      gross = positive |> Enum.map(& &1.units) |> Enum.sum()
      refunds = negative |> Enum.map(&abs(&1.units)) |> Enum.sum()

      %{
        app_id: app_id,
        report_date: date,
        country_code: country,
        platform: "android",
        kind: kind,
        proceeds_currency: "",
        customer_currency: currency,
        units: gross - refunds,
        gross_units: gross,
        refund_units: refunds,
        transactions: gross + refunds,
        proceeds: nil,
        refund_proceeds: nil,
        customer_total: rows |> Enum.map(total) |> Enum.reduce(Decimal.new(0), &Decimal.add/2)
      }
    end)
    |> Enum.sort_by(&{&1.report_date, &1.app_id, &1.country_code, &1.kind, &1.customer_currency})
  end

  # ------------------------------------------------------------------------------------------------ install statistics

  defp engagement_rows(%{key: key, app: app, age: age, date: date, countries: countries}) do
    per_country =
      for c <- countries do
        installs = stochastic({key, date, c.country, :install_user}, c.installs)
        uninstall_rate = uninstall_rate(key, age) * noise({key, date, c.country, :un}, 0.08)

        %{
          country: c.country,
          install_user: installs,
          uninstall_user: stochastic({key, date, c.country, :uninstall_user}, installs * uninstall_rate),
          install_device: stochastic({key, date, c.country, :install_device}, installs * 1.12),
          uninstall_device: stochastic({key, date, c.country, :uninstall_device}, installs * uninstall_rate * 1.1),
          update_device: stochastic({key, date, c.country, :update_device}, installs * 3.2),
          active_device: active_devices(key, age, c.share)
        }
      end

    measures = ~w(install_user uninstall_user install_device uninstall_device update_device active_device)a

    overview =
      for measure <- measures do
        eng(app, date, "overview", nil, measure, per_country |> Enum.map(&Map.fetch!(&1, measure)) |> Enum.sum())
      end

    by_country =
      for c <- per_country, measure <- measures do
        eng(app, date, "country", c.country, measure, Map.fetch!(c, measure))
      end

    overview ++ by_country
  end

  # Share of installing users that uninstall again on a day; rises after Kochbuch Pro 5.2.1 (6 days ago).
  defp uninstall_rate(:cook, age), do: 0.30 * (1 + 0.40 * after_release(6, age))
  defp uninstall_rate(:budget, _age), do: 0.42

  # Active devices are a snapshot of one day (a stock, not a flow).
  defp active_devices(:cook, age, share), do: round((2400 + 3 * (365 - age)) * share)
  defp active_devices(:budget, age, share), do: round((6800 + 9 * (365 - age)) * share)

  defp eng(app, date, source_type, territory, measure, count) do
    %{
      app_id: app.id,
      date: date,
      measure: Atom.to_string(measure),
      source_type: source_type,
      territory: territory,
      count: count
    }
  end

  # ------------------------------------------------------------------------------------------------ earnings report

  defp finance(lines, apps, today) do
    closed_before = Date.beginning_of_month(today)

    app_by_id =
      apps
      |> Enum.filter(fn {_key, app} -> is_binary(Map.get(app, :google_package_name)) end)
      |> Map.new(fn {key, app} -> {app.id, {key, app}} end)

    lines
    |> Enum.filter(&(Date.compare(Date.beginning_of_month(&1.date), closed_before) == :lt))
    |> Enum.group_by(&{Calendar.strftime(&1.date, "%Y-%m"), &1.app_id, &1.country})
    |> Enum.flat_map(fn {{month, app_id, country}, rows} ->
      {_key, app} = Map.fetch!(app_by_id, app_id)
      {currency, vat, fx} = Map.fetch!(@countries, country)
      charges = merchant(rows, fx, &(&1.units > 0))
      refunds = merchant(rows, fx, &(&1.units < 0))
      units = fn pred -> rows |> Enum.filter(pred) |> Enum.map(& &1.units) |> Enum.sum() end
      net = Decimal.add(charges, refunds)
      fee = net |> Decimal.mult(Decimal.from_float(-0.15)) |> Decimal.round(2)
      tax = net |> Decimal.mult(Decimal.from_float(-vat / (1 + vat))) |> Decimal.round(2)
      first = hd(rows)

      [
        {"Charge", units.(&(&1.units > 0)), charges},
        {"Charge refund", units.(&(&1.units < 0)), refunds},
        {"Google fee", 0, fee},
        {"Tax", 0, tax}
      ]
      |> Enum.reject(fn {_type, quantity, amount} -> quantity == 0 and Decimal.eq?(amount, 0) end)
      |> Enum.map(fn {type, quantity, amount} ->
        %{
          month: month,
          app_id: app_id,
          package: app.google_package_name,
          title: first.title,
          sku: first.sku,
          country: country,
          buyer_currency: currency,
          type: type,
          quantity: quantity,
          amount: amount
        }
      end)
    end)
    |> Enum.sort_by(&{&1.month, &1.app_id, &1.country, &1.type})
  end

  # Sum of price x units in the merchant currency (the factor is invented for the sample data).
  defp merchant(rows, fx, pred) do
    rows
    |> Enum.filter(pred)
    |> Enum.map(fn row -> row.price |> Decimal.mult(row.units) |> Decimal.mult(Decimal.from_float(fx)) end)
    |> Enum.reduce(Decimal.new(0), &Decimal.add/2)
    |> Decimal.round(2)
  end

  # ------------------------------------------------------------------------------------------------ deterministic noise

  defp uniform(term), do: :erlang.phash2(term, 1_000_000) / 1_000_000
  defp noise(term, amplitude), do: 1 + (uniform(term) - 0.5) * 2 * amplitude

  defp stochastic(_term, value) when value <= 0, do: 0

  defp stochastic(term, value) do
    base = trunc(value)
    if uniform({term, :round}) < value - base, do: base + 1, else: base
  end

  defp count(term, value), do: stochastic(term, value * noise({term, :n}, 0.08))
end
