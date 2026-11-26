defmodule ReviewRelay.Repo.Migrations.ExchangeRates do
  @moduledoc """
  Server-wide ECB euro reference rates (`exchange_rates`: date, currency → units of the currency per 1 EUR), used
  by `ReviewRelay.Sales.FX` for the optional conversion of sales money into one target currency. New table only, no
  SQLite counterpart.

  Generated with `mix ash_postgres.generate_migrations --name exchange_rates`.
  """

  use Ecto.Migration

  def up do
    create table(:exchange_rates, primary_key: false) do
      add :date, :date, null: false, primary_key: true
      add :currency, :text, null: false, primary_key: true
      add :rate, :decimal, null: false, precision: 18, scale: 8

      add :created_at, :utc_datetime_usec,
        null: false,
        default: fragment("(now() AT TIME ZONE 'utc')")

      add :updated_at, :utc_datetime_usec,
        null: false,
        default: fragment("(now() AT TIME ZONE 'utc')")
    end

    create index(:exchange_rates, [:currency, :date], name: "exchange_rates_currency_date_idx")
  end

  def down do
    drop_if_exists index(:exchange_rates, [:currency, :date],
                     name: "exchange_rates_currency_date_idx"
                   )

    drop table(:exchange_rates)
  end
end
