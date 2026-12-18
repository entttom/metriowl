defmodule MetriOwl.Reviews.AppRepository do
  @moduledoc """
  Table `app_repositories`: the GitHub repositories of an app (change `add-multiple-github-repos`). An app may have
  up to `MetriOwl.Reviews.Repositories.max_per_app/0` repositories, each `owner/name` once, with a role (`app`,
  `server`, `database`, `website`, `other`), an optional label and an optional Personal Access Token.

  Exactly one repository of an app with repositories is the default (`is_default`): it is preselected when an issue
  is created and is what the API calls `githubRepo`. The rule is kept by `MetriOwl.Reviews.Repositories` inside one
  transaction; the partial unique index `app_repositories_default_unique` is the last line of defence.

  * Read: tenant members with access to the app. The token column only for tenant admins and the system actor.
  * Write: tenant admins with access to the app.
  """
  use Ash.Resource,
    otp_app: :metriowl,
    domain: MetriOwl.Reviews,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  @roles ~w(app server database website other)

  @doc "The allowed roles, in display order."
  def roles, do: @roles

  postgres do
    table "app_repositories"
    repo MetriOwl.Repo

    migration_defaults id: "fragment(\"gen_random_uuid()::text\")"

    references do
      reference :app, on_delete: :delete, index?: false
    end

    check_constraints do
      check_constraint :role, "app_repositories_role_check",
        check: "role IN('app','server','database','website','other')",
        message: "is invalid"
    end

    custom_indexes do
      index ["app_id"],
        name: "app_repositories_default_unique",
        unique: true,
        where: "is_default"
    end

    identity_index_names app_repositories_app_repo_unique: "app_repositories_app_repo_unique"
  end

  field_policies do
    field_policy [:token_encrypted] do
      authorize_if MetriOwl.Policies.Checks.SystemActor
      authorize_if MetriOwl.Policies.Checks.TenantAdmin
    end

    field_policy :* do
      authorize_if always()
    end
  end

  actions do
    defaults [:read, :destroy]

    create :create do
      primary? true
      accept [:app_id, :repo, :role, :label, :token_encrypted, :is_default, :position]
    end

    update :update do
      primary? true
      accept [:repo, :role, :label, :token_encrypted, :is_default, :position]
    end
  end

  policies do
    bypass MetriOwl.Policies.Checks.SystemActor do
      authorize_if always()
    end

    policy action_type(:read) do
      forbid_unless MetriOwl.Policies.Checks.TenantMember
      authorize_if {MetriOwl.Policies.Checks.AccessibleApp, attribute: :app_id}
    end

    policy action_type([:create, :update, :destroy]) do
      forbid_unless MetriOwl.Policies.Checks.TenantAdmin
      authorize_if {MetriOwl.Policies.Checks.AccessibleApp, attribute: :app_id}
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
    attribute :repo, :string, allow_nil?: false, constraints: [max_length: 200, trim?: true], public?: true
    attribute :role, :string, allow_nil?: false, default: "app", public?: true
    attribute :label, :string, allow_nil?: true, constraints: [max_length: 60, trim?: true], public?: true

    attribute :token_encrypted, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      sensitive?: true,
      public?: true

    attribute :is_default, :boolean, allow_nil?: false, default: false, public?: true
    attribute :position, :integer, allow_nil?: false, default: 0, public?: true
    create_timestamp :created_at, writable?: true, public?: true
    update_timestamp :updated_at, writable?: true, public?: true
  end

  relationships do
    belongs_to :app, MetriOwl.Reviews.App,
      source_attribute: :app_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true
  end

  identities do
    identity :app_repositories_app_repo_unique, [:app_id, :repo]
  end
end
