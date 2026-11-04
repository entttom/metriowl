defmodule ReviewRelay.Repo.TenantMigrations.SalesGooglePlay do
  @moduledoc """
  Google Play as a second sales source (additive, no data is lost):

  * `sales_sources`: `google_play_connection_id` (FK, nilify), `gcs_bucket`, unique `[store, gcs_bucket]`.
  * `sales_daily`: `customer_currency` joins the unique key (default `''`, so existing rows stay unique and unchanged);
    `proceeds`, `refund_proceeds` and `customer_total` become nullable (Google reports no developer proceeds; an
    unknown amount is `NULL`, never `0`). Existing values are kept, the precision `numeric(18,4)` is kept.
  * `sales_finance_lines`: `store` (default `'apple'`) and `transaction_type`.

  The new `store`/`platform`/`kind`/`measure` values need no schema change (validated in the resources, columns are text).
  The `down` migration fails if rows with `NULL` amounts exist (they cannot be represented as `NOT NULL`).
  """

  use Ecto.Migration

  def up do
    alter table(:sales_finance_lines, prefix: prefix()) do
      add :store, :text, null: false, default: "apple"
      add :transaction_type, :text
    end

    drop_if_exists unique_index(
                     :sales_daily,
                     [:source_id, :app_id, :report_date, :country_code, :platform, :kind, :proceeds_currency],
                     name: "sales_daily_unique",
                     prefix: prefix()
                   )

    alter table(:sales_daily, prefix: prefix()) do
      add :customer_currency, :text, null: false, default: ""
    end

    create unique_index(
             :sales_daily,
             [
               :source_id,
               :app_id,
               :report_date,
               :country_code,
               :platform,
               :kind,
               :proceeds_currency,
               :customer_currency
             ],
             name: "sales_daily_unique",
             prefix: prefix()
           )

    alter table(:sales_daily, prefix: prefix()) do
      modify :proceeds, :decimal, null: true, default: nil, precision: 18, scale: 4
      modify :refund_proceeds, :decimal, null: true, default: nil, precision: 18, scale: 4
      modify :customer_total, :decimal, null: true, default: nil, precision: 18, scale: 4
    end

    alter table(:sales_sources, prefix: prefix()) do
      add :google_play_connection_id,
          references(:google_play_connections,
            column: :id,
            name: "sales_sources_google_play_connection_id_fkey",
            type: :text,
            prefix: prefix(),
            on_delete: :nilify_all
          )

      add :gcs_bucket, :text
    end

    create unique_index(:sales_sources, [:store, :gcs_bucket],
             name: "sales_sources_bucket_unique",
             prefix: prefix()
           )

    create index(:sales_sources, ["google_play_connection_id"],
             name: "sales_sources_google_connection_idx",
             prefix: prefix()
           )
  end

  def down do
    drop_if_exists index(:sales_sources, ["google_play_connection_id"],
                     name: "sales_sources_google_connection_idx",
                     prefix: prefix()
                   )

    drop constraint(:sales_sources, "sales_sources_google_play_connection_id_fkey", prefix: prefix())

    drop_if_exists unique_index(:sales_sources, [:store, :gcs_bucket],
                     name: "sales_sources_bucket_unique",
                     prefix: prefix()
                   )

    alter table(:sales_sources, prefix: prefix()) do
      remove :gcs_bucket
      remove :google_play_connection_id
    end

    alter table(:sales_daily, prefix: prefix()) do
      modify :customer_total, :decimal, null: false, default: "0.0000", precision: 18, scale: 4
      modify :refund_proceeds, :decimal, null: false, default: "0.0000", precision: 18, scale: 4
      modify :proceeds, :decimal, null: false, default: "0.0000", precision: 18, scale: 4
    end

    drop_if_exists unique_index(
                     :sales_daily,
                     [
                       :source_id,
                       :app_id,
                       :report_date,
                       :country_code,
                       :platform,
                       :kind,
                       :proceeds_currency,
                       :customer_currency
                     ],
                     name: "sales_daily_unique",
                     prefix: prefix()
                   )

    alter table(:sales_daily, prefix: prefix()) do
      remove :customer_currency
    end

    create unique_index(
             :sales_daily,
             [:source_id, :app_id, :report_date, :country_code, :platform, :kind, :proceeds_currency],
             name: "sales_daily_unique",
             prefix: prefix()
           )

    alter table(:sales_finance_lines, prefix: prefix()) do
      remove :transaction_type
      remove :store
    end
  end
end
