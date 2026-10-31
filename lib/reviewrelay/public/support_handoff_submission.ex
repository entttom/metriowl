defmodule ReviewRelay.Public.SupportHandoffSubmission do
  @moduledoc "Table `support_handoff_submissions` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Public,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "support_handoff_submissions"
    repo ReviewRelay.Repo

    references do
      reference :handoff, on_delete: :delete, index?: false
    end
  end

  field_policies do
    # Security review finding 10: secret columns only for the system actor and tenant admins.
    field_policy [:email_encrypted] do
      authorize_if ReviewRelay.Policies.Checks.SystemActor
      authorize_if ReviewRelay.Policies.Checks.TenantAdmin
    end

    field_policy :* do
      authorize_if always()
    end
  end

  actions do
    defaults [:read, :destroy, create: :*, update: :*]
  end

  policies do
    bypass ReviewRelay.Policies.Checks.SystemActor do
      authorize_if always()
    end

    policy action_type(:read) do
      forbid_unless ReviewRelay.Policies.Checks.TenantMember
      authorize_if {ReviewRelay.Public.Checks.RelatedAppAccessible, path: [:handoff, :review]}
    end

    # Written only by the public endpoints, the worker and the ingest/sync code (system actor).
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

    attribute :handoff_id, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :email_encrypted, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      sensitive?: true,
      public?: true

    attribute :details, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :device, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :app_version, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :attachment_path, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :attachment_name, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :attachment_content_type, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :submitted_at, :utc_datetime_usec, allow_nil?: false, public?: true
  end

  relationships do
    belongs_to :handoff, ReviewRelay.Public.SupportHandoff,
      source_attribute: :handoff_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true
  end
end
