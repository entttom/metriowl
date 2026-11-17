defmodule ReviewRelay.Reviews.AppStore do
  @moduledoc """
  App Store Connect client (`src/lib/appstore.ts`): ES256 JWT (JOSE), same-origin pagination, app sync, customer
  reviews with reviewer-edit detection (`review_revisions`), version mapping, response state and publishing. All
  HTTP goes through `ReviewRelay.ExternalHTTP.vendor_request/3`.

  Errors are `{:error, message}` with a short, sanitized message (stored as `last_error`, shown to admins).
  """

  require Ash.Query
  require Logger

  alias ReviewRelay.Reviews.{App, AppStoreConnection, Records, Review, ReviewRevision}
  alias ReviewRelay.Tenancy

  @origin "https://api.appstoreconnect.apple.com"
  @timeout 30_000
  @max_body 16 * 1024 * 1024

  # --------------------------------------------------------------------------------------------- HTTP

  @doc "Signed ES256 JWT for a connection (team keys: iss = issuer id; individual keys: sub = \"user\")."
  def token(tenant_id, %AppStoreConnection{} = connection) do
    with {:ok, pem} <- decrypt(tenant_id, connection.private_key_encrypted),
         {:ok, jwk} <- jwk(pem),
         {:ok, claims} <- claims(connection) do
      {_, token} =
        jwk
        |> JOSE.JWT.sign(%{"alg" => "ES256", "kid" => connection.key_id, "typ" => "JWT"}, claims)
        |> JOSE.JWS.compact()

      {:ok, token}
    end
  end

  defp decrypt(tenant_id, encrypted) do
    case ReviewRelay.Crypto.decrypt_secret_or_nil(tenant_id, encrypted) do
      nil -> {:error, "App Store Connect private key could not be decrypted"}
      value -> {:ok, value}
    end
  end

  defp jwk(pem) do
    case JOSE.JWK.from_pem(pem) do
      %JOSE.JWK{} = jwk -> {:ok, jwk}
      _ -> {:error, "Invalid App Store Connect private key"}
    end
  rescue
    _ -> {:error, "Invalid App Store Connect private key"}
  end

  defp claims(connection) do
    now = System.system_time(:second)
    base = %{"aud" => "appstoreconnect-v1", "iat" => now, "exp" => now + 600}

    cond do
      connection.key_type == "individual" -> {:ok, Map.put(base, "sub", "user")}
      connection.issuer_id in [nil, ""] -> {:error, "Issuer ID is required for team App Store Connect keys"}
      true -> {:ok, Map.put(base, "iss", connection.issuer_id)}
    end
  end

  @doc "Request to App Store Connect. Pagination links must stay on Apple's origin (the token is never sent elsewhere)."
  def request(tenant_id, connection, path_or_url, opts \\ []) do
    url = if String.starts_with?(path_or_url, "http"), do: path_or_url, else: @origin <> path_or_url

    with :ok <- same_origin(url),
         {:ok, token} <- token(tenant_id, connection) do
      method = Keyword.get(opts, :method, :get)

      http_opts =
        [
          headers: [{"authorization", "Bearer " <> token}, {"content-type", "application/json"}],
          timeout: @timeout,
          max_body: @max_body,
          label: "App Store Connect"
        ] ++ if(opts[:json], do: [body: Jason.encode!(opts[:json])], else: [])

      case ReviewRelay.ExternalHTTP.vendor_request(method, url, http_opts) do
        {:ok, %{status: 204}} ->
          {:ok, nil}

        {:ok, %{status: status} = response} when status in 200..299 ->
          case Jason.decode(response.body) do
            {:ok, json} -> {:ok, json}
            _ -> {:error, "App Store Connect response is not valid JSON"}
          end

        {:ok, %{status: status} = response} ->
          detail = ReviewRelay.ExternalHTTP.upstream_error_detail(response)
          {:error, "App Store Connect #{status}" <> if(detail != "", do: ": " <> detail, else: "")}

        {:error, error} ->
          {:error, error_text(error)}
      end
    end
  end

  defp same_origin(url) do
    case URI.parse(url) do
      %URI{scheme: "https", host: "api.appstoreconnect.apple.com", port: 443} -> :ok
      _ -> {:error, "App Store Connect returned a link to an unexpected host"}
    end
  end

  @doc "Readable text of an error term (UserError → English text; strings unchanged)."
  def error_text(%ReviewRelay.UserError{en: en}), do: en
  def error_text(text) when is_binary(text), do: text
  def error_text(other), do: inspect(other)

  # --------------------------------------------------------------------------------------------- connections

  def get_connection(tenant_id, id) when is_binary(id) do
    Ash.get!(AppStoreConnection, id, Tenancy.system_opts(tenant_id, error?: false))
  rescue
    _ -> nil
  end

  def get_connection(_tenant_id, _id), do: nil

  @doc "Test call (first app) used when saving a connection."
  def test_connection(tenant_id, connection_id) do
    case get_connection(tenant_id, connection_id) do
      nil -> {:error, "App Store Connect connection not found"}
      connection -> request(tenant_id, connection, "/v1/apps?limit=1&fields%5Bapps%5D=name,bundleId,primaryLocale")
    end
  end

  @doc "Imports/updates the apps of a connection; links an Android-only app with the same package name."
  def sync_apps(tenant_id, connection_id, actor_label \\ "web") do
    case get_connection(tenant_id, connection_id) do
      nil ->
        {:error, "App Store Connect connection not found"}

      connection ->
        sync_pages(
          tenant_id,
          connection,
          @origin <> "/v1/apps?limit=200&fields%5Bapps%5D=name,bundleId,primaryLocale",
          0,
          actor_label
        )
    end
  end

  defp sync_pages(tenant_id, connection, nil, count, actor_label) do
    Records.update!(tenant_id, connection, %{last_error: nil})

    ReviewRelay.Audit.log(tenant_id, "appstore.apps_synced",
      entity_type: "app_store_connection",
      entity_id: connection.id,
      detail: %{count: count},
      actor: actor_label
    )

    {:ok, count}
  end

  defp sync_pages(tenant_id, connection, url, count, actor_label) do
    with {:ok, response} <- request(tenant_id, connection, url) do
      items = response["data"] || []
      # Every App Store app of the tenant, not only this connection's: two keys of the same Apple team (e.g. one
      # for reviews, one with the Finance role) list the same apps, and an app exists once per Apple id.
      apple_apps =
        App
        |> Ash.Query.filter(not is_nil(apple_id) and apple_id != "")
        |> Ash.read!(Tenancy.system_opts(tenant_id))

      Enum.each(items, &sync_app(tenant_id, connection, apple_apps, &1, actor_label))
      sync_pages(tenant_id, connection, get_in(response, ["links", "next"]), count + length(items), actor_label)
    end
  end

  defp sync_app(tenant_id, connection, apple_apps, item, actor_label) do
    attrs = item["attributes"] || %{}
    bundle_id = attrs["bundleId"]
    same_apple_id = Enum.filter(apple_apps, &(&1.apple_id == item["id"]))
    existing = Enum.find(same_apple_id, &(&1.connection_id == connection.id))
    elsewhere = if existing, do: nil, else: List.first(same_apple_id)

    android_only =
      if existing || elsewhere || bundle_id in [nil, ""], do: [], else: android_only_apps(tenant_id, bundle_id)

    cond do
      elsewhere ->
        adopt_if_orphaned(tenant_id, connection, elsewhere, actor_label)

      length(android_only) == 1 ->
        [app] = android_only

        Records.update!(tenant_id, app, %{
          connection_id: connection.id,
          apple_id: item["id"],
          bundle_id: bundle_id,
          primary_locale: attrs["primaryLocale"]
        })

        ReviewRelay.Audit.log(tenant_id, "app.app_store_linked",
          entity_type: "app",
          entity_id: app.id,
          detail: %{connectionId: connection.id, appleId: item["id"], bundleId: bundle_id},
          actor: actor_label
        )

      existing ->
        Records.update!(tenant_id, existing, %{
          name: attrs["name"] || existing.name,
          bundle_id: bundle_id,
          primary_locale: attrs["primaryLocale"]
        })

      true ->
        Records.create!(tenant_id, App, %{
          connection_id: connection.id,
          apple_id: item["id"],
          name: attrs["name"] || item["id"],
          bundle_id: bundle_id,
          primary_locale: attrs["primaryLocale"],
          enabled: true
        })
    end
  end

  # The app already belongs to another connection of the tenant (same Apple id). It stays there while that
  # connection is enabled, so its reviews keep coming through one key; a disabled connection hands it over.
  defp adopt_if_orphaned(tenant_id, connection, app, actor_label) do
    case get_connection(tenant_id, app.connection_id) do
      %AppStoreConnection{enabled: true} ->
        :kept

      _ ->
        Records.update!(tenant_id, app, %{connection_id: connection.id})

        ReviewRelay.Audit.log(tenant_id, "app.app_store_linked",
          entity_type: "app",
          entity_id: app.id,
          detail: %{connectionId: connection.id, appleId: app.apple_id, previousConnectionId: app.connection_id},
          actor: actor_label
        )
    end
  end

  # Case-insensitive like the package-name rules of `AndroidApps` (an iOS bundle id "com.Example.App" and the
  # package name "com.example.app" are the same product).
  defp android_only_apps(tenant_id, bundle_id) do
    lower = String.downcase(bundle_id)

    App
    |> Ash.Query.filter(is_nil(connection_id) and is_nil(apple_id))
    |> Ash.read!(Tenancy.system_opts(tenant_id))
    |> Enum.filter(fn app ->
      Enum.any?([app.bundle_id, app.google_package_name], &(is_binary(&1) and String.downcase(&1) == lower))
    end)
  end

  # --------------------------------------------------------------------------------------------- reviews

  @doc "Android-only apps (Google Play only) have neither a connection nor an Apple app id."
  def app_store_app?(%{connection_id: c, apple_id: a}), do: c not in [nil, ""] and a not in [nil, ""]

  @doc "The enabled connection of an App Store app."
  def connection_for(tenant_id, app) do
    if app_store_app?(app) do
      case get_connection(tenant_id, app.connection_id) do
        %AppStoreConnection{enabled: true} = connection -> {:ok, connection}
        _ -> {:error, "App Store Connect connection is unavailable or disabled"}
      end
    else
      {:error, "App has no App Store Connect connection (Google Play only)"}
    end
  end

  @doc """
  Newest reviews of an app, following pagination until the oldest review on a page is already stored (at most
  `max_pages`). Reviewer edits of stored reviews are synchronized on the way.
  """
  def list_latest_reviews(tenant_id, app, max_pages \\ 1) do
    with {:ok, connection} <- connection_for(tenant_id, app) do
      path =
        "/v1/apps/#{URI.encode_www_form(app.apple_id)}/customerReviews?limit=100&sort=-createdDate&fields%5BcustomerReviews%5D=rating,title,body,reviewerNickname,territory,createdDate"

      fetch_review_pages(tenant_id, connection, app, path, max(1, max_pages), [])
    end
  end

  defp fetch_review_pages(_tenant_id, _connection, _app, nil, _pages, acc), do: {:ok, acc}
  defp fetch_review_pages(_tenant_id, _connection, _app, _next, 0, acc), do: {:ok, acc}

  defp fetch_review_pages(tenant_id, connection, app, next, pages, acc) do
    with {:ok, response} <- request(tenant_id, connection, next) do
      data = response["data"] || []
      synchronize_edited_reviews(tenant_id, app, data)
      acc = acc ++ data
      oldest = List.last(data)

      if is_nil(oldest) or stored?(tenant_id, oldest["id"]),
        do: {:ok, acc},
        else: fetch_review_pages(tenant_id, connection, app, get_in(response, ["links", "next"]), pages - 1, acc)
    end
  end

  defp stored?(tenant_id, apple_review_id) do
    Review |> Ash.Query.filter(apple_review_id == ^apple_review_id) |> Ash.exists?(Tenancy.system_opts(tenant_id))
  end

  defp nullable(nil), do: nil
  defp nullable(""), do: nil
  defp nullable(value), do: value

  defp clamp_rating(value) when is_integer(value), do: value |> max(1) |> min(5)
  defp clamp_rating(_), do: 1

  @doc "Detects reviewer edits: revision row, reopen (unless ignored) with SLA reset and new_review notifications."
  def synchronize_edited_reviews(tenant_id, app, remote) do
    sys = Tenancy.system_opts(tenant_id)

    for item <- remote,
        apple_id = item["id"],
        existing = Review |> Ash.Query.filter(apple_review_id == ^apple_id) |> Ash.read_one!(sys),
        existing != nil do
      attrs = item["attributes"] || %{}

      next = %{
        rating: clamp_rating(attrs["rating"]),
        title: nullable(attrs["title"]),
        body: nullable(attrs["body"]),
        reviewer_nickname: nullable(attrs["reviewerNickname"]),
        territory: nullable(attrs["territory"]),
        apple_created_at: ReviewRelay.Reviews.Display.utc_datetime_or_nil(attrs["createdDate"])
      }

      changed =
        [
          {existing.rating != next.rating, "rating"},
          {nullable(existing.title) != next.title, "title"},
          {nullable(existing.body) != next.body, "body"},
          {nullable(existing.reviewer_nickname) != next.reviewer_nickname, "reviewerNickname"}
        ]
        |> Enum.filter(&elem(&1, 0))
        |> Enum.map(&elem(&1, 1))

      if changed != [], do: apply_reviewer_edit(tenant_id, app, existing, next, changed, "app_store")
    end

    :ok
  end

  @doc false
  def apply_reviewer_edit(tenant_id, app, existing, next, changed, source) do
    now = Records.now()

    Records.create!(tenant_id, ReviewRevision, %{
      review_id: existing.id,
      previous_rating: existing.rating,
      new_rating: next.rating,
      previous_title: existing.title,
      new_title: Map.get(next, :title),
      previous_body: existing.body,
      new_body: next.body,
      previous_reviewer_nickname: existing.reviewer_nickname,
      new_reviewer_nickname: next.reviewer_nickname,
      changed_fields: Jason.encode!(changed),
      detected_at: now
    })

    reopen = existing.status != "ignored"

    update =
      next
      |> Map.merge(%{
        status: if(reopen, do: "new", else: existing.status),
        snoozed_until: if(reopen, do: nil, else: existing.snoozed_until),
        edit_version: existing.edit_version + 1,
        notification_generated_at: now,
        sla_due_at: if(reopen, do: sla_due_at(app, next.rating, now), else: existing.sla_due_at),
        sla_warned_at: if(reopen, do: nil, else: existing.sla_warned_at),
        sla_breached_at: if(reopen, do: nil, else: existing.sla_breached_at),
        error: nil,
        source_updated_at: Map.get(next, :source_updated_at, now)
      })

    updated = Records.update_review!(tenant_id, existing, update)

    if reopen do
      rating_change =
        if existing.rating == next.rating,
          do: "#{next.rating}★",
          else: "#{existing.rating}★ → #{next.rating}★"

      title =
        if source == "google_play",
          do: "Google Play Review geändert: #{app.name} · #{existing.rating}★ → #{next.rating}★",
          else: "Review geändert: #{app.name} · #{rating_change}"

      body =
        if source == "google_play",
          do: next.body || "Bewertung ohne Text.",
          else: [Map.get(next, :title), next.body] |> Enum.reject(&is_nil/1) |> Enum.join(" — ") |> blank_default()

      for user <- ReviewRelay.Reviews.Collaboration.users_for_app(tenant_id, app.id) do
        ReviewRelay.Reviews.Deps.notifications().notify_user(tenant_id, user.id, "new_review",
          review_id: existing.id,
          app_id: app.id,
          title: title,
          body: body,
          rating: next.rating
        )
      end
    end

    ReviewRelay.Audit.log(tenant_id, "review.updated_by_reviewer",
      entity_type: "review",
      entity_id: existing.id,
      actor: "worker",
      detail: %{
        source: source,
        changedFields: changed,
        previousRating: existing.rating,
        newRating: next.rating,
        reopened: reopen
      }
    )

    updated
  end

  defp blank_default(""), do: "Bewertung ohne Text."
  defp blank_default(text), do: text

  @doc "SLA deadline for a rating (≤2 stars: low-rating hours) or nil when the app has no SLA."
  def sla_due_at(app, rating, base \\ DateTime.utc_now()) do
    hours = if rating <= 2, do: app.sla_low_hours, else: app.sla_normal_hours

    if app.sla_enabled and is_integer(hours) and hours >= 1,
      do: DateTime.add(base, hours * 3600, :second),
      else: nil
  end

  # --------------------------------------------------------------------------------------------- versions

  @doc "Maps unmapped App Store reviews to versions (retry after 24 h, at most 500 per run)."
  def map_review_versions(tenant_id, app) do
    if app_store_app?(app), do: do_map_versions(tenant_id, app), else: {:ok, %{attempted: 0, mapped: 0}}
  end

  defp do_map_versions(tenant_id, app) do
    sys = Tenancy.system_opts(tenant_id)
    retry_before = DateTime.add(DateTime.utc_now(), -24 * 3600, :second)
    app_id = app.id

    candidates =
      Review
      |> Ash.Query.filter(
        app_id == ^app_id and source == "app_store" and (is_nil(app_version) or app_version == "") and
          (is_nil(version_mapped_at) or version_mapped_at < ^retry_before)
      )
      |> Ash.Query.limit(500)
      |> Ash.read!(sys)

    with {:ok, connection} <- (candidates == [] && {:ok, nil}) || connection_for(tenant_id, app) do
      if candidates == [] do
        {:ok, %{attempted: 0, mapped: 0}}
      else
        attempted_at = Records.now()
        ids = Enum.map(candidates, & &1.id)

        Review
        |> Ash.Query.filter(id in ^ids)
        |> Ash.bulk_update!(:update, %{version_mapped_at: attempted_at}, Keyword.merge(sys, strategy: [:atomic]))

        unresolved = Map.new(candidates, &{&1.apple_review_id, &1.id})

        with {:ok, versions} <- all_versions(tenant_id, connection, app) do
          mapped = map_versions(tenant_id, connection, versions, unresolved, attempted_at)

          if mapped > 0 do
            ReviewRelay.Audit.log(tenant_id, "appstore.review_versions_mapped",
              entity_type: "app",
              entity_id: app.id,
              actor: "worker",
              detail: %{attempted: length(candidates), mapped: mapped}
            )
          end

          {:ok, %{attempted: length(candidates), mapped: mapped}}
        end
      end
    end
  end

  defp all_versions(tenant_id, connection, app) do
    url =
      @origin <>
        "/v1/apps/#{URI.encode_www_form(app.apple_id)}/appStoreVersions?limit=200&fields%5BappStoreVersions%5D=versionString,platform,createdDate"

    collect_pages(tenant_id, connection, url, [])
    |> case do
      {:ok, versions} ->
        {:ok, Enum.sort_by(versions, &to_string(get_in(&1, ["attributes", "createdDate"])), :desc)}

      error ->
        error
    end
  end

  defp collect_pages(_tenant_id, _connection, nil, acc), do: {:ok, acc}

  defp collect_pages(tenant_id, connection, url, acc) do
    with {:ok, response} <- request(tenant_id, connection, url) do
      collect_pages(tenant_id, connection, get_in(response, ["links", "next"]), acc ++ (response["data"] || []))
    end
  end

  defp map_versions(tenant_id, connection, versions, unresolved, attempted_at) do
    {mapped, _} =
      Enum.reduce_while(versions, {0, unresolved}, fn version, {mapped, unresolved} ->
        if map_size(unresolved) == 0 do
          {:halt, {mapped, unresolved}}
        else
          url =
            @origin <>
              "/v1/appStoreVersions/#{URI.encode_www_form(version["id"])}/relationships/customerReviews?limit=200"

          {:cont, map_linkages(tenant_id, connection, version, url, {mapped, unresolved}, attempted_at)}
        end
      end)

    mapped
  end

  defp map_linkages(_tenant_id, _connection, _version, nil, acc, _at), do: acc
  defp map_linkages(_tenant_id, _connection, _version, _url, {_, u} = acc, _at) when map_size(u) == 0, do: acc

  defp map_linkages(tenant_id, connection, version, url, {mapped, unresolved}, attempted_at) do
    case request(tenant_id, connection, url) do
      {:ok, response} ->
        attrs = version["attributes"] || %{}

        {mapped, unresolved} =
          Enum.reduce(response["data"] || [], {mapped, unresolved}, fn linkage, {m, u} ->
            case Map.pop(u, linkage["id"]) do
              {nil, u} ->
                {m, u}

              {local_id, u} ->
                Review
                |> Ash.Query.filter(id == ^local_id)
                |> Ash.bulk_update!(
                  :update,
                  %{
                    app_store_version_id: version["id"],
                    app_version: attrs["versionString"],
                    platform: attrs["platform"],
                    version_mapped_at: attempted_at
                  },
                  Tenancy.system_opts(tenant_id, strategy: [:atomic])
                )

                {m + 1, u}
            end
          end)

        map_linkages(
          tenant_id,
          connection,
          version,
          get_in(response, ["links", "next"]),
          {mapped, unresolved},
          attempted_at
        )

      {:error, _} ->
        {mapped, unresolved}
    end
  end

  # --------------------------------------------------------------------------------------------- responses

  @doc ~s|Current store response of a review (`%{"id", "attributes" => %{"responseBody", "state"}}`).|
  def get_review_response(tenant_id, %Review{source: "google_play"} = review) do
    {:ok,
     %{
       # `apple_review_id` of a Google Play review already is "google:<reviewId>" (the id `GooglePlay.reply/3` uses).
       "id" => review.published_response_id || review.apple_review_id,
       "attributes" => %{
         "responseBody" => review.published_response_body,
         "state" => if(review.published_response_body, do: "PUBLISHED", else: "NONE")
       }
     }}
    |> tap(fn _ -> tenant_id end)
  end

  def get_review_response(tenant_id, %Review{} = review) do
    with %App{} = app <- Records.get_app(tenant_id, review.app_id) || {:error, "App not found"},
         {:ok, connection} <- connection_for(tenant_id, app),
         {:ok, response} <-
           request(
             tenant_id,
             connection,
             "/v1/customerReviews/#{URI.encode_www_form(review.apple_review_id)}/response?fields%5BcustomerReviewResponses%5D=responseBody,lastModifiedDate,state"
           ) do
      {:ok, (response || %{})["data"] || %{}}
    end
  end

  @doc ~s|POST /v1/customerReviewResponses (create or replace). Returns `{:ok, %{"id", "attributes"}}`.|
  def post_response(tenant_id, app, review, body) do
    payload = %{
      data: %{
        type: "customerReviewResponses",
        attributes: %{responseBody: body},
        relationships: %{review: %{data: %{type: "customerReviews", id: review.apple_review_id}}}
      }
    }

    with {:ok, connection} <- connection_for(tenant_id, app),
         {:ok, response} <- request(tenant_id, connection, "/v1/customerReviewResponses", method: :post, json: payload) do
      {:ok, (response || %{})["data"] || %{}}
    end
  end

  # --------------------------------------------------------------------------------------------- release notes

  @doc "Upserts App Store release notes (whatsNew per locale) of the last 50 versions. Returns `{:ok, count}`."
  def sync_release_notes(tenant_id, app) do
    with true <- app_store_app?(app) || {:ok, 0},
         %AppStoreConnection{enabled: true} = connection <- get_connection(tenant_id, app.connection_id) || {:ok, 0},
         {:ok, versions} <-
           request(
             tenant_id,
             connection,
             "/v1/apps/#{URI.encode_www_form(app.apple_id)}/appStoreVersions?limit=50&fields%5BappStoreVersions%5D=versionString,platform,createdDate"
           ) do
      synced_at = Records.now()

      count =
        (versions["data"] || [])
        |> Enum.filter(&get_in(&1, ["attributes", "versionString"]))
        |> Enum.map(&sync_version_notes(tenant_id, connection, app, &1, synced_at))
        |> Enum.sum()

      {:ok, count}
    else
      %AppStoreConnection{} -> {:ok, 0}
      other -> other
    end
  end

  defp sync_version_notes(tenant_id, connection, app, version, synced_at) do
    attrs = version["attributes"]

    url =
      "/v1/appStoreVersions/#{URI.encode_www_form(version["id"])}/appStoreVersionLocalizations?limit=200&fields%5BappStoreVersionLocalizations%5D=locale,whatsNew"

    case request(tenant_id, connection, url) do
      {:ok, locs} ->
        Enum.count(locs["data"] || [], fn loc ->
          notes = loc |> get_in(["attributes", "whatsNew"]) |> to_string() |> String.trim()

          notes != "" and
            ReviewRelay.Reviews.ReleaseNotes.upsert(tenant_id, %{
              app_id: app.id,
              source: "app_store",
              platform: attrs["platform"],
              version: attrs["versionString"],
              version_code: nil,
              locale: get_in(loc, ["attributes", "locale"]) || "default",
              notes: notes,
              released_at: ReviewRelay.Reviews.Display.utc_datetime_or_nil(attrs["createdDate"]),
              synced_at: synced_at
            }) == :ok
        end)

      {:error, reason} ->
        Logger.warning("[worker] release notes failed for #{app.name} #{attrs["versionString"]}: #{reason}")
        0
    end
  end
end
