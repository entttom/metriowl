defmodule ReviewRelay.Sales.ExchangeRate do
  @moduledoc """
  Server-wide table `exchange_rates` (public schema, not a tenant table): ECB euro foreign exchange reference rates.

  One row per publication day and currency: `rate` is the number of units of `currency` per 1 EUR, exactly as
  published by the European Central Bank (no rows on weekends and TARGET holidays, no row for EUR itself). Written
  only by `ReviewRelay.Sales.FX.Fetch` (system actor, idempotent upsert); read through `ReviewRelay.Sales.FX`.

  Policies: reference data, so any actor may read; only the system actor writes.
  """
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Sales,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "exchange_rates"
    repo ReviewRelay.Repo

    migration_types rate: {:decimal, 18, 8}

    custom_indexes do
      index [:currency, :date], name: "exchange_rates_currency_date_idx"
    end
  end

  actions do
    defaults [:read, :destroy]

    create :upsert do
      description "Idempotent write: inserts the rate of a day and currency or replaces the stored one."
      accept [:date, :currency, :rate]
      upsert? true
      upsert_fields [:rate, :updated_at]
    end
  end

  policies do
    bypass ReviewRelay.Policies.Checks.SystemActor do
      authorize_if always()
    end

    policy action_type(:read) do
      authorize_if always()
    end

    policy action_type([:create, :update, :destroy]) do
      forbid_if always()
    end
  end

  validations do
    validate match(:currency, ~r/\A[A-Z]{3}\z/)
    validate compare(:rate, greater_than: 0)
  end

  attributes do
    attribute :date, :date, primary_key?: true, allow_nil?: false, public?: true

    attribute :currency, :string,
      primary_key?: true,
      allow_nil?: false,
      constraints: [allow_empty?: false, trim?: true],
      public?: true

    attribute :rate, :decimal, allow_nil?: false, public?: true

    create_timestamp :created_at, writable?: true, public?: true
    update_timestamp :updated_at, writable?: true, public?: true
  end
end
