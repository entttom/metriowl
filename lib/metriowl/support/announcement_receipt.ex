defmodule MetriOwl.Support.AnnouncementReceipt do
  @moduledoc """
  Table `support_announcement_receipts`: what one installation did with one announcement, unique per pair
  (`announcement_id`, `installation_ref`): `shown_at`, `dismissed_at`, `clicked_at`. Every timestamp is set at most once
  (the first report wins), so a kind counts once per installation however often the app reports it. A report of
  `dismissed` or `clicked` also sets `shown_at`, because the user must have seen the announcement.

  Written by the app endpoint as the system actor (`MetriOwl.Support.Announcements.receipt/4`, one atomic
  statement); members read. Deleted with the announcement and with the installation (foreign keys).
  """
  use Ash.Resource,
    otp_app: :metriowl,
    domain: MetriOwl.Support,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "support_announcement_receipts"
    repo MetriOwl.Repo

    migration_defaults id: "fragment(\"gen_random_uuid()::text\")"

    references do
      reference :app, on_delete: :delete, index?: false
      reference :announcement, on_delete: :delete, index?: false
      reference :installation, on_delete: :delete, index?: false
    end

    custom_indexes do
      index ["installation_ref"], name: "support_announcement_receipts_installation_idx"
    end

    identity_index_names support_announcement_receipts_unique: "support_announcement_receipts_unique"
  end

  actions do
    defaults [:read, :destroy, create: :*, update: :*]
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

    attribute :announcement_id, :string,
      allow_nil?: false,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :installation_ref, :string,
      allow_nil?: false,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :shown_at, :utc_datetime_usec, allow_nil?: true, public?: true
    attribute :dismissed_at, :utc_datetime_usec, allow_nil?: true, public?: true
    attribute :clicked_at, :utc_datetime_usec, allow_nil?: true, public?: true
    create_timestamp :created_at, writable?: true, public?: true
    update_timestamp :updated_at, writable?: true, public?: true
  end

  relationships do
    belongs_to :app, MetriOwl.Reviews.App,
      source_attribute: :app_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true

    belongs_to :announcement, MetriOwl.Support.Announcement,
      source_attribute: :announcement_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true

    belongs_to :installation, MetriOwl.Support.SupportInstallation,
      source_attribute: :installation_ref,
      define_attribute?: false,
      attribute_type: :string,
      public?: true
  end

  identities do
    identity :support_announcement_receipts_unique, [:announcement_id, :installation_ref]
  end
end
