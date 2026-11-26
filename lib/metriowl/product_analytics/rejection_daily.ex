defmodule MetriOwl.ProductAnalytics.RejectionDaily do
  @moduledoc """
  Table `pa_rejections_daily`: number of rejected ingestion requests or events per UTC day, app key and reason
  (`MetriOwl.ProductAnalytics.Rejections`, flushed from memory once a minute). Contains no IP address, User-Agent or
  payload. Admins read it (settings page); written by the system only. Deleted with the raw events.
  """
  use Ash.Resource,
    otp_app: :metriowl,
    domain: MetriOwl.ProductAnalytics,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "pa_rejections_daily"
    repo MetriOwl.Repo

    migration_defaults id: "fragment(\"gen_random_uuid()::text\")"

    identity_index_names pa_rejections_daily_unique: "pa_rejections_daily_unique"
  end

  actions do
    defaults [:read, :destroy, create: :*, update: :*]
  end

  policies do
    bypass MetriOwl.Policies.Checks.SystemActor do
      authorize_if always()
    end

    policy action_type(:read) do
      authorize_if MetriOwl.Policies.Checks.TenantAdmin
    end

    policy action_type([:create, :update, :destroy]) do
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

    attribute :day, :date, allow_nil?: false, public?: true
    attribute :key_id, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :reason, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :count, :integer, allow_nil?: false, default: 0, public?: true
  end

  identities do
    identity :pa_rejections_daily_unique, [:day, :key_id, :reason]
  end
end
