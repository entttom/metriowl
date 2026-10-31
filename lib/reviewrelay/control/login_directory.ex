defmodule ReviewRelay.Control.LoginDirectory do
  @moduledoc "Table `login_directory` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Control,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "login_directory"
    repo ReviewRelay.Repo

    references do
      reference :tenant, on_delete: :delete, index?: false
    end

    custom_indexes do
      index ["enabled"], name: "login_directory_enabled_idx"
    end

    identity_index_names login_directory_email_digest_unique: "login_directory_email_digest_unique"
  end

  actions do
    defaults [:read, :destroy, create: :*, update: :*]
  end

  policies do
    bypass ReviewRelay.Policies.Checks.SystemActor do
      authorize_if always()
    end

    policy always() do
      authorize_if ReviewRelay.Policies.Checks.ServerAdmin
    end
  end

  attributes do
    attribute :tenant_id, :string,
      primary_key?: true,
      allow_nil?: false,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :user_id, :string,
      primary_key?: true,
      allow_nil?: false,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :email_digest, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :enabled, :boolean, allow_nil?: false, default: true, public?: true
    update_timestamp :updated_at, writable?: true, public?: true
  end

  relationships do
    belongs_to :tenant, ReviewRelay.Control.Tenant,
      source_attribute: :tenant_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true
  end

  identities do
    identity :login_directory_email_digest_unique, [:email_digest]
  end
end
