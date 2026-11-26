defmodule MetriOwl.ProductAnalytics.DailySalt do
  @moduledoc """
  Table `pa_daily_salts`: one random salt per app and UTC day for the daily user hash
  (`MetriOwl.ProductAnalytics.UserHash`). Salts are deleted two days after their day by the maintenance job (and at
  once when an admin switches the hash off); without the salt a hash can no longer be recomputed from an IP address
  and User-Agent. System only – never shown, exported or read by users.
  """
  use Ash.Resource,
    otp_app: :metriowl,
    domain: MetriOwl.ProductAnalytics,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "pa_daily_salts"
    repo MetriOwl.Repo

    migration_defaults id: "fragment(\"gen_random_uuid()::text\")"

    references do
      reference :app, on_delete: :delete, index?: false
    end

    identity_index_names pa_daily_salts_unique: "pa_daily_salts_unique"
  end

  actions do
    defaults [:read, :destroy, create: :*, update: :*]
  end

  policies do
    bypass MetriOwl.Policies.Checks.SystemActor do
      authorize_if always()
    end

    policy always() do
      forbid_if always()
    end
  end

  multitenancy do
    strategy :context
  end

  attributes do
    attribute :id, :string,
      primary_key?: true,
      allow_nil?: false,
      default: &Ash.UUID.generate/0,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :app_id, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :day, :date, allow_nil?: false, public?: true
    attribute :salt, :binary, allow_nil?: false, public?: true
  end

  relationships do
    belongs_to :app, MetriOwl.Reviews.App,
      source_attribute: :app_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true
  end

  identities do
    identity :pa_daily_salts_unique, [:app_id, :day]
  end
end
