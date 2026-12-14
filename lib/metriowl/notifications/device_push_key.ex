defmodule MetriOwl.Notifications.DevicePushKey do
  @moduledoc """
  Table `device_push_keys` (tenant schema): the sender key pair (P-256) the instance signs device push with
  (`add-mobile-app-foundation`, design.md section 9). One row (id 1), created on first use, private key encrypted
  with the tenant key (`MetriOwl.Crypto.encrypt_secret/2`). Independent of the Web Push VAPID pair: rotating that
  never touches the devices. System actor only (`MetriOwl.Notifications.DevicePush`).
  """
  use Ash.Resource,
    otp_app: :metriowl,
    domain: MetriOwl.Notifications,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "device_push_keys"
    repo MetriOwl.Repo
  end

  actions do
    defaults [:read, :destroy, create: :*, update: :*]
  end

  policies do
    bypass MetriOwl.Policies.Checks.SystemActor do
      authorize_if always()
    end

    policy always() do
      forbid_if always()
    end
  end

  multitenancy do
    strategy :context
  end

  attributes do
    attribute :id, :integer, primary_key?: true, allow_nil?: false, default: 1, public?: true
    attribute :public_key, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :private_key_encrypted, :string,
      allow_nil?: false,
      sensitive?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    create_timestamp :created_at, writable?: true, public?: true
  end
end
