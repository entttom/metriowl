defmodule ReviewRelay.Control.DemoVisit do
  @moduledoc """
  Table `demo_visits` (demo mode only, `ReviewRelay.DemoMode`): one row per visitor who started a demo sandbox.
  It links the visitor's sandbox tenant (`tenant_id`, kept after the sandbox is deleted) and holds the anonymous
  statistics of the visit: no IP address, no user agent string, no cookie besides the normal session.

    * `started_at`, `last_seen_at`, `expires_at`, `ended_at` (sandbox deleted)
    * `active_seconds` – time the tab was visible (heartbeats, at most 90 s counted per heartbeat)
    * `page_views`, `actions` – counters (details in `demo_events`)
    * `referrer_host`, `utm_source`, `utm_medium`, `utm_campaign` – where the visitor came from
    * `device` (`desktop | mobile | tablet`), `locale`
  """
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Control,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "demo_visits"
    repo ReviewRelay.Repo

    custom_indexes do
      index ["started_at"], name: "demo_visits_started_idx"
      index ["expires_at"], name: "demo_visits_expires_idx", where: "ended_at IS NULL"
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
      authorize_if ReviewRelay.Policies.Checks.ServerAdmin
    end
  end

  attributes do
    uuid_primary_key :id, public?: true
    attribute :tenant_id, :string, allow_nil?: true, public?: true
    attribute :started_at, :utc_datetime_usec, allow_nil?: false, public?: true
    attribute :last_seen_at, :utc_datetime_usec, allow_nil?: false, public?: true
    attribute :expires_at, :utc_datetime_usec, allow_nil?: false, public?: true
    attribute :ended_at, :utc_datetime_usec, allow_nil?: true, public?: true
    attribute :active_seconds, :integer, allow_nil?: false, default: 0, public?: true
    attribute :page_views, :integer, allow_nil?: false, default: 0, public?: true
    attribute :actions, :integer, allow_nil?: false, default: 0, public?: true
    attribute :referrer_host, :string, allow_nil?: true, public?: true
    attribute :utm_source, :string, allow_nil?: true, public?: true
    attribute :utm_medium, :string, allow_nil?: true, public?: true
    attribute :utm_campaign, :string, allow_nil?: true, public?: true
    attribute :device, :string, allow_nil?: true, public?: true
    attribute :locale, :string, allow_nil?: true, public?: true
  end

  relationships do
    has_many :events, ReviewRelay.Control.DemoEvent, destination_attribute: :visit_id, public?: true
  end

  identities do
    identity :unique_tenant, [:tenant_id]
  end
end
