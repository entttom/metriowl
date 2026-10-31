defmodule Revadra.Accounts.OidcIdentity do
  @moduledoc "Table `oidc_identities` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :revadra,
    domain: Revadra.Accounts,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "oidc_identities"
    repo Revadra.Repo

    references do
      reference :user, on_delete: :delete, index?: false
    end

    custom_indexes do
      index ["user_id"], name: "oidc_identities_user_idx"
    end

    identity_index_names oidc_identities_user_id_issuer_unique: "oidc_identities_user_id_issuer_unique",
                         oidc_identities_issuer_subject_unique: "oidc_identities_issuer_subject_unique"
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
    attribute :id, :string,
      primary_key?: true,
      allow_nil?: false,
      default: &Ash.UUID.generate/0,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :issuer, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :subject, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :user_id, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :email_at_link, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    create_timestamp :created_at, writable?: true, public?: true
    update_timestamp :updated_at, writable?: true, public?: true
  end

  relationships do
    belongs_to :user, Revadra.Accounts.User,
      source_attribute: :user_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true
  end

  identities do
    identity :oidc_identities_user_id_issuer_unique, [:user_id, :issuer]
    identity :oidc_identities_issuer_subject_unique, [:issuer, :subject]
  end
end
