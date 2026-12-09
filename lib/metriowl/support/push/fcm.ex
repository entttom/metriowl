defmodule MetriOwl.Support.Push.FCM do
  @moduledoc """
  Firebase Cloud Messaging HTTP v1 through `MetriOwl.ExternalHTTP.vendor_request/3` (HTTP/2).

  * Credential: `%{project_id, client_email, private_key, tenant_id, app_id}` (the service account; `private_key` is
    decrypted). The OAuth access token is fetched with an RS256 JWT assertion (scope `firebase.messaging`) from
    `https://oauth2.googleapis.com/token` and cached until shortly before it expires
    (`MetriOwl.Support.Push.TokenCache`); a 401 drops it and the send is repeated once.
  * `deliver/3` returns `:ok`, `:unregistered` (404 / `UNREGISTERED`: remove the token), `:rejected` (the service
    account was refused: the token request fails or the API answers 401/403), `{:retry, reason}` (429, 5xx,
    transport) or `:failed` (anything else, e.g. a malformed request; not worth repeating).
  * `check/1` verifies the service account: it fetches an access token and asks FCM to validate (not send) a message
    for a made-up token; a 400 answer means the credential is accepted.

  The text of Google's answers, the private key and the tokens are never returned, logged or stored.
  """

  alias MetriOwl.ExternalHTTP
  alias MetriOwl.Reviews.GooglePlay
  alias MetriOwl.Support.Push.TokenCache

  @scope "https://www.googleapis.com/auth/firebase.messaging"
  @api "https://fcm.googleapis.com/v1/projects"
  @fake_token String.duplicate("x", 40)

  @type notification :: %{title: String.t(), body: String.t(), data: map(), badge: non_neg_integer() | nil}
  @type result :: :ok | :unregistered | :rejected | {:retry, atom()} | :failed

  @doc "Sends a notification to a registration token."
  @spec deliver(map(), String.t(), notification()) :: result()
  def deliver(credential, token, notification), do: deliver(credential, token, notification, 0)

  defp deliver(credential, token, notification, attempt) do
    case access_token(credential) do
      {:error, :rejected} ->
        :rejected

      {:error, {:retry, _} = retry} ->
        retry

      {:ok, access} ->
        case send_message(credential, access, message(token, notification), false) do
          {:ok, %{status: 200}} ->
            :ok

          {:ok, %{status: 401}} when attempt == 0 ->
            TokenCache.drop(cache_key(credential))
            deliver(credential, token, notification, 1)

          {:ok, %{status: status} = response} ->
            interpret(status, response)

          {:error, _} ->
            {:retry, :transport}
        end
    end
  end

  defp interpret(status, response) do
    cond do
      status == 404 or error_code(response) == "UNREGISTERED" -> :unregistered
      status in [401, 403] -> :rejected
      status == 429 or status >= 500 -> {:retry, :provider_busy}
      true -> :failed
    end
  end

  @doc "Checks the service account: `:ok`, `:rejected` or `{:retry, reason}` (Google unreachable)."
  @spec check(map()) :: :ok | :rejected | {:retry, atom()}
  def check(credential) do
    case access_token(credential) do
      {:ok, access} ->
        case send_message(credential, access, message(@fake_token, %{title: "", body: "", data: %{}, badge: nil}), true) do
          {:ok, %{status: status}} when status in [401, 403] -> :rejected
          {:ok, %{status: status}} when status == 429 or status >= 500 -> {:retry, :provider_busy}
          {:ok, _} -> :ok
          {:error, _} -> {:retry, :transport}
        end

      {:error, :rejected} ->
        :rejected

      {:error, {:retry, _} = retry} ->
        retry
    end
  end

  defp message(token, %{title: title, body: body, data: data, badge: badge}) do
    data = Map.new(data, fn {k, v} -> {to_string(k), to_string(v)} end)
    data = if is_integer(badge), do: Map.put(data, "unread", Integer.to_string(badge)), else: data

    %{
      "token" => token,
      "notification" => %{"title" => title, "body" => body},
      "data" => data,
      "android" => %{"priority" => "HIGH"}
    }
  end

  defp send_message(credential, access, message, validate_only?) do
    ExternalHTTP.vendor_request(:post, "#{@api}/#{credential.project_id}/messages:send",
      http2: true,
      json: %{"message" => message, "validate_only" => validate_only?},
      label: "Google push",
      timeout: 20_000,
      max_body: 64 * 1024,
      headers: [{"authorization", "Bearer " <> access}]
    )
  end

  defp error_code(%{body: body}) when is_binary(body) and byte_size(body) <= 16 * 1024 do
    with {:ok, %{"error" => %{"details" => details}}} <- Jason.decode(body),
         true <- is_list(details) do
      Enum.find_value(details, fn
        %{"errorCode" => code} when is_binary(code) -> code
        _ -> nil
      end)
    else
      _ -> nil
    end
  end

  defp error_code(_), do: nil

  # ------------------------------------------------------------------------------------------------ OAuth

  defp cache_key(credential), do: {:fcm, credential.tenant_id, credential.app_id}

  defp access_token(credential) do
    key = cache_key(credential)
    fingerprint = TokenCache.fingerprint([credential.client_email, credential.private_key])

    case TokenCache.get(key, fingerprint) do
      nil -> fetch_token(credential, key, fingerprint)
      token -> {:ok, token}
    end
  end

  defp fetch_token(credential, key, fingerprint) do
    with {:ok, assertion} <- assertion(credential) do
      response =
        ExternalHTTP.vendor_request(:post, GooglePlay.token_url(),
          http2: true,
          form: [grant_type: "urn:ietf:params:oauth:grant-type:jwt-bearer", assertion: assertion],
          label: "Google OAuth",
          timeout: 20_000,
          max_body: 64 * 1024
        )

      case response do
        {:ok, %{status: 200, body: body}} ->
          case Jason.decode(body) do
            {:ok, %{"access_token" => token} = json} when is_binary(token) and token != "" ->
              ttl = max(min(trunc(json["expires_in"] || 3600), 3600) - 120, 60)
              {:ok, TokenCache.put(key, fingerprint, token, ttl)}

            _ ->
              {:error, :rejected}
          end

        {:ok, %{status: status}} when status == 429 or status >= 500 ->
          {:error, {:retry, :provider_busy}}

        {:ok, _} ->
          {:error, :rejected}

        {:error, _} ->
          {:error, {:retry, :transport}}
      end
    end
  end

  defp assertion(credential) do
    now = System.system_time(:second)

    claims = %{
      "scope" => @scope,
      "iss" => credential.client_email,
      "aud" => GooglePlay.token_url(),
      "iat" => now,
      "exp" => now + 3600
    }

    {_, token} =
      credential.private_key
      |> JOSE.JWK.from_pem()
      |> JOSE.JWT.sign(%{"alg" => "RS256", "typ" => "JWT"}, claims)
      |> JOSE.JWS.compact()

    {:ok, token}
  rescue
    _ -> {:error, :rejected}
  end
end
