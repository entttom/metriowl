defmodule ReviewRelay.Auth.WebAuthn do
  @moduledoc """
  WebAuthn building blocks shared by tenant and server passkeys (`src/lib/passkeys.ts`, `server-passkeys.ts`),
  implemented with `wax_`.

  * Relying party: origin = REVIEWRELAY_WEBAUTHN_ORIGIN, else the origin of REVIEWRELAY_BASE_URL, else the origin the
    browser addressed (forwarded headers only from trusted proxies); rpID = REVIEWRELAY_WEBAUTHN_RP_ID or the
    origin's hostname. Both are stored with the challenge.
  * User verification required, resident key preferred, attestation "none", algorithms ES256 (-7) and RS256 (-257).
  * Challenges live 5 minutes; options and responses use the JSON shapes of the WebAuthn Level 3 `toJSON()`
    (base64url fields), so the browser hook can pass them through unchanged.
  * Credential public keys (COSE maps) are stored as JSON (`{"1":2,"3":-7,"-2":{"b":"…"}}`).
  """

  @challenge_ttl_s 300
  @timeout_ms 60_000

  def challenge_ttl_ms, do: @challenge_ttl_s * 1000

  @doc "Relying party for a request origin (`https://host[:port]`)."
  def relying_party(request_origin) do
    override = ReviewRelay.Env.app_env("WEBAUTHN_ORIGIN", "") |> String.trim() |> String.trim_trailing("/")
    origin = if override != "", do: override, else: request_origin
    rp_id = ReviewRelay.Env.app_env("WEBAUTHN_RP_ID", "") |> String.trim()
    rp_id = if rp_id != "", do: rp_id, else: URI.parse(origin).host

    if is_binary(rp_id) and rp_id != "", do: {:ok, %{origin: origin, rp_id: rp_id}}, else: {:error, :rp_id_required}
  end

  @doc "Origin (`scheme://host[:port]`) of a URL such as REVIEWRELAY_BASE_URL."
  def origin_of(url) do
    uri = URI.parse(url)
    port = if uri.port && uri.port != URI.default_port(uri.scheme), do: ":#{uri.port}", else: ""
    "#{uri.scheme}://#{uri.host}#{port}"
  end

  @doc "Stable WebAuthn user handle (sha256 of a label and the account id), base64url."
  def user_handle(label, id), do: b64(:crypto.hash(:sha256, label <> id))

  # ------------------------------------------------------------------------------------------- options

  @doc "Registration options and the challenge value to store."
  def registration_options(rp, %{rp_name: rp_name, user_handle: handle, name: name, display_name: display}, existing) do
    challenge = :crypto.strong_rand_bytes(32)

    options = %{
      challenge: b64(challenge),
      rp: %{name: rp_name, id: rp.rp_id},
      user: %{id: handle, name: name, displayName: display || name},
      pubKeyCredParams: [%{alg: -7, type: "public-key"}, %{alg: -257, type: "public-key"}],
      timeout: @timeout_ms,
      attestation: "none",
      excludeCredentials: Enum.map(existing, &descriptor/1),
      authenticatorSelection: %{residentKey: "preferred", userVerification: "required", requireResidentKey: false},
      extensions: %{credProps: true}
    }

    {options, stored(challenge, rp)}
  end

  @doc "Authentication options for the given credentials and the challenge value to store."
  def authentication_options(rp, credentials) do
    challenge = :crypto.strong_rand_bytes(32)

    options = %{
      challenge: b64(challenge),
      allowCredentials: Enum.map(credentials, &descriptor/1),
      timeout: @timeout_ms,
      userVerification: "required",
      rpId: rp.rp_id
    }

    {options, stored(challenge, rp)}
  end

  @doc """
  Options for an unknown, passkey-less or blocked account that look like a real single-passkey challenge
  (anti-enumeration): the fake credential id is HMAC(session secret, "reviewrelay-passkey-decoy:" <> seed).
  """
  def decoy_options(rp, seed) do
    fake_id = "reviewrelay-passkey-decoy:#{seed}" |> ReviewRelay.Crypto.session_hmac() |> b64()

    %{
      challenge: b64(:crypto.strong_rand_bytes(32)),
      allowCredentials: [%{id: fake_id, type: "public-key", transports: ["internal", "hybrid"]}],
      timeout: @timeout_ms,
      userVerification: "required",
      rpId: rp.rp_id
    }
  end

  defp descriptor(credential) do
    base = %{id: credential.credential_id, type: "public-key"}

    case transports(credential.transports) do
      nil -> base
      list -> Map.put(base, :transports, list)
    end
  end

  defp stored(challenge, rp), do: Jason.encode!(%{challenge: b64(challenge), origin: rp.origin, rpID: rp.rp_id})

  @doc "Decodes a stored challenge value."
  def stored_challenge(json) do
    with {:ok, %{"challenge" => c, "origin" => o, "rpID" => r}} when c != "" and o != "" and r != "" <-
           Jason.decode(json || ""),
         {:ok, bytes} <- Base.url_decode64(c, padding: false) do
      {:ok, %{bytes: bytes, origin: o, rp_id: r}}
    else
      _ -> {:error, :challenge_invalid}
    end
  end

  def transports(nil), do: nil

  def transports(json) do
    case Jason.decode(json) do
      {:ok, list} when is_list(list) -> Enum.map(list, &to_string/1)
      _ -> nil
    end
  end

  # ------------------------------------------------------------------------------------------- verification

  @doc """
  Verifies a registration response. Returns
  `{:ok, %{credential_id, public_key, counter, transports}}` or `{:error, reason}`.
  """
  def verify_registration(%{bytes: bytes, origin: origin, rp_id: rp_id}, response) when is_map(response) do
    challenge =
      Wax.new_registration_challenge(
        bytes: bytes,
        origin: origin,
        rp_id: rp_id,
        user_verification: "required",
        attestation: "none",
        verify_trust_root: false,
        timeout: @challenge_ttl_s
      )

    with %{"clientDataJSON" => cdj, "attestationObject" => ao} <- response["response"],
         {:ok, client_data} <- unb64(cdj),
         {:ok, attestation} <- unb64(ao),
         {:ok, {auth_data, _}} <- Wax.register(attestation, client_data, challenge),
         %{credential_id: id, credential_public_key: key} <- auth_data.attested_credential_data do
      transports =
        case get_in(response, ["response", "transports"]) do
          list when is_list(list) -> list |> Enum.map(&to_string/1) |> Enum.take(10)
          _ -> nil
        end

      {:ok,
       %{credential_id: b64(id), public_key: encode_cose(key), counter: auth_data.sign_count, transports: transports}}
    else
      {:error, error} -> {:error, error}
      _ -> {:error, :registration_not_verified}
    end
  rescue
    _ -> {:error, :registration_not_verified}
  end

  def verify_registration(_, _), do: {:error, :registration_not_verified}

  @doc "Verifies an authentication response against a stored credential. Returns `{:ok, new_counter}`."
  def verify_authentication(%{bytes: bytes, origin: origin, rp_id: rp_id}, response, credential)
      when is_map(response) do
    with {:ok, cose} <- decode_cose(credential.public_key) do
      challenge =
        Wax.new_authentication_challenge(
          bytes: bytes,
          origin: origin,
          rp_id: rp_id,
          user_verification: "required",
          timeout: @challenge_ttl_s,
          allow_credentials: [{credential.credential_id, cose}]
        )

      with %{"clientDataJSON" => cdj, "authenticatorData" => ad, "signature" => sig} <- response["response"],
           {:ok, client_data} <- unb64(cdj),
           {:ok, auth_data} <- unb64(ad),
           {:ok, signature} <- unb64(sig),
           {:ok, verified} <- Wax.authenticate(credential.credential_id, auth_data, signature, client_data, challenge),
           :ok <- counter_ok(credential.counter || 0, verified.sign_count) do
        {:ok, verified.sign_count}
      else
        {:error, error} -> {:error, error}
        _ -> {:error, :authentication_not_verified}
      end
    end
  rescue
    _ -> {:error, :authentication_not_verified}
  end

  def verify_authentication(_, _, _), do: {:error, :authentication_not_verified}

  # Cloned-authenticator detection as in @simplewebauthn/server.
  defp counter_ok(old, new) when (new > 0 or old > 0) and new <= old, do: {:error, :counter_regression}
  defp counter_ok(_, _), do: :ok

  # ------------------------------------------------------------------------------------------- encoding

  def encode_cose(key) when is_map(key) do
    key
    |> Map.new(fn
      {k, v} when is_binary(v) -> {to_string(k), %{"b" => b64(v)}}
      {k, v} -> {to_string(k), v}
    end)
    |> Jason.encode!()
  end

  def decode_cose(json) do
    case Jason.decode(json || "") do
      {:ok, map} when is_map(map) ->
        Enum.reduce_while(map, {:ok, %{}}, fn {k, v}, {:ok, acc} ->
          with {key, ""} <- Integer.parse(k),
               {:ok, value} <- cose_value(v) do
            {:cont, {:ok, Map.put(acc, key, value)}}
          else
            _ -> {:halt, {:error, :invalid_public_key}}
          end
        end)

      _ ->
        {:error, :invalid_public_key}
    end
  end

  defp cose_value(%{"b" => encoded}), do: unb64(encoded)
  defp cose_value(value) when is_integer(value), do: {:ok, value}
  defp cose_value(_), do: :error

  def b64(bytes), do: Base.url_encode64(bytes, padding: false)

  def unb64(value) when is_binary(value) do
    value |> String.trim_trailing("=") |> Base.url_decode64(padding: false)
  end

  def unb64(_), do: :error

  @doc "Device name as stored: trimmed, at most 120 characters, nil when blank."
  def device_name(nil), do: nil

  def device_name(value) do
    case value |> to_string() |> String.trim() |> String.slice(0, 120) do
      "" -> nil
      name -> name
    end
  end
end
