defmodule MetriOwl.Support.Push.TokenCache do
  @moduledoc """
  The provider tokens of the support push (APNs JWT, FCM OAuth access token) live in the foundation cache
  `MetriOwl.PushGateway.TokenCache` under the keys `{:apns, tenant_id, app_id}` and `{:fcm, tenant_id, app_id}`. This
  module keeps the area's names for it.
  """

  alias MetriOwl.PushGateway.TokenCache

  defdelegate get(key, fingerprint), to: TokenCache
  defdelegate put(key, fingerprint, token, ttl), to: TokenCache
  defdelegate drop(key), to: TokenCache
  defdelegate fingerprint(parts), to: TokenCache
end
