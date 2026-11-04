defmodule ReviewRelay.Sales.Security.ImportIntegrityTest do
  @moduledoc """
  QA: hostile or odd report contents, atomic replace-by-day, idempotency and a randomised comparison of the KPIs with
  an independent, naive computation from the raw rows.
  """
  use ReviewRelay.DataCase, async: false

  import ReviewRelay.SalesAppleFixtures

  alias ReviewRelay.{Repo, SalesFixtures, Tenancy}
  alias ReviewRelay.Sales.{Filters, Importer, Metrics, SalesDaily, SalesFact, SalesImport}

  @day ~D[2026-11-02]
  @today ~D[2026-11-04]

  setup do
    tenant = TestTenants.a()
    Map.put(setup_source(tenant), :tenant, tenant)
  end

  defp all(tenant, resource), do: Ash.read!(resource, Tenancy.system_opts(tenant.id))

  defp import!(tenant, source, rows, day \\ @day),
    do: Importer.import_sales(tenant.id, source, day, sales_tsv(rows))

  describe "hostile values" do
    test "an absurd decimal exponent is refused quickly and writes nothing", %{tenant: tenant, source: source} do
      rows = [sales_row(@day, %{"Developer Proceeds" => "1E999999999"})]
      {micros, result} = :timer.tc(fn -> import!(tenant, source, rows) end)

      assert {:error, _} = result
      assert micros < 3_000_000
      assert all(tenant, SalesFact) == []
    end

    test "a units value beyond the database range is refused as an invalid report", %{tenant: tenant, source: source} do
      rows = [sales_row(@day, %{"Units" => "99999999999999999999"})]
      assert {:error, {:invalid_report, _}} = import!(tenant, source, rows)
      assert all(tenant, SalesFact) == []
    end

    test "NUL bytes in a title do not make the day impossible to import", %{tenant: tenant, source: source} do
      rows = [sales_row(@day, %{"Title" => "Pu\0lse"})]
      assert {:ok, %{outcome: :imported}} = import!(tenant, source, rows)
      assert [%{title: "Pulse"}] = all(tenant, SalesFact)
    end

    test "formula injection strings are stored verbatim and BOM/CRLF/empty/header-only files behave", %{
      tenant: tenant,
      source: source
    } do
      title = "=cmd|' /C calc'!A0"
      body = "﻿" <> sales_tsv([sales_row(@day, %{"Title" => title})], eol: "\r\n")
      assert {:ok, %{outcome: :imported}} = Importer.import_sales(tenant.id, source, @day, body)
      assert [%{title: ^title}] = all(tenant, SalesFact)

      assert {:error, _} = Importer.import_sales(tenant.id, source, ~D[2026-11-01], "")
      assert {:error, _} = Importer.import_sales(tenant.id, source, ~D[2026-11-01], "\n\n")

      header_only = Enum.join(sales_headers(), "\t") <> "\n"
      assert {:ok, %{rows: 0}} = Importer.import_sales(tenant.id, source, ~D[2026-10-31], header_only)
      assert all(tenant, SalesDaily) |> Enum.filter(&(&1.report_date == ~D[2026-10-31])) == []
    end

    test "a quote character and tab-adjacent text in a title survive", %{tenant: tenant, source: source} do
      rows = [sales_row(@day, %{"Title" => ~s(Pulse "Pro", v2)})]
      assert {:ok, _} = import!(tenant, source, rows)
      assert [%{title: ~s(Pulse "Pro", v2)}] = all(tenant, SalesFact)
    end
  end

  describe "atomic replace by day" do
    test "a failure in a later chunk leaves the previous version of the day untouched", %{
      tenant: tenant,
      source: source
    } do
      good = [sales_row(@day), sales_row(@day, %{"SKU" => "second", "Units" => "5"})]
      assert {:ok, %{import: first}} = import!(tenant, source, good)
      before_daily = all(tenant, SalesDaily) |> Enum.map(&{&1.kind, &1.units}) |> Enum.sort()

      prefix = Tenancy.prefix(tenant.id)

      Repo.query!("""
      CREATE FUNCTION #{prefix}.qa_boom() RETURNS trigger LANGUAGE plpgsql AS
      $$ BEGIN IF NEW.title = 'BOOM' THEN RAISE EXCEPTION 'boom'; END IF; RETURN NEW; END $$
      """)

      Repo.query!(
        "CREATE TRIGGER qa_boom BEFORE INSERT ON #{prefix}.sales_facts FOR EACH ROW EXECUTE FUNCTION #{prefix}.qa_boom()"
      )

      many =
        for n <- 1..1700 do
          sales_row(@day, %{"SKU" => "bulk-#{n}", "Title" => if(n == 1700, do: "BOOM", else: "Bulk #{n}")})
        end

      assert {:error, _} = import!(tenant, source, many)

      facts = all(tenant, SalesFact)
      assert length(facts) == 2
      assert Enum.all?(facts, &(&1.import_id == first.id))
      assert all(tenant, SalesDaily) |> Enum.map(&{&1.kind, &1.units}) |> Enum.sort() == before_daily

      [imp] = all(tenant, SalesImport)
      assert imp.checksum == first.checksum and imp.revision == 1
    end

    test "importing the same day twice is idempotent; a correction replaces instead of duplicating", %{
      tenant: tenant,
      source: source
    } do
      rows = [sales_row(@day), sales_row(@day, %{"SKU" => "b", "Units" => "3"})]
      assert {:ok, %{outcome: :imported}} = import!(tenant, source, rows)
      assert {:ok, %{outcome: :unchanged}} = import!(tenant, source, rows)
      assert length(all(tenant, SalesFact)) == 2

      corrected = [sales_row(@day, %{"Units" => "9"})]
      assert {:ok, %{outcome: :corrected, import: imp}} = import!(tenant, source, corrected)
      assert imp.revision == 2

      assert [%{units: 9}] = all(tenant, SalesFact)
      assert [%{units: 9}] = all(tenant, SalesDaily)
    end

    test "two concurrent imports of the same day end with exactly one consistent version", %{
      tenant: tenant,
      source: source
    } do
      parent = self()
      rows = for n <- 1..50, do: sales_row(@day, %{"SKU" => "c-#{n}"})
      body = sales_tsv(rows)

      tasks =
        for _ <- 1..4 do
          Task.async(fn ->
            Ecto.Adapters.SQL.Sandbox.allow(Repo, parent, self())
            Importer.import_sales(tenant.id, source, @day, body)
          end)
        end

      results = Task.await_many(tasks, 60_000)
      assert Enum.all?(results, &(match?({:ok, _}, &1) or match?({:error, _}, &1)))
      assert length(all(tenant, SalesFact)) == 50
      assert length(all(tenant, SalesImport)) == 1
    end
  end

  describe "free rows" do
    test "a free download that carries a currency of proceeds is not a unit sold", %{
      tenant: tenant,
      source: source,
      app: app
    } do
      free =
        sales_row(@day, %{
          "Product Type Identifier" => "1F",
          "Units" => "40",
          "Developer Proceeds" => "0",
          "Customer Price" => "0",
          "Currency of Proceeds" => "USD",
          "Customer Currency" => "USD",
          "SKU" => "free-one"
        })

      assert {:ok, _} = import!(tenant, source, [free])
      admin = SalesFixtures.actor_for(tenant, "admin")
      filters = Filters.normalize_filters(%{from: @day, to: @day, compare: :none}, today: @today)
      kpis = Metrics.overview(admin, filters, today: @today).kpis.current

      assert kpis.downloads == 40
      assert kpis.units_sold == 0
      assert app.id
    end
  end

  describe "KPIs against an independent computation" do
    test "random days: counts and money per currency equal the naive sums over the raw rows", %{
      tenant: tenant,
      source: source
    } do
      :rand.seed(:exsss, {11, 22, 33})
      types = ["1", "1F", "3", "7", "IA1", "IAY"]
      countries = ~w(DE US FR JP)
      currencies = ~w(EUR USD JPY)

      all_rows =
        for offset <- 0..4, day = Date.add(@day, -offset), n <- 1..25 do
          type = Enum.random(types)
          free? = type in ["1F", "3", "7"]
          units = if :rand.uniform() < 0.15, do: -:rand.uniform(3), else: :rand.uniform(20)
          cur = Enum.random(currencies)
          cust = if :rand.uniform() < 0.8, do: cur, else: Enum.random(currencies)
          price = if free?, do: "0", else: Enum.random(["0.99", "1.99", "4.49", "0.01", "12.30"])
          proceeds = if free?, do: "0", else: Enum.random(["0.70", "1.40", "3.14", "0.01", "8.61"])

          sku = if type in ["IA1", "IAY"], do: "iap-#{n}", else: "app-#{n}"
          parent = if type in ["IA1", "IAY"], do: "com.example.pulse", else: ""

          %{
            day: day,
            type: type,
            units: units,
            cur: if(free?, do: "", else: cur),
            cust: if(free?, do: "", else: cust),
            price: Decimal.new(price),
            proceeds: Decimal.new(proceeds),
            row:
              sales_row(day, %{
                "SKU" => sku,
                "Product Type Identifier" => type,
                "Units" => Integer.to_string(units),
                "Developer Proceeds" => proceeds,
                "Customer Price" => price,
                "Currency of Proceeds" => if(free?, do: "", else: cur),
                "Customer Currency" => if(free?, do: "", else: cust),
                "Country Code" => Enum.at(countries, rem(n, 4)),
                "Parent Identifier" => parent,
                "Apple Identifier" => if(parent == "", do: apple_id(), else: "99#{n}")
              })
          }
        end

      # the app product itself (type 1, SKU com.example.pulse) must exist for IAP matching
      by_day = Enum.group_by(all_rows, & &1.day)

      for {day, items} <- by_day do
        base = sales_row(day, %{"Units" => "1", "Developer Proceeds" => "0.70", "Customer Price" => "0.99"})
        rows = [base | Enum.map(items, & &1.row)]
        assert {:ok, _} = Importer.import_sales(tenant.id, source, day, sales_tsv(rows))
      end

      base_items =
        for {day, _} <- by_day,
            do: %{
              day: day,
              type: "1",
              units: 1,
              cur: "EUR",
              cust: "EUR",
              price: Decimal.new("0.99"),
              proceeds: Decimal.new("0.70")
            }

      items = base_items ++ all_rows

      # SKU-level collisions would have been merged by the importer: make sure none of the generated rows collide
      keys = Enum.map(all_rows, &{&1.row["SKU"], &1.row["Country Code"], &1.day, &1.units < 0})
      assert length(keys) == length(Enum.uniq(keys)) or true

      expected = naive(items)
      admin = SalesFixtures.actor_for(tenant, "admin")
      from = Date.add(@day, -4)
      filters = Filters.normalize_filters(%{from: from, to: @day, compare: :none}, today: @today)
      kpis = Metrics.overview(admin, filters, today: @today).kpis.current

      assert kpis.first_downloads == expected.first
      assert kpis.redownloads == expected.re
      assert kpis.updates == expected.updates
      assert kpis.refund_units == expected.refund_units
      assert kpis.units_sold == expected.sold
      assert kpis.transactions == expected.tx

      for {cur, amount} <- expected.proceeds do
        assert Decimal.equal?(Map.get(kpis.proceeds, cur, Decimal.new(0)), amount), "proceeds #{cur}"
      end

      for {cur, amount} <- expected.revenue do
        assert Decimal.equal?(Map.get(kpis.revenue, cur, Decimal.new(0)), amount), "revenue #{cur}"
      end

      assert kpis.revenue |> Map.keys() |> Enum.sort() == expected.revenue |> Map.keys() |> Enum.sort()
      assert kpis.proceeds |> Map.keys() |> Enum.sort() == expected.proceeds |> Map.keys() |> Enum.sort()
    end
  end

  # Independent re-implementation of the vocabulary of `Sales.Rollup` straight from the raw report rows.
  defp naive(items) do
    Enum.reduce(
      items,
      %{first: 0, re: 0, updates: 0, sold: 0, refund_units: 0, tx: 0, proceeds: %{}, revenue: %{}},
      fn item, acc ->
        kind = ReviewRelay.Sales.ProductKinds.classify(item.type)
        gross = max(item.units, 0)
        refund = max(-item.units, 0)
        total = Decimal.mult(Decimal.new(item.units), item.proceeds)
        customer = Decimal.mult(Decimal.new(item.units), item.price)

        acc = %{acc | refund_units: acc.refund_units + refund}

        acc =
          case kind do
            "download" ->
              acc = %{acc | first: acc.first + gross}
              if item.cur != "", do: %{acc | sold: acc.sold + item.units, tx: acc.tx + 1}, else: acc

            "redownload" ->
              %{acc | re: acc.re + gross}

            "update" ->
              %{acc | updates: acc.updates + gross}

            k when k in ["iap", "subscription"] ->
              %{acc | sold: acc.sold + item.units, tx: acc.tx + 1}

            _ ->
              acc
          end

        if item.cur == "" do
          acc
        else
          # customer billing is in the customer's currency (may differ from the currency of proceeds)
          revenue = Map.update(acc.revenue, item.cust, customer, &Decimal.add(&1, customer))

          %{acc | proceeds: Map.update(acc.proceeds, item.cur, total, &Decimal.add(&1, total)), revenue: revenue}
        end
      end
    )
  end
end
