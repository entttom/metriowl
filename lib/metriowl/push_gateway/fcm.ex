defmodule MetriOwl.PushGateway.FCM do
  @moduledoc """
  Firebase Cloud Messaging HTTP v1 through `MetriOwl.ExternalHTTP.vendor_request/3` (HTTP/2).

  ## Credential

  `%{project_id, client_email, private_key}` (the service account; `private_key` is the PEM text) plus an optional
  `cache_key`. The OAuth access token is fetched with an RS256 JWT assertion (scope `firebase.messaging`) from
  `https://oauth2.googleapis.com/token` and cached until shortly before it expires (`MetriOwl.PushGateway.TokenCache`,
  key `cache_key` or `{:fcm, project_id, client_email}`); a 401 drops it and the send is repeated once.

  ## Message

  A map the caller builds:

  * `data`: map of the data message (keys and values are sent as strings).
  * `notification`: `%{title, body}` for a notification message, or nil/absent for a pure data message.
  * `priority`: `:high` or `:normal` (default), sent as `android.priority`.
  * `collapse_key`: `android.collapse_key` (FCM keeps only the newest undelivered message per key).
  * `ttl`: seconds, sent as `android.ttl` (`"3600s"`).

  ## Result

  `deliver/3` and `validate/3` (FCM checks the message without sending it, `validate_only`) return
  `t:MetriOwl.PushGateway.result/0`. The text of Google's answers, the private key and the tokens are never returned,
  logged or stored.
  """

  alias MetriOwl.ExternalHTTP
  alias MetriOwl.PushGateway
  alias MetriOwl.PushGateway.TokenCache

  @scope "https://www.googleapis.com/auth/firebase.messaging"
  @token_url "https://oauth2.googleapis.com/token"
  @api "https://fcm.googleapis.com/v1/projects"

  @type credential :: %{
          required(:project_id) => String.t(),
          required(:client_email) => String.t(),
          required(:private_key) => String.t(),
          optional(:cache_key) => term(),
          optional(atom()) => term()
        }

  @type message :: %{
          optional(:data) => map(),
          optional(:notification) => %{title: String.t(), body: String.t()} | nil,
          optional(:priority) => :high | :normal,
          optional(:collapse_key) => String.t() | nil,
          optional(:ttl) => non_neg_integer() | nil
        }

  @doc "Sends `message` to a registration token."
  @spec deliver(credential(), String.t(), message()) :: PushGateway.result()
  def deliver(credential, token, message), do: run(credential, token, message, false, 0)

  @doc "Asks FCM to validate `message` for `token` without sending it (used to check a service account)."
  @spec validate(credential(), String.t(), message()) :: PushGateway.result()
  def validate(credential, token, message), do: run(credential, token, message, true, 0)

  @doc "The JSON `message` object of the FCM v1 API for a token and a message map."
  @spec build(String.t(), message()) :: map()
  def build(token, message) do
    data = Map.new(Map.get(message, :data) || %{}, fn {k, v} -> {to_string(k), to_string(v)} end)

    android =
      %{"priority" => if(Map.get(message, :priority) == :high, do: "HIGH", else: "NORMAL")}
      |> put_present("collapse_key", Map.get(message, :collapse_key))
      |> put_present("ttl", ttl(Map.get(message, :ttl)))

    base = %{"token" => token, "data" => data, "android" => android}

    case Map.get(message, :notification) do
      %{title: title, body: body} -> Map.put(base, "notification", %{"title" => title, "body" => body})
      _ -> base
    end
  end

  defp ttl(seconds) when is_integer(seconds) and seconds >= 0, do: "#{seconds}s"
  defp ttl(_), do: nil

  defp put_present(map, _key, nil), do: map
  defp put_present(map, _key, ""), do: map
  defp put_present(map, key, value), do: Map.put(map, key, value)

  defp run(credential, token, message, validate_only?, attempt) do
    case access_token(credential) do
      {:error, _} = error ->
        error

      {:error, _, _} = error ->
        error

      {:ok, access} ->
        case send_message(credential, access, build(token, message), validate_only?) do
          {:ok, %{status: 200}} ->
            :ok

          {:ok, %{status: 401}} when attempt == 0 ->
            TokenCache.drop(cache_key(credential))
            run(credential, token, message, validate_only?, 1)

          {:ok, response} ->
            interpret(response)

          {:error, _} ->
            {:error, :unavailable, :transport}
        end
    end
  end

  defp interpret(%{status: status} = response) do
    cond do
      status == 404 or error_code(response) == "UNREGISTERED" -> {:error, :gone}
      status in [401, 403] -> {:error, :rejected}
      status == 429 -> PushGateway.throttled(response[:headers])
      status >= 500 -> {:error, :unavailable}
      true -> {:error, :failed}
    end
  end

  defp send_message(credential, access, message, validate_only?) do
    ExternalHTTP.vendor_request(:post, "#{@api}/#{URI.encode(credential.project_id)}/messages:send",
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

  defp cache_key(credential),
    do: Map.get(credential, :cache_key) || {:fcm, credential.project_id, credential.client_email}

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
        ExternalHTTP.vendor_request(:post, @token_url,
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

        {:ok, %{status: 429} = response} ->
          PushGateway.throttled(response[:headers])

        {:ok, %{status: status}} when status >= 500 ->
          {:error, :unavailable}

        {:ok, _} ->
          {:error, :rejected}

        {:error, _} ->
          {:error, :unavailable, :transport}
      end
    end
  end

  defp assertion(credential) do
    now = System.system_time(:second)

    claims = %{
      "scope" => @scope,
      "iss" => credential.client_email,
      "aud" => @token_url,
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
