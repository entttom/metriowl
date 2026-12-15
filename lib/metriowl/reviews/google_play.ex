defmodule MetriOwl.Reviews.GooglePlay do
  @moduledoc """
  Google Play Developer API client (`src/lib/google-play.ts`): RS256 JWT-bearer OAuth against a fixed token endpoint
  (the uploaded `token_uri` is only validated, never requested), an in-memory token cache per tenant + connection +
  credential fingerprint + scope, reviews import (baseline as `imported`), replies, production-track release notes
  and the app discovery of a connection (`list_apps/2`, Play Developer Reporting API).
  """

  require Ash.Query
  require Logger

  alias MetriOwl.Reviews.{AppStore, GooglePlayConnection, Records, Review}
  alias MetriOwl.Tenancy
  alias MetriOwl.UserError

  @token_url "https://oauth2.googleapis.com/token"
  @accepted_token_uris [@token_url, "https://accounts.google.com/o/oauth2/token"]
  @api "https://androidpublisher.googleapis.com"
  @reporting_api "https://playdeveloperreporting.googleapis.com"
  @publisher_scope "https://www.googleapis.com/auth/androidpublisher"
  @reporting_scope "https://www.googleapis.com/auth/playdeveloperreporting"
  @apps_page_size 1000
  @apps_max_pages 20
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

  # The token cache is keyed by scope as well: the Android Publisher token (reviews, replies, listings) and the
  # Play Developer Reporting token (app discovery) of one connection must not overwrite each other.
  defp cache_key(tenant_id, connection_id, scope), do: {__MODULE__, :token, tenant_id, connection_id, scope}

  defp cached_token(tenant_id, connection_id, scope, fingerprint) do
    case :persistent_term.get(cache_key(tenant_id, connection_id, scope), nil) do
      %{fingerprint: ^fingerprint, token: token, expires_at: expires_at} ->
        if expires_at > System.system_time(:millisecond),
          do: token,
          else: drop_token(tenant_id, connection_id, scope)

      nil ->
        nil

      _ ->
        drop_token(tenant_id, connection_id, scope)
    end
  end

  defp drop_token(tenant_id, connection_id, scope) do
    :persistent_term.erase(cache_key(tenant_id, connection_id, scope))
    nil
  end

  # Error texts of the Android Publisher path stay as they were (they end up in `google_last_error`).
  defp access_token(tenant_id, connection_id) do
    case scoped_token(tenant_id, connection_id, @publisher_scope) do
      {:ok, token} -> {:ok, token}
      {:error, :unavailable} -> {:error, "Google Play connection is unavailable or disabled"}
      {:error, {_kind, text}} -> {:error, text}
    end
  end

  # `{:ok, token}` or `{:error, :unavailable | {:credentials | :oauth | :transport, text}}`.
  defp scoped_token(tenant_id, connection_id, scope) do
    case get_connection(tenant_id, connection_id) do
      %GooglePlayConnection{enabled: true} = connection ->
        fingerprint = :crypto.hash(:sha256, connection.service_account_encrypted) |> Base.encode16(case: :lower)

        case cached_token(tenant_id, connection_id, scope, fingerprint) do
          nil -> fetch_token(tenant_id, connection, scope, fingerprint)
          token -> {:ok, token}
        end

      _ ->
        {:error, :unavailable}
    end
  end

  defp fetch_token(tenant_id, connection, scope, fingerprint) do
    with {:ok, json} <- tag(decrypt(tenant_id, connection.service_account_encrypted), :credentials),
         {:ok, account} <- tag(validate_or_text(json), :credentials),
         {:ok, assertion} <- tag(assertion(account, scope), :credentials),
         {:ok, response} <- token_request(assertion) do
      store_token(tenant_id, connection.id, scope, fingerprint, response)
    end
  end

  defp tag({:error, text}, kind), do: {:error, {kind, text}}
  defp tag(ok, _kind), do: ok

  defp decrypt(tenant_id, encrypted) do
    case MetriOwl.Crypto.decrypt_secret_or_nil(tenant_id, encrypted) do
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

  defp assertion(account, scope) do
    now = System.system_time(:second)

    claims = %{
      "scope" => scope,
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
    case MetriOwl.ExternalHTTP.vendor_request(:post, @token_url,
           form: [grant_type: "urn:ietf:params:oauth:grant-type:jwt-bearer", assertion: assertion],
           timeout: @timeout,
           max_body: 64 * 1024,
           label: "Google OAuth"
         ) do
      {:ok, %{status: status} = response} when status in 200..299 ->
        case Jason.decode(response.body) do
          {:ok, %{"access_token" => token} = json} when is_binary(token) and token != "" -> {:ok, json}
          _ -> {:error, {:oauth, "Google OAuth returned no access token"}}
        end

      {:ok, %{status: status} = response} ->
        detail = MetriOwl.ExternalHTTP.upstream_error_detail(response)
        {:error, {:oauth, "Google OAuth #{status}" <> if(detail != "", do: ": " <> detail, else: "")}}

      {:error, error} ->
        {:error, {:transport, AppStore.error_text(error)}}
    end
  end

  defp store_token(tenant_id, connection_id, scope, fingerprint, %{"access_token" => token} = json) do
    lifetime =
      case json["expires_in"] do
        n when is_integer(n) and n > 0 -> n
        _ -> 3600
      end

    if lifetime > 180 do
      :persistent_term.put(cache_key(tenant_id, connection_id, scope), %{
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

      case MetriOwl.ExternalHTTP.vendor_request(Keyword.get(opts, :method, :get), @api <> path, http_opts) do
        {:ok, %{status: status} = response} when status in 200..299 ->
          case Jason.decode(response.body) do
            {:ok, json} -> {:ok, json}
            _ when response.body == "" -> {:ok, %{}}
            _ -> {:error, "Google Play response is not valid JSON"}
          end

        {:ok, %{status: status} = response} ->
          if status == 401, do: drop_token(tenant_id, connection_id, @publisher_scope)
          detail = MetriOwl.ExternalHTTP.upstream_error_detail(response)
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

  # --------------------------------------------------------------------------------------------- app discovery

  @doc """
  Lists the apps the service account of a connection can access, via the Google Play Developer Reporting API
  (`GET /v1beta1/apps:search`; the Android Publisher API cannot list apps). Needs the Reporting API enabled in the
  Cloud project of the service account (OAuth scope `playdeveloperreporting`). Follows `nextPageToken` up to
  #{@apps_max_pages} pages.

  Returns `{:ok, [%{package_name: String.t(), display_name: String.t()}]}` (sorted by name, unique per package name,
  invalid package names dropped) or `{:error, %UserError{}}` without upstream texts.
  """
  def list_apps(tenant_id, connection_id) do
    case scoped_token(tenant_id, connection_id, @reporting_scope) do
      {:ok, token} -> search_pages(tenant_id, connection_id, token, nil, 1, [])
      {:error, reason} -> {:error, token_error(reason)}
    end
  end

  defp search_pages(tenant_id, connection_id, token, page_token, page, acc) do
    query = URI.encode_query([pageSize: @apps_page_size] ++ if(page_token, do: [pageToken: page_token], else: []))

    case MetriOwl.ExternalHTTP.vendor_request(:get, @reporting_api <> "/v1beta1/apps:search?" <> query,
           headers: [{"authorization", "Bearer " <> token}],
           timeout: @timeout,
           max_body: @max_body,
           label: "Google Play"
         ) do
      {:ok, %{status: status, body: body}} when status in 200..299 ->
        case Jason.decode(body) do
          {:ok, %{} = json} ->
            acc = Enum.reverse(discovered_apps(json["apps"]), acc)

            case json["nextPageToken"] do
              next when is_binary(next) and next != "" and page < @apps_max_pages ->
                search_pages(tenant_id, connection_id, token, next, page + 1, acc)

              next when is_binary(next) and next != "" ->
                Logger.warning("[google_play] app search stopped after #{@apps_max_pages} pages")
                {:ok, finish_discovery(acc)}

              _ ->
                {:ok, finish_discovery(acc)}
            end

          _ ->
            {:error, discovery_error(:invalid)}
        end

      {:ok, %{status: status} = response} ->
        if status == 401, do: drop_token(tenant_id, connection_id, @reporting_scope)

        Logger.warning(
          "[google_play] app search failed: #{status} #{MetriOwl.ExternalHTTP.upstream_error_detail(response)}"
        )

        {:error, discovery_error(classify_search_error(status, response))}

      {:error, %UserError{} = error} ->
        {:error, error}

      {:error, _other} ->
        {:error, discovery_error(:network)}
    end
  end

  defp discovered_apps(apps) when is_list(apps) do
    pattern = MetriOwl.Reviews.StoreLinks.google_package_name_pattern()

    for %{} = app <- apps,
        package = app["packageName"] || package_from_name(app["name"]),
        is_binary(package) and String.length(package) <= 150 and Regex.match?(pattern, package) do
      name = MetriOwl.ExternalHTTP.sanitize_upstream_text(display_name(app["displayName"]), 100)
      %{package_name: package, display_name: if(name == "", do: package, else: name)}
    end
  end

  defp discovered_apps(_), do: []

  # `to_string/1` in `sanitize_upstream_text/2` raises for a map or list.
  defp display_name(name) when is_binary(name), do: name
  defp display_name(_name), do: ""

  defp package_from_name("apps/" <> package), do: package
  defp package_from_name(_), do: nil

  defp finish_discovery(acc) do
    acc
    |> Enum.reverse()
    |> Enum.uniq_by(&String.downcase(&1.package_name))
    |> Enum.sort_by(&{String.downcase(&1.display_name), &1.package_name})
  end

  # 401: the access token was rejected (expired, revoked, wrong scope); the cached token is dropped by the caller.
  defp classify_search_error(401, _response), do: :unauthenticated

  defp classify_search_error(403, response) do
    if service_disabled?(response.body), do: :api_disabled, else: :permission
  end

  defp classify_search_error(429, _response), do: :rate_limited
  defp classify_search_error(status, _response) when status >= 500, do: :unavailable
  defp classify_search_error(_status, _response), do: :failed

  @service_disabled_reasons ["SERVICE_DISABLED", "ACCESS_NOT_CONFIGURED", "accessNotConfigured"]
  # Fallback for answers without ErrorInfo: Google's own wording for an API that is off in the project.
  @service_disabled_text ~r/has not been used in project \S+ before or it is disabled/i

  # Google answers a disabled API with 403 PERMISSION_DENIED and an ErrorInfo detail `reason: SERVICE_DISABLED`
  # (`ACCESS_NOT_CONFIGURED` / `accessNotConfigured` from older front ends, also as `error.status` or in
  # `error.errors[].reason`). Only when
  # no reason is given at all does the exact sentence "… has not been used in project … before or it is disabled"
  # count; any other 403 (e.g. `IAM_PERMISSION_DENIED`, or a message that merely says "disabled") is a permission
  # problem.
  defp service_disabled?(body) when is_binary(body) do
    case Jason.decode(body) do
      {:ok, %{"error" => %{} = error}} ->
        case error_reasons(error) do
          [] -> is_binary(error["message"]) and Regex.match?(@service_disabled_text, error["message"])
          reasons -> Enum.any?(reasons, &(&1 in @service_disabled_reasons))
        end

      _ ->
        false
    end
  end

  defp service_disabled?(_), do: false

  defp error_reasons(error) do
    from_list = fn key ->
      for %{"reason" => reason} <- List.wrap(error[key]), is_binary(reason), do: reason
    end

    status = if error["status"] in @service_disabled_reasons, do: [error["status"]], else: []
    from_list.("details") ++ from_list.("errors") ++ status
  end

  defp token_error(:unavailable), do: discovery_error(:connection)
  defp token_error({:credentials, _}), do: discovery_error(:credentials)
  defp token_error({:oauth, _}), do: discovery_error(:credentials)
  defp token_error({:transport, _}), do: discovery_error(:network)

  @doc false
  def discovery_error(:api_disabled),
    do:
      UserError.new(
        "Die „Google Play Developer Reporting API“ ist im Google-Cloud-Projekt des Service-Accounts nicht aktiviert. Aktiviere sie in der Google Cloud Console (APIs & Dienste → Bibliothek) und versuche es nach ein paar Minuten erneut.",
        "The “Google Play Developer Reporting API” is not enabled in the Google Cloud project of the service account. Enable it in the Google Cloud Console (APIs & Services → Library) and try again in a few minutes."
      )

  def discovery_error(:permission),
    do:
      UserError.new(
        "Der Service-Account darf die Apps nicht auflisten. Prüfe in der Play Console unter „Nutzer und Berechtigungen“, ob er Zugriff auf die Apps hat (mindestens „App-Informationen ansehen“). Neue Berechtigungen können bis zu 24 Stunden brauchen.",
        "The service account may not list the apps. Check under “Users and permissions” in the Play Console that it has access to the apps (at least “View app information”). New permissions can take up to 24 hours."
      )

  def discovery_error(:unauthenticated),
    do:
      UserError.new(
        "Die Anmeldung bei Google ist fehlgeschlagen (Zugriffstoken ungültig oder abgelaufen). Bitte erneut versuchen; tritt der Fehler wieder auf, den Service-Account der Verbindung prüfen (Schlüssel gültig, nicht widerrufen).",
        "Signing in to Google failed (access token invalid or expired). Please try again; if it happens again, check the service account of the connection (key valid, not revoked)."
      )

  def discovery_error(:rate_limited),
    do:
      UserError.new(
        "Google begrenzt gerade die Anfragen. Bitte in ein paar Minuten erneut versuchen.",
        "Google is rate-limiting requests right now. Please try again in a few minutes."
      )

  def discovery_error(:unavailable),
    do:
      UserError.new(
        "Google Play ist gerade nicht erreichbar. Bitte später erneut versuchen.",
        "Google Play is unavailable right now. Please try again later."
      )

  def discovery_error(:network),
    do:
      UserError.new(
        "Google Play konnte nicht erreicht werden. Bitte die Netzwerkverbindung prüfen und erneut versuchen.",
        "Google Play could not be reached. Please check the network connection and try again."
      )

  def discovery_error(:connection),
    do:
      UserError.new(
        "Die Google-Play-Verbindung existiert nicht oder ist deaktiviert.",
        "The Google Play connection does not exist or is disabled."
      )

  def discovery_error(:credentials),
    do:
      UserError.new(
        "Die Anmeldung bei Google ist fehlgeschlagen. Bitte das Service-Account-JSON der Verbindung prüfen.",
        "Signing in to Google failed. Please check the service account JSON of the connection."
      )

  def discovery_error(:invalid),
    do:
      UserError.new(
        "Google Play hat eine unerwartete Antwort geliefert. Bitte später erneut versuchen.",
        "Google Play returned an unexpected response. Please try again later."
      )

  def discovery_error(_),
    do:
      UserError.new(
        "Die Apps konnten nicht von Google Play geladen werden.",
        "The apps could not be loaded from Google Play."
      )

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
        detected_language: nullable(user["reviewerLanguage"]),
        device: device(user)
      }
      |> Map.merge(
        if(version_name, do: %{app_version: version_name, platform: "ANDROID", version_mapped_at: now}, else: %{})
      )

    case Review |> Ash.Changeset.for_create(:create, attrs) |> Ash.create(Tenancy.system_opts(tenant_id)) do
      {:ok, review} ->
        MetriOwl.Audit.log(tenant_id, "review.google_play_imported",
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

  @doc """
  The reviewer's device from `userComment.deviceMetadata` and `androidOsVersion`, e.g. "Google Pixel 7 · Android 14".
  Nil when Google sends nothing usable.
  """
  def device(%{} = user) do
    meta = if is_map(user["deviceMetadata"]), do: user["deviceMetadata"], else: %{}
    maker = trimmed(meta["manufacturer"])
    model = trimmed(meta["productName"]) || trimmed(user["device"])

    name =
      cond do
        maker && model && String.starts_with?(String.downcase(model), String.downcase(maker)) -> model
        maker && model -> maker <> " " <> model
        true -> model || maker
      end

    android = android_release(user["androidOsVersion"])

    case [name, android] |> Enum.reject(&is_nil/1) do
      [] -> nil
      parts -> parts |> Enum.join(" · ") |> String.slice(0, 120)
    end
  end

  def device(_), do: nil

  defp trimmed(value) when is_binary(value), do: value |> String.trim() |> nullable()
  defp trimmed(_), do: nil

  # Google sends the API level (34); people know the release (Android 14).
  @android_releases %{
    21 => "5.0",
    22 => "5.1",
    23 => "6",
    24 => "7.0",
    25 => "7.1",
    26 => "8.0",
    27 => "8.1",
    28 => "9",
    29 => "10",
    30 => "11",
    31 => "12",
    32 => "12L",
    33 => "13",
    34 => "14",
    35 => "15",
    36 => "16",
    37 => "17"
  }

  defp android_release(level) when is_integer(level) and level > 0,
    do: "Android " <> Map.get(@android_releases, level, "API #{level}")

  defp android_release(_), do: nil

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
            detected_language: nullable(user["reviewerLanguage"]) || existing.detected_language,
            device: device(user) || existing.device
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
                  MetriOwl.Reviews.ReleaseNotes.upsert(tenant_id, %{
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
