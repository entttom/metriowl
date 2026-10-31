defmodule ReviewRelay.Reviews.GooglePlay do
  @moduledoc """
  Google Play Developer API client (`src/lib/google-play.ts`): RS256 JWT-bearer OAuth against a fixed token endpoint
  (the uploaded `token_uri` is only validated, never requested), an in-memory token cache per tenant + connection +
  credential fingerprint, reviews import (baseline as `imported`), replies and production-track release notes.
  """

  require Ash.Query
  require Logger

  alias ReviewRelay.Reviews.{AppStore, GooglePlayConnection, Records, Review}
  alias ReviewRelay.Tenancy
  alias ReviewRelay.UserError

  @token_url "https://oauth2.googleapis.com/token"
  @accepted_token_uris [@token_url, "https://accounts.google.com/o/oauth2/token"]
  @api "https://androidpublisher.googleapis.com"
  @timeout 20_000
  @max_body 8 * 1024 * 1024

  def token_url, do: @token_url

  # --------------------------------------------------------------------------------------------- service account

  @doc """
  Validates an uploaded service-account JSON (map or JSON text). Returns `{:ok, %{client_email, private_key,
  token_uri}}` (token_uri is always Google's endpoint) or `{:error, %UserError{}}`.
  """
  def validate_service_account(input) when is_binary(input) do
    case Jason.decode(input) do
      {:ok, json} ->
        validate_service_account(json)

      _ ->
        {:error,
         UserError.new(
           "Die Google-Service-Account-Datei ist kein gültiges JSON.",
           "The Google service-account file is not valid JSON."
         )}
    end
  end

  def validate_service_account(account) when is_map(account) do
    email = account["client_email"]
    key = account["private_key"]
    token_uri = account["token_uri"]

    cond do
      Map.has_key?(account, "type") and account["type"] != "service_account" ->
        {:error,
         UserError.new(
           "Die Datei ist kein Google-Service-Account-Schlüssel (type muss \"service_account\" sein).",
           "The file is not a Google service-account key (type must be \"service_account\")."
         )}

      not (is_binary(email) and Regex.match?(~r/^[^\s@]+@[^\s@]+$/, email) and is_binary(key) and
               String.contains?(key, "PRIVATE KEY")) ->
        {:error,
         UserError.new(
           "Die Google-Service-Account-Datei ist unvollständig (client_email oder private_key fehlt).",
           "The Google service-account file is incomplete (client_email or private_key is missing)."
         )}

      Map.has_key?(account, "token_uri") and
          not (is_binary(token_uri) and String.trim(token_uri) in @accepted_token_uris) ->
        {:error,
         UserError.new(
           "token_uri muss #{@token_url} sein. Bitte die unveränderte JSON-Datei aus der Google Cloud Console verwenden.",
           "token_uri must be #{@token_url}. Please use the unmodified JSON file from the Google Cloud Console."
         )}

      true ->
        {:ok, %{client_email: email, private_key: key, token_uri: @token_url}}
    end
  end

  def validate_service_account(_),
    do:
      {:error,
       UserError.new("Die Google-Service-Account-Datei ist ungültig.", "The Google service-account file is invalid.")}

  # --------------------------------------------------------------------------------------------- token cache

  defp cache_key(tenant_id, connection_id), do: {__MODULE__, :token, tenant_id, connection_id}

  defp cached_token(tenant_id, connection_id, fingerprint) do
    case :persistent_term.get(cache_key(tenant_id, connection_id), nil) do
      %{fingerprint: ^fingerprint, token: token, expires_at: expires_at} ->
        if expires_at > System.system_time(:millisecond), do: token, else: drop_token(tenant_id, connection_id)

      nil ->
        nil

      _ ->
        drop_token(tenant_id, connection_id)
    end
  end

  defp drop_token(tenant_id, connection_id) do
    :persistent_term.erase(cache_key(tenant_id, connection_id))
    nil
  end

  defp access_token(tenant_id, connection_id) do
    case get_connection(tenant_id, connection_id) do
      %GooglePlayConnection{enabled: true} = connection ->
        fingerprint = :crypto.hash(:sha256, connection.service_account_encrypted) |> Base.encode16(case: :lower)

        case cached_token(tenant_id, connection_id, fingerprint) do
          nil -> fetch_token(tenant_id, connection, fingerprint)
          token -> {:ok, token}
        end

      _ ->
        {:error, "Google Play connection is unavailable or disabled"}
    end
  end

  defp fetch_token(tenant_id, connection, fingerprint) do
    with {:ok, json} <- decrypt(tenant_id, connection.service_account_encrypted),
         {:ok, account} <- validate_or_text(json),
         {:ok, assertion} <- assertion(account),
         {:ok, response} <- token_request(assertion) do
      store_token(tenant_id, connection.id, fingerprint, response)
    end
  end

  defp decrypt(tenant_id, encrypted) do
    case ReviewRelay.Crypto.decrypt_secret_or_nil(tenant_id, encrypted) do
      nil -> {:error, "Google service account could not be decrypted"}
      value -> {:ok, value}
    end
  end

  defp validate_or_text(json) do
    case validate_service_account(json) do
      {:ok, account} -> {:ok, account}
      {:error, %UserError{en: en}} -> {:error, en}
    end
  end

  defp assertion(account) do
    now = System.system_time(:second)

    claims = %{
      "scope" => "https://www.googleapis.com/auth/androidpublisher",
      "iss" => account.client_email,
      "aud" => @token_url,
      "iat" => now,
      "exp" => now + 3600
    }

    jwk = JOSE.JWK.from_pem(account.private_key)
    {_, token} = jwk |> JOSE.JWT.sign(%{"alg" => "RS256", "typ" => "JWT"}, claims) |> JOSE.JWS.compact()
    {:ok, token}
  rescue
    _ -> {:error, "Invalid Google service-account private key"}
  end

  defp token_request(assertion) do
    case ReviewRelay.ExternalHTTP.vendor_request(:post, @token_url,
           form: [grant_type: "urn:ietf:params:oauth:grant-type:jwt-bearer", assertion: assertion],
           timeout: @timeout,
           max_body: 64 * 1024,
           label: "Google OAuth"
         ) do
      {:ok, %{status: status} = response} when status in 200..299 ->
        case Jason.decode(response.body) do
          {:ok, %{"access_token" => token} = json} when is_binary(token) and token != "" -> {:ok, json}
          _ -> {:error, "Google OAuth returned no access token"}
        end

      {:ok, %{status: status} = response} ->
        detail = ReviewRelay.ExternalHTTP.upstream_error_detail(response)
        {:error, "Google OAuth #{status}" <> if(detail != "", do: ": " <> detail, else: "")}

      {:error, error} ->
        {:error, AppStore.error_text(error)}
    end
  end

  defp store_token(tenant_id, connection_id, fingerprint, %{"access_token" => token} = json) do
    lifetime =
      case json["expires_in"] do
        n when is_integer(n) and n > 0 -> n
        _ -> 3600
      end

    if lifetime > 180 do
      :persistent_term.put(cache_key(tenant_id, connection_id), %{
        fingerprint: fingerprint,
        token: token,
        expires_at: System.system_time(:millisecond) + (lifetime - 120) * 1000
      })
    end

    {:ok, token}
  end

  @doc "Request to the Android Publisher API with a cached access token (a 401 drops the cached token)."
  def request(tenant_id, connection_id, path, opts \\ []) do
    with {:ok, token} <- access_token(tenant_id, connection_id) do
      http_opts =
        [
          headers: [{"authorization", "Bearer " <> token}, {"content-type", "application/json"}],
          timeout: @timeout,
          max_body: @max_body,
          label: "Google Play"
        ] ++ if(opts[:json], do: [body: Jason.encode!(opts[:json])], else: [])

      case ReviewRelay.ExternalHTTP.vendor_request(Keyword.get(opts, :method, :get), @api <> path, http_opts) do
        {:ok, %{status: status} = response} when status in 200..299 ->
          case Jason.decode(response.body) do
            {:ok, json} -> {:ok, json}
            _ when response.body == "" -> {:ok, %{}}
            _ -> {:error, "Google Play response is not valid JSON"}
          end

        {:ok, %{status: status} = response} ->
          if status == 401, do: drop_token(tenant_id, connection_id)
          detail = ReviewRelay.ExternalHTTP.upstream_error_detail(response)
          {:error, "Google Play #{status}" <> if(detail != "", do: ": " <> detail, else: "")}

        {:error, error} ->
          {:error, AppStore.error_text(error)}
      end
    end
  end

  def get_connection(tenant_id, id) when is_binary(id) and id != "" do
    Ash.get!(GooglePlayConnection, id, Tenancy.system_opts(tenant_id, error?: false))
  rescue
    _ -> nil
  end

  def get_connection(_tenant_id, _id), do: nil

  @doc "Test call used when saving app settings."
  def test_connection(tenant_id, connection_id, package_name) do
    request(
      tenant_id,
      connection_id,
      "/androidpublisher/v3/applications/#{URI.encode_www_form(package_name)}/reviews?maxResults=1"
    )
  end

  defp configured?(app),
    do:
      app.google_play_enabled and app.google_play_connection_id not in [nil, ""] and
        app.google_package_name not in [nil, ""]

  # --------------------------------------------------------------------------------------------- polling

  @doc """
  Imports the Google Play reviews of an app (all pages). The first poll (no `google_last_polled_at`) imports as
  `imported` without notifications. Returns `{:ok, %{created, updated, skipped}}` or `{:error, message}`.
  """
  def poll_app(tenant_id, app) do
    if configured?(app) do
      baseline = is_nil(app.google_last_polled_at)

      case poll_pages(tenant_id, app, baseline, nil, %{created: 0, updated: 0, new_ids: []}) do
        {:ok, acc} ->
          now = Records.now()
          Records.update!(tenant_id, app, %{google_last_polled_at: now, google_last_error: nil})
          {:ok, %{created: acc.created, updated: acc.updated, skipped: false, new_ids: Enum.reverse(acc.new_ids)}}

        {:error, message} ->
          Records.update!(tenant_id, app, %{google_last_error: String.slice(message, 0, 1500)})
          {:error, message}
      end
    else
      {:ok, %{created: 0, updated: 0, skipped: true, new_ids: []}}
    end
  end

  defp poll_pages(tenant_id, app, baseline, token, acc) do
    query = URI.encode_query([maxResults: "100"] ++ if(token, do: [token: token], else: []))
    path = "/androidpublisher/v3/applications/#{URI.encode_www_form(app.google_package_name)}/reviews?#{query}"

    with {:ok, result} <- request(tenant_id, app.google_play_connection_id, path) do
      acc =
        Enum.reduce(result["reviews"] || [], acc, fn remote, acc ->
          case upsert_review(tenant_id, app, remote, baseline) do
            {:created, id} -> %{acc | created: acc.created + 1, new_ids: [id | acc.new_ids]}
            :updated -> %{acc | updated: acc.updated + 1}
            _ -> acc
          end
        end)

      case get_in(result, ["tokenPagination", "nextPageToken"]) do
        next when is_binary(next) and next != "" -> poll_pages(tenant_id, app, baseline, next, acc)
        _ -> {:ok, acc}
      end
    end
  end

  defp seconds(%{"seconds" => s}) do
    case s do
      n when is_integer(n) -> n
      n when is_binary(n) -> String.to_integer(n)
      _ -> 0
    end
  rescue
    _ -> 0
  end

  defp seconds(_), do: 0

  defp latest(remote, key) do
    (remote["comments"] || [])
    |> Enum.map(& &1[key])
    |> Enum.reject(&is_nil/1)
    |> Enum.sort_by(&seconds(&1["lastModified"]), :desc)
    |> List.first()
  end

  defp from_seconds(value) do
    case seconds(value) do
      n when n > 0 -> DateTime.from_unix!(n)
      _ -> nil
    end
  end

  defp upsert_review(tenant_id, app, remote, baseline) do
    user = latest(remote, "userComment")
    review_id = remote["reviewId"]

    if is_nil(user) or review_id in [nil, ""] do
      :skipped
    else
      synthetic = "google:#{review_id}"

      existing =
        Review
        |> Ash.Query.filter(
          (source == "google_play" and external_review_id == ^review_id) or apple_review_id == ^synthetic
        )
        |> Ash.Query.limit(1)
        |> Ash.read_one!(Tenancy.system_opts(tenant_id))

      rating = (is_integer(user["starRating"]) && user["starRating"]) || 1
      rating = rating |> max(1) |> min(5)
      body = nullable(user["text"]) || nullable(user["originalText"])
      modified = from_seconds(user["lastModified"]) || Records.now()
      dev = latest(remote, "developerComment")

      if existing,
        do: update_existing(tenant_id, app, existing, remote, user, rating, body, modified, dev),
        else: create_review(tenant_id, app, remote, user, rating, body, modified, dev, baseline, synthetic)
    end
  end

  defp nullable(nil), do: nil
  defp nullable(""), do: nil
  defp nullable(value), do: value

  defp create_review(tenant_id, app, remote, user, rating, body, modified, dev, baseline, synthetic) do
    now = Records.now()
    version_name = nullable(user["appVersionName"])

    attrs =
      %{
        app_id: app.id,
        apple_review_id: synthetic,
        rating: rating,
        title: nil,
        body: body,
        reviewer_nickname: nullable(remote["authorName"]),
        territory: nil,
        apple_created_at: modified,
        status: if(baseline, do: "imported", else: "new"),
        notification_generated_at: if(baseline, do: now),
        sla_due_at: if(baseline, do: nil, else: AppStore.sla_due_at(app, rating, now)),
        published_response_body: dev && nullable(dev["text"]),
        published_response_state: if(dev && nullable(dev["text"]), do: "PUBLISHED"),
        source: "google_play",
        external_review_id: remote["reviewId"],
        source_locale: nullable(user["reviewerLanguage"]),
        source_version_code: if(user["appVersionCode"], do: to_string(user["appVersionCode"])),
        source_updated_at: modified,
        detected_language: nullable(user["reviewerLanguage"])
      }
      |> Map.merge(
        if(version_name, do: %{app_version: version_name, platform: "ANDROID", version_mapped_at: now}, else: %{})
      )

    case Review |> Ash.Changeset.for_create(:create, attrs) |> Ash.create(Tenancy.system_opts(tenant_id)) do
      {:ok, review} ->
        ReviewRelay.Audit.log(tenant_id, "review.google_play_imported",
          entity_type: "review",
          entity_id: review.id,
          actor: "worker",
          detail: %{baseline: baseline, rating: rating, packageName: app.google_package_name}
        )

        {:created, review.id}

      {:error, _} ->
        :skipped
    end
  end

  defp update_existing(tenant_id, app, existing, remote, user, rating, body, modified, dev) do
    author = nullable(remote["authorName"])

    changed =
      [
        {existing.rating != rating, "rating"},
        {to_string(existing.body) != to_string(body), "body"},
        {to_string(existing.reviewer_nickname) != to_string(author), "reviewerNickname"}
      ]
      |> Enum.filter(&elem(&1, 0))
      |> Enum.map(&elem(&1, 1))

    dev_text = dev && nullable(dev["text"])

    cond do
      (changed == [] and dev_text) && dev_text != existing.published_response_body ->
        Records.update_review!(tenant_id, existing, %{
          published_response_body: dev_text,
          published_response_state: "PUBLISHED",
          edit_version: existing.edit_version + 1
        })

        :unchanged

      changed == [] ->
        :unchanged

      true ->
        next =
          %{
            rating: rating,
            title: nil,
            body: body,
            reviewer_nickname: author,
            source_updated_at: modified,
            detected_language: nullable(user["reviewerLanguage"]) || existing.detected_language
          }
          |> Map.merge(
            case nullable(user["appVersionName"]) do
              nil -> %{}
              version -> %{app_version: version, platform: "ANDROID", version_mapped_at: Records.now()}
            end
          )

        AppStore.apply_reviewer_edit(tenant_id, app, existing, next, changed, "google_play")
        :updated
    end
  end

  @doc ~s|Replies to a Google Play review. Returns `{:ok, %{"id", "attributes" => %{"state" => "PUBLISHED"}}}`.|
  def reply(tenant_id, %Review{source: "google_play"} = review, body) do
    app = Records.get_app(tenant_id, review.app_id)

    if app && configured?(app) do
      path =
        "/androidpublisher/v3/applications/#{URI.encode_www_form(app.google_package_name)}/reviews/#{URI.encode_www_form(review.external_review_id)}:reply"

      with {:ok, _raw} <-
             request(tenant_id, app.google_play_connection_id, path, method: :post, json: %{replyText: body}) do
        {:ok,
         %{
           "id" => "google:#{review.external_review_id}",
           "attributes" => %{"responseBody" => body, "state" => "PUBLISHED"}
         }}
      end
    else
      {:error, "Google Play is not configured for this app"}
    end
  end

  def reply(_tenant_id, _review, _body), do: {:error, "Google Play review not found"}

  @doc "Upserts production-track release notes. Returns the number of notes (0 on errors)."
  def sync_release_notes(tenant_id, app) do
    if configured?(app) do
      path =
        "/androidpublisher/v3/applications/#{URI.encode_www_form(app.google_package_name)}/tracks/production/releases"

      case request(tenant_id, app.google_play_connection_id, path) do
        {:ok, result} ->
          now = Records.now()

          Enum.sum(
            for release <- result["releases"] || [] do
              codes = release["versionCodes"] || []
              version = release["name"] || List.last(codes) || "unknown"

              Enum.count(release["releaseNotes"] || [], fn note ->
                nullable(note["text"]) != nil and
                  ReviewRelay.Reviews.ReleaseNotes.upsert(tenant_id, %{
                    app_id: app.id,
                    source: "google_play",
                    platform: "ANDROID",
                    version: version,
                    version_code: List.last(codes),
                    locale: note["language"] || "default",
                    notes: note["text"],
                    released_at: nil,
                    synced_at: now
                  }) == :ok
              end)
            end
          )

        {:error, reason} ->
          Logger.warning("[worker] Google Play release-note sync failed for #{app.name}: #{reason}")
          0
      end
    else
      0
    end
  end
end
