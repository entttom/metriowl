defmodule MetriOwl.Support.Attachment do
  @moduledoc """
  Table `support_attachments`: one image (JPEG or PNG, metadata removed) of a message. `path` is relative to the
  tenant's support directory (`tenant_files_dir/support/<app_id>/<uuid>.<ext>`); the file is served only by the
  attachment controller after a permission check and removed with the row (retention, deletion, privacy).

  `app_id` and `hidden` repeat the values of the message so the access policies and the shadow-ban filter work on the
  attachment itself (`hidden` additions to design.md section 2: without it an attachment of a hidden message would be
  reachable by id). Written by the app endpoints and the team reply (system actor); never updated.
  """
  use Ash.Resource,
    otp_app: :metriowl,
    primary_read_warning?: false,
    domain: MetriOwl.Support,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "support_attachments"
    repo MetriOwl.Repo

    migration_defaults id: "fragment(\"gen_random_uuid()::text\")", hidden: "false"

    references do
      reference :app, on_delete: :delete, index?: false
      reference :message, on_delete: :delete, index?: false
    end

    custom_indexes do
      index ["message_id"], name: "support_attachments_message_idx"
      index ["app_id"], name: "support_attachments_app_idx"
    end
  end

  actions do
    defaults create: :*

    read :read do
      primary? true
      argument :include_hidden, :boolean, allow_nil?: false, default: false
      prepare MetriOwl.Support.Preparations.ExcludeHidden
    end

    # Record lookup of updates and deletes must not drop hidden rows; only the system actor may call it (policy below).
    read :read_any do
      description "All rows including hidden ones; system use only."
    end

    destroy :destroy do
      primary? true
      atomic_upgrade_with :read_any
    end
  end

  policies do
    bypass MetriOwl.Policies.Checks.SystemActor do
      authorize_if always()
    end

    policy action(:read_any) do
      forbid_if always()
    end

    policy action(:read) do
      forbid_unless MetriOwl.Policies.Checks.TenantMember
      authorize_if {MetriOwl.Policies.Checks.AccessibleApp, attribute: :app_id}
    end

    policy [action(:read), MetriOwl.Support.Checks.HiddenRequested] do
      authorize_if MetriOwl.Policies.Checks.TenantAdmin
    end

    policy action(:destroy) do
      forbid_unless MetriOwl.Policies.Checks.TenantAdmin
      authorize_if {MetriOwl.Policies.Checks.AccessibleApp, attribute: :app_id}
    end

    policy action(:create) do
      forbid_unless MetriOwl.Policies.Checks.TenantEditor
      authorize_if {MetriOwl.Support.Checks.ParentApp, parent: MetriOwl.Support.Message, key: :message_id}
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
    attribute :message_id, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :path, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :content_type, :string,
      allow_nil?: false,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :bytes, :integer, allow_nil?: false, public?: true
    attribute :width, :integer, allow_nil?: true, public?: true
    attribute :height, :integer, allow_nil?: true, public?: true
    attribute :hidden, :boolean, allow_nil?: false, default: false, public?: true
    create_timestamp :created_at, writable?: true, public?: true
  end

  relationships do
    belongs_to :app, MetriOwl.Reviews.App,
      source_attribute: :app_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true

    belongs_to :message, MetriOwl.Support.Message,
      source_attribute: :message_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true
  end
end
