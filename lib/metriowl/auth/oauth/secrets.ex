defmodule MetriOwl.Auth.OAuth.Secrets do
  @moduledoc """
  Secrets of the OAuth server of the MCP endpoint: opaque random values with a fixed prefix. Only their sha256 is
  stored (like API tokens); the values carry 256 bits of randomness, so a database copy alone gives no access.

  The successor pair of a rotated refresh token is sealed (AES-256-GCM) with a key derived from the superseded
  token and the server's session secret: only the server can read it, and only when the old token is presented.
  """

  @access_prefix "mo_mcp_at_"
  @refresh_prefix "mo_mcp_rt_"
  @code_prefix "mo_mcp_ac_"
  @client_prefix "mo_mcp_client_"
  # Device sessions of the mobile apps: own prefixes, so the REST API and the MCP endpoint tell them apart.
  @device_access_prefix "mo_app_at_"
  @device_refresh_prefix "mo_app_rt_"
  @device_code_prefix "mo_app_ac_"
  @successor_info "metriowl-mcp-refresh-successor-v1:"

  # RFC 7636: verifier 43–128 unreserved characters; an S256 challenge is base64url of 32 bytes (43 characters).
  @verifier ~r/^[A-Za-z0-9\-._~]{43,128}$/
  @challenge ~r/^[A-Za-z0-9\-_]{43}$/

  def access_token, do: @access_prefix <> MetriOwl.Crypto.random_token(32)
  def refresh_token, do: @refresh_prefix <> MetriOwl.Crypto.random_token(32)
  def authorization_code, do: @code_prefix <> MetriOwl.Crypto.random_token(32)

  @doc "Token pair and code of a device session (`kind` \"device\")."
  def access_token("device"), do: @device_access_prefix <> MetriOwl.Crypto.random_token(32)
  def access_token(_), do: access_token()
  def refresh_token("device"), do: @device_refresh_prefix <> MetriOwl.Crypto.random_token(32)
  def refresh_token(_), do: refresh_token()
  def authorization_code("device"), do: @device_code_prefix <> MetriOwl.Crypto.random_token(32)
  def authorization_code(_), do: authorization_code()

  @doc "True for strings shaped like an access token of a device session."
  def device_access_token?(value) when is_binary(value),
    do: String.starts_with?(value, @device_access_prefix) and byte_size(value) in 40..200

  def device_access_token?(_), do: false
  def client_id, do: @client_prefix <> Base.encode16(:crypto.strong_rand_bytes(16), case: :lower)

  @doc "True for strings shaped like an access token of this server (cheap pre-check before a lookup)."
  def access_token?(value) when is_binary(value),
    do: String.starts_with?(value, @access_prefix) and byte_size(value) in 40..200

  def access_token?(_), do: false

  def hash(value) when is_binary(value), do: MetriOwl.Crypto.sha256_hex(value)

  def valid_challenge?(value) when is_binary(value), do: Regex.match?(@challenge, value)
  def valid_challenge?(_), do: false

  @doc "PKCE S256 check in constant time."
  def pkce_ok?(verifier, challenge) when is_binary(verifier) and is_binary(challenge) do
    Regex.match?(@verifier, verifier) and
      MetriOwl.Crypto.secure_compare(
        Base.url_encode64(:crypto.hash(:sha256, verifier), padding: false),
        challenge
      )
  end

  def pkce_ok?(_, _), do: false

  @doc "Seals the next `{access, refresh}` pair under a key derived from the superseded refresh token."
  def seal_successor(old_refresh, {access, refresh}) do
    iv = :crypto.strong_rand_bytes(12)
    plain = Jason.encode!([access, refresh])
    {cipher, tag} = :crypto.crypto_one_time_aead(:aes_256_gcm, successor_key(old_refresh), iv, plain, "", true)
    Base.url_encode64(iv <> tag <> cipher, padding: false)
  end

  @doc "Opens a sealed successor pair; nil when it is missing, tampered with or sealed under another token."
  def open_successor(_old_refresh, nil), do: nil

  def open_successor(old_refresh, sealed) when is_binary(sealed) do
    with {:ok, <<iv::binary-size(12), tag::binary-size(16), cipher::binary>>} <-
           Base.url_decode64(sealed, padding: false),
         plain when is_binary(plain) <-
           :crypto.crypto_one_time_aead(:aes_256_gcm, successor_key(old_refresh), iv, cipher, "", tag, false),
         {:ok, [access, refresh]} when is_binary(access) and is_binary(refresh) <- Jason.decode(plain) do
      {access, refresh}
    else
      _ -> nil
    end
  end

  defp successor_key(old_refresh),
    do: :crypto.mac(:hmac, :sha256, MetriOwl.Crypto.session_secret(), @successor_info <> old_refresh)
end
