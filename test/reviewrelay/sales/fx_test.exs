defmodule ReviewRelay.Sales.FXTest do
  use ReviewRelay.DataCase, async: false

  alias ReviewRelay.Sales.{ExchangeRate, FX}

  defp d(value), do: Decimal.new(value)

  defp store!(rows) do
    rows =
      Enum.map(rows, fn {date, currency, rate} ->
        %{date: Date.from_iso8601!(date), currency: currency, rate: d(rate)}
      end)

    assert %Ash.BulkResult{status: :success} =
             Ash.bulk_create(rows, ExchangeRate, :upsert, actor: ReviewRelay.Actor.system(), return_errors?: true)
  end

  defp count, do: Repo.one(from(r in "exchange_rates", select: count()))

  # Thursday 2026-11-19 … Friday 2026-11-27 (weekend 21/22 without rates).
  defp seed! do
    store!([
      {"2026-11-19", "USD", "1.0400"},
      {"2026-11-19", "GBP", "0.8300"},
      {"2026-11-20", "USD", "1.0500"},
      {"2026-11-20", "GBP", "0.8400"},
      {"2026-11-20", "JPY", "160.00"},
      {"2026-11-23", "USD", "1.0600"},
      {"2026-11-23", "GBP", "0.8500"},
      {"2026-11-24", "USD", "1.0800"}
    ])
  end

  setup do
    Application.put_env(:reviewrelay, :demo_mode, false)
    on_exit(fn -> Application.put_env(:reviewrelay, :demo_mode, false) end)
  end

  describe "ExchangeRate resource" do
    test "upserts are idempotent per date and currency" do
      store!([{"2026-11-20", "USD", "1.05"}, {"2026-11-20", "GBP", "0.84"}])
      store!([{"2026-11-20", "USD", "1.05"}, {"2026-11-20", "GBP", "0.84"}])
      assert count() == 2

      store!([{"2026-11-20", "USD", "1.0512"}])
      assert count() == 2
      assert Decimal.equal?(FX.rate(FX.table(~D[2026-11-20], ~D[2026-11-20]), "USD", ~D[2026-11-20]), d("1.0512"))
    end

    test "any actor may read, only the system actor writes" do
      tenant = TestTenants.a()
      user = user_fixture(tenant, %{role: "admin"})
      actor = actor(tenant, user)
      store!([{"2026-11-20", "USD", "1.05"}])

      assert [%{currency: "USD"}] = Ash.read!(ExchangeRate, actor: actor)

      assert {:error, %Ash.Error.Forbidden{}} =
               ExchangeRate
               |> Ash.Changeset.for_create(:upsert, %{date: ~D[2026-11-21], currency: "GBP", rate: d("0.8")},
                 actor: actor
               )
               |> Ash.create()

      [row] = Ash.read!(ExchangeRate, actor: actor)
      assert {:error, %Ash.Error.Forbidden{}} = Ash.destroy(row, actor: actor)
      assert count() == 1
    end

    test "invalid currency codes and non-positive rates are rejected" do
      system = ReviewRelay.Actor.system()

      for attrs <- [
            %{date: ~D[2026-11-20], currency: "usd1", rate: d("1")},
            %{date: ~D[2026-11-20], currency: "USD", rate: d("0")}
          ] do
        assert {:error, _} = ExchangeRate |> Ash.Changeset.for_create(:upsert, attrs, actor: system) |> Ash.create()
      end
    end
  end

  describe "rate/3" do
    test "the rate of the day, else the latest earlier one (weekend), EUR always 1" do
      seed!()
      table = FX.table(~D[2026-11-20], ~D[2026-11-23])

      assert Decimal.equal?(FX.rate(table, "USD", ~D[2026-11-20]), d("1.05"))
      assert Decimal.equal?(FX.rate(table, "USD", ~D[2026-11-21]), d("1.05"))
      assert Decimal.equal?(FX.rate(table, "usd", ~D[2026-11-22]), d("1.05"))
      assert Decimal.equal?(FX.rate(table, "USD", ~D[2026-11-23]), d("1.06"))
      assert Decimal.equal?(FX.rate(table, "EUR", ~D[1990-01-01]), d("1"))
      assert FX.rate(table, "XYZ", ~D[2026-11-20]) == nil
      assert FX.rate(table, "", ~D[2026-11-20]) == nil
    end

    test "the lookback finds the last rate before the period" do
      seed!()
      # 2026-11-22 is a Sunday: the period starts without a rate of its own.
      table = FX.table(~D[2026-11-22], ~D[2026-11-22])
      assert Decimal.equal?(FX.rate(table, "GBP", ~D[2026-11-22]), d("0.84"))
    end

    test "after the newest stored day the newest rate applies; before the oldest there is none" do
      seed!()
      table = FX.table(~D[2026-12-01], ~D[2026-12-31])
      assert Decimal.equal?(FX.rate(table, "USD", ~D[2026-12-15]), d("1.08"))
      # GBP's newest rate (23rd) is within the lookback of the newest day (24th).
      assert Decimal.equal?(FX.rate(table, "GBP", ~D[2026-12-15]), d("0.85"))

      early = FX.table(~D[2026-11-01], ~D[2026-11-30])
      assert FX.rate(early, "USD", ~D[2026-11-18]) == nil
      assert Decimal.equal?(FX.rate(early, "USD", ~D[2026-11-19]), d("1.04"))
    end

    test "a currency the ECB stopped publishing has no rate long after its last day" do
      table =
        FX.from_rows([
          %{date: ~D[2022-03-01], currency: "RUB", rate: "117.3"},
          %{date: ~D[2026-11-24], currency: "USD", rate: "1.08"}
        ])

      assert Decimal.equal?(FX.rate(table, "RUB", ~D[2022-03-03]), d("117.3"))
      assert FX.rate(table, "RUB", ~D[2026-11-24]) == nil
    end

    test "an empty table has no rates except EUR" do
      table = FX.table(~D[2026-11-01], ~D[2026-11-30])
      assert FX.rate(table, "USD", ~D[2026-11-20]) == nil
      assert Decimal.equal?(FX.rate(table, "EUR", ~D[2026-11-20]), d("1"))
    end
  end

  describe "convert/5" do
    setup do
      seed!()
      %{table: FX.table(~D[2026-11-19], ~D[2026-11-24])}
    end

    test "amount / rate(from) * rate(to), rounded to 4 places", %{table: table} do
      assert {:ok, value} = FX.convert(table, d("10.50"), "USD", "EUR", ~D[2026-11-20])
      assert Decimal.equal?(value, d("10.0000"))
      assert {:ok, value} = FX.convert(table, d("100"), "EUR", "GBP", ~D[2026-11-20])
      assert Decimal.equal?(value, d("84.0000"))

      # 1 USD on 2026-11-20: 1 / 1.05 * 0.84 = 0.8
      assert {:ok, value} = FX.convert(table, d("1"), "USD", "GBP", ~D[2026-11-20])
      assert Decimal.equal?(value, d("0.8000"))

      # 1 / 1.05 = 0.952380952… → 0.9524
      assert {:ok, value} = FX.convert(table, d("1"), "USD", "EUR", ~D[2026-11-21])
      assert Decimal.to_string(value) == "0.9524"
    end

    test "the same currency passes through unchanged, even without rates", %{table: table} do
      assert {:ok, value} = FX.convert(table, d("1.23456"), "XYZ", "xyz", ~D[2026-11-20])
      assert Decimal.to_string(value) == "1.23456"
    end

    test "a missing rate on either side is an error", %{table: table} do
      assert :error = FX.convert(table, d("1"), "XYZ", "EUR", ~D[2026-11-20])
      assert :error = FX.convert(table, d("1"), "EUR", "XYZ", ~D[2026-11-20])
      assert :error = FX.convert(table, d("1"), "USD", "EUR", ~D[2026-11-01])
      assert :error = FX.convert(table, nil, "USD", "EUR", ~D[2026-11-20])
    end
  end

  describe "convert_money/4" do
    test "converts every currency with a rate, keeps the rest as leftover" do
      seed!()
      table = FX.table(~D[2026-11-20], ~D[2026-11-20])
      money = %{"USD" => d("10.50"), "GBP" => d("8.40"), "EUR" => d("1.2345"), "XYZ" => d("300")}

      assert {sum, leftover} = FX.convert_money(table, money, "EUR", ~D[2026-11-20])
      # 10 + 10 + 1.2345
      assert Decimal.equal?(sum, d("21.2345"))
      assert leftover == %{"XYZ" => d("300")}
    end

    test "rounds once at the end, not per currency" do
      table = FX.from_rows([%{date: ~D[2026-11-20], currency: "USD", rate: "3"}])
      # 1/3 + 1/3 (in USD and in a second entry via the lowercase key) would be 0.6666 when rounded per entry.
      assert {sum, %{}} = FX.convert_money(table, %{"USD" => d("1"), "usd" => d("1")}, "EUR", ~D[2026-11-20])
      assert Decimal.to_string(sum) == "0.6667"
    end

    test "empty money and an empty rate table" do
      table = FX.table(~D[2026-11-20], ~D[2026-11-20])
      assert {sum, %{}} = FX.convert_money(table, %{}, "EUR", ~D[2026-11-20])
      assert Decimal.equal?(sum, d("0"))

      assert {sum, %{"USD" => _}} = FX.convert_money(table, %{"USD" => d("5"), "EUR" => d("2")}, "EUR", ~D[2026-11-20])
      assert Decimal.equal?(sum, d("2"))
    end
  end

  describe "demo mode" do
    test "fixed rates without stored data, constant across dates" do
      Application.put_env(:reviewrelay, :demo_mode, true)
      table = FX.table(~D[2026-11-01], ~D[2026-11-30])

      for code <- ~w(USD GBP CHF JPY SEK NOK DKK PLN CZK AUD CAD BRL INR CNY KRW MXN TRY) do
        assert %Decimal{} = FX.rate(table, code, ~D[2026-11-20])
      end

      assert FX.rate(table, "USD", ~D[2000-01-01]) == FX.rate(table, "USD", ~D[2030-01-01])
      assert {:ok, %Decimal{}} = FX.convert(table, d("10"), "USD", "GBP", ~D[2026-11-20])
      assert {_sum, %{"XYZ" => _}} = FX.convert_money(table, %{"USD" => d("1"), "XYZ" => d("1")}, "EUR", ~D[2026-11-20])
      assert "EUR" in FX.currencies() and "USD" in FX.currencies()
    end
  end

  describe "currencies/0" do
    test "the ECB list while nothing is stored, else the currencies of the recent data plus EUR" do
      assert "USD" in FX.currencies() and "EUR" in FX.currencies()

      store!([{"2020-01-02", "RUB", "69.9"}, {"2026-11-20", "USD", "1.05"}, {"2026-11-20", "GBP", "0.84"}])
      assert FX.currencies() == ["EUR", "GBP", "USD"]
    end
  end
end
