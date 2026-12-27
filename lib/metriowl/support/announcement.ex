defmodule MetriOwl.Support.Announcement do
  @moduledoc """
  Table `support_announcements`: a one-time message of the team to the installations of an app (shown by the SDK at
  the next start). Behaviour: `openspec/changes/add-in-app-support/specs/support/announcements`; the logic is in
  `MetriOwl.Support.Announcements`.

  * `status`: `draft` (never delivered), `published`, `paused`, `ended`. Delivered only while `published` and inside
    the window `starts_at` .. `ends_at` (both optional).
  * `translations`: `%{"en" => %{"title" => .., "body" => ..}, "de" => ..}` (Markdown body); English is required.
  * `cta_label` / `cta_url`: optional button, the URL is `https://…` or a deep link (`myapp://…`), checked on save.
  * `targeting`: `%{"platforms", "min_version", "max_version", "languages", "countries", "flag"}`, all optional.
  * `push`: additionally send a push to installations that opted in (`push_sent_at`: once, when it was sent).
  * `image_path`: below `support/<app_id>/announcements/` in the tenant file directory.
  * `shown_count`, `dismissed_count`, `clicked_count`: the receipts (one per installation and kind) plus the reports of
    apps that load announcements without an installation id. Those are plain sums in `anonymous_shown`,
    `anonymous_dismissed` and `anonymous_clicked`; nothing says which device a report came from.

  Members with access to the app read, tenant admins write (always limited to apps they can access); the system
  actor delivers and marks the push as sent.
  """
  use Ash.Resource,
    otp_app: :metriowl,
    domain: MetriOwl.Support,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "support_announcements"
    repo MetriOwl.Repo

    migration_defaults id: "fragment(\"gen_random_uuid()::text\")",
                       status: "\"draft\"",
                       translations: "fragment(\"'{}'::jsonb\")",
                       targeting: "fragment(\"'{}'::jsonb\")",
                       push: "false",
                       anonymous_shown: "0",
                       anonymous_dismissed: "0",
                       anonymous_clicked: "0"

    references do
      reference :app, on_delete: :delete, index?: false
      reference :created_by, on_delete: :nilify, index?: false
    end

    check_constraints do
      check_constraint :status, "support_announcements_status_check",
        check: "status IN('draft','published','paused','ended')",
        message: "is invalid"
    end

    custom_indexes do
      index ["app_id", "status", "published_at"], name: "support_announcements_delivery_idx"
    end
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

    attribute :status, :string,
      allow_nil?: false,
      default: "draft",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :translations, :map, allow_nil?: false, default: %{}, public?: true
    attribute :image_path, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :cta_label, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :cta_url, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :targeting, :map, allow_nil?: false, default: %{}, public?: true
    attribute :starts_at, :utc_datetime_usec, allow_nil?: true, public?: true
    attribute :ends_at, :utc_datetime_usec, allow_nil?: true, public?: true
    attribute :published_at, :utc_datetime_usec, allow_nil?: true, public?: true
    attribute :push, :boolean, allow_nil?: false, default: false, public?: true
    attribute :push_sent_at, :utc_datetime_usec, allow_nil?: true, public?: true

    # Only ever raised by `MetriOwl.Support.Announcements.anonymous_receipt/4`.
    attribute :anonymous_shown, :integer, allow_nil?: false, default: 0, public?: true, writable?: false
    attribute :anonymous_dismissed, :integer, allow_nil?: false, default: 0, public?: true, writable?: false
    attribute :anonymous_clicked, :integer, allow_nil?: false, default: 0, public?: true, writable?: false

    attribute :created_by_id, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    create_timestamp :created_at, writable?: true, public?: true
    update_timestamp :updated_at, writable?: true, public?: true
  end

  relationships do
    belongs_to :app, MetriOwl.Reviews.App,
      source_attribute: :app_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true

    belongs_to :created_by, MetriOwl.Accounts.User,
      source_attribute: :created_by_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true

    has_many :receipts, MetriOwl.Support.AnnouncementReceipt, destination_attribute: :announcement_id, public?: true
  end

  calculations do
    calculate :shown_count, :integer, expr(installation_shown_count + anonymous_shown), public?: true
    calculate :dismissed_count, :integer, expr(installation_dismissed_count + anonymous_dismissed), public?: true
    calculate :clicked_count, :integer, expr(installation_clicked_count + anonymous_clicked), public?: true
  end

  aggregates do
    count :installation_shown_count, :receipts do
      public? true
      filter expr(not is_nil(shown_at))
    end

    count :installation_dismissed_count, :receipts do
      public? true
      filter expr(not is_nil(dismissed_at))
    end

    count :installation_clicked_count, :receipts do
      public? true
      filter expr(not is_nil(clicked_at))
    end
  end
end
