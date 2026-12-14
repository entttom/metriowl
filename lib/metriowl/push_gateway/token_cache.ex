defmodule MetriOwl.PushGateway.TokenCache do
  @moduledoc """
  In-memory cache of the short-lived provider tokens of `MetriOwl.PushGateway` (APNs JWT, FCM OAuth access token),
  one entry per cache key in `:persistent_term`. An entry is bound to a fingerprint of the credential, so replacing
  the credential invalidates it at once, and it expires on its own. Tokens are never logged or returned to callers.

  The cache key comes from the credential (`:cache_key`, e.g. `{:apns, tenant_id, app_id}` in `support`) or is
  derived from the credential itself.
  """

  @doc "The cached token for `key` when it was made for `fingerprint` and has not expired yet."
  @spec get(term(), String.t()) :: String.t() | nil
  def get(key, fingerprint) do
    case :persistent_term.get({__MODULE__, key}, nil) do
      {^fingerprint, token, expires_at} -> if System.system_time(:second) < expires_at, do: token
      _ -> nil
    end
  end

  @doc "Stores a token for `ttl` seconds."
  @spec put(term(), String.t(), String.t(), pos_integer()) :: String.t()
  def put(key, fingerprint, token, ttl) do
    :persistent_term.put({__MODULE__, key}, {fingerprint, token, System.system_time(:second) + ttl})
    token
  end

  @doc "Forgets the token of `key` (after the provider refused it)."
  @spec drop(term()) :: :ok
  def drop(key) do
    :persistent_term.erase({__MODULE__, key})
    :ok
  end

  @doc "A short fingerprint of credential parts (never reversible to the secret)."
  @spec fingerprint([String.t()]) :: String.t()
  def fingerprint(parts),
    do: :crypto.hash(:sha256, Enum.map_join(parts, <<0>>, &to_string/1)) |> Base.encode16(case: :lower)
end
