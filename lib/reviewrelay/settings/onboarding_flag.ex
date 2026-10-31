defmodule ReviewRelay.Settings.OnboardingFlag do
  @moduledoc "Table `onboarding_flags` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Settings,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "onboarding_flags"
    repo ReviewRelay.Repo

    references do
      reference :actor_user, on_delete: :nilify, index?: false
      reference :user, on_delete: :delete, index?: false
    end

    custom_indexes do
      index ["COALESCE(user_id,'')", "flag"], name: "onboarding_flags_unique", unique: true
    end
  end

  actions do
    defaults [:read, :destroy, create: :*, update: :*]
  end

  # Real rules (Settings area): members read; tenant-wide decisions are admin-only, personal flags
  # (welcome_dismissed, redirected) may be created by the user for themselves.
  policies do
    bypass ReviewRelay.Policies.Checks.SystemActor do
      authorize_if always()
    end

    policy action_type(:read) do
      authorize_if ReviewRelay.Policies.Checks.TenantMember
    end

    policy action_type(:create) do
      authorize_if ReviewRelay.Policies.Checks.TenantAdmin
      authorize_if ReviewRelay.Settings.Checks.OwnOnboardingFlag
    end

    policy action_type([:update, :destroy]) do
      authorize_if ReviewRelay.Policies.Checks.TenantAdmin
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

    attribute :user_id, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :flag, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :actor_user_id, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    create_timestamp :created_at, writable?: true, public?: true
  end

  relationships do
    belongs_to :actor_user, ReviewRelay.Accounts.User,
      source_attribute: :actor_user_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true

    belongs_to :user, ReviewRelay.Accounts.User,
      source_attribute: :user_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true
  end
end
