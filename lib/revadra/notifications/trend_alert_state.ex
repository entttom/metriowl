defmodule Revadra.Notifications.TrendAlertState do
  @moduledoc "Table `trend_alert_state` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :revadra,
    domain: Revadra.Notifications,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "trend_alert_state"
    repo Revadra.Repo

    references do
      reference :app, on_delete: :delete, index?: false
    end

    custom_indexes do
      index ["app_id", "active", "updated_at"], name: "trend_alert_state_app_idx"
    end
  end

  actions do
    defaults [:read, :destroy, create: :*, update: :*]
  end

  policies do
    bypass Revadra.Policies.Checks.SystemActor do
      authorize_if always()
    end

    policy action_type(:read) do
      authorize_if Revadra.Policies.Checks.TenantMember
    end

    policy action_type([:create, :update, :destroy]) do
      authorize_if Revadra.Policies.Checks.TenantAdmin
    end
  end

  multitenancy do
    strategy :context
  end

  attributes do
    attribute :alert_key, :string,
      primary_key?: true,
      allow_nil?: false,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :app_id, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :active, :boolean, allow_nil?: false, default: false, public?: true
    attribute :last_sent_at, :utc_datetime_usec, allow_nil?: true, public?: true
    attribute :last_seen_at, :utc_datetime_usec, allow_nil?: false, public?: true
    update_timestamp :updated_at, writable?: true, public?: true
  end

  relationships do
    belongs_to :app, Revadra.Reviews.App,
      source_attribute: :app_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true
  end
end
