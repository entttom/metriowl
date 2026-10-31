defmodule ReviewRelay.Intelligence.FeatureRoadmapLink do
  @moduledoc "Table `feature_roadmap_links` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Intelligence,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "feature_roadmap_links"
    repo ReviewRelay.Repo

    references do
      reference :feature_request, on_delete: :delete, index?: false
    end

    check_constraints do
      check_constraint :roadmap_status, "feature_roadmap_links_roadmap_status_check_0",
        check: "roadmap_status IN('unlinked','considering','planned','in_progress','shipped','wont_fix')",
        message: "is invalid"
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
      authorize_if {ReviewRelay.Intelligence.Checks.AppAccess, path: [:feature_request]}
    end

    policy action_type([:create, :update, :destroy]) do
      authorize_if ReviewRelay.Policies.Checks.TenantAdmin
    end
  end

  multitenancy do
    strategy :context
  end

  attributes do
    attribute :feature_request_id, :string,
      primary_key?: true,
      allow_nil?: false,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :milestone, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :project_url, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :target_version, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :roadmap_status, :string,
      allow_nil?: false,
      default: "unlinked",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    update_timestamp :updated_at, writable?: true, public?: true
  end

  relationships do
    belongs_to :feature_request, ReviewRelay.Intelligence.FeatureRequest,
      source_attribute: :feature_request_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true
  end
end
