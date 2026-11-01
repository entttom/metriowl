defmodule ReviewRelay.Control.DemoEvent do
  @moduledoc """
  Table `demo_events` (demo mode only): what a demo visitor did, for the statistics page.

    * `kind` – `page` (a page view, `name` = path without ids) or `action` (a LiveView event, `name` = event name)
    * `occurred_at`
  """
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Control,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "demo_events"
    repo ReviewRelay.Repo

    references do
      reference :visit, on_delete: :delete
    end

    custom_indexes do
      index ["visit_id", "occurred_at"], name: "demo_events_visit_idx"
      index ["occurred_at"], name: "demo_events_occurred_idx"
    end
  end

  actions do
    defaults [:read, :destroy, create: :*]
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
    attribute :kind, :string, allow_nil?: false, public?: true
    attribute :name, :string, allow_nil?: false, public?: true
    attribute :occurred_at, :utc_datetime_usec, allow_nil?: false, public?: true
  end

  relationships do
    belongs_to :visit, ReviewRelay.Control.DemoVisit,
      allow_nil?: false,
      attribute_type: :uuid,
      attribute_writable?: true,
      public?: true
  end
end
