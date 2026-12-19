defmodule MetriOwl.Intelligence.FeedbackHub do
  @moduledoc """
  External feedback (port of `src/lib/feedback-hub.ts`): competitor apps (public iTunes customer-review RSS feed),
  feedback sources (GitHub Issues with an incremental cursor, comment budget and backfill queue, or generic JSON
  endpoints) and the feedback inbox.

  HTTP: fixed vendor hosts (itunes.apple.com, api.github.com) through `MetriOwl.ExternalHTTP.vendor_request/3`,
  user-entered JSON endpoints through `MetriOwl.ExternalHTTP.request/3` (SSRF guard, IP pinning).
  """

  import Ecto.Query
  require Ash.Query

  alias MetriOwl.{Crypto, ExternalHTTP, UserError}

  alias MetriOwl.Intelligence.{
    Apps,
    CompetitorApp,
    FeedbackItem,
    FeedbackLink,
    FeedbackSource,
    Stopwords,
    Util
  }

  @public_kind "github_issues"
  @db_kind "github_discussions"
  @kinds ["support", "website", "beta", "testflight", @db_kind, @public_kind, "other"]
  @backfill_pages_per_run 5
  @statuses ~w(new triaged linked resolved ignored)

  @doc "Incremental GitHub issue pages per run; a larger backlog continues next run from a persisted cursor."
  def github_incremental_pages_per_run, do: 10

  @doc "Comment fetches per run: first for changed issues, the rest drains the backfill queue (comments_omitted)."
  def github_comment_fetches_per_run, do: 40

  # ---------------------------------------------------------------------------------------------------------------
  # Competitors
  # ---------------------------------------------------------------------------------------------------------------

  @doc "Creates or updates a competitor (`name`, `apple_id`, `country`, `enabled`, optional `id`). Returns `{:ok, id}`."
  def save_competitor(tenant_id, input, actor) do
    name = String.trim(input[:name] || "")
    apple_id = String.trim(input[:apple_id] || "")
    country = (input[:country] || "us") |> String.trim() |> String.downcase()

    cond do
      name == "" or String.length(name) > 120 or not Regex.match?(~r/^\d{1,30}$/, apple_id) ->
        {:error,
         UserError.new(
           "Name und numerische Apple-App-ID sind erforderlich.",
           "Name and numeric Apple app ID are required."
         )}

      not Regex.match?(~r/^[a-z]{2,3}$/, country) ->
        {:error, UserError.new("Ungültiger Store-Ländercode.", "Invalid store country code.")}

      true ->
        attrs = %{name: name, apple_id: apple_id, country: country, enabled: input[:enabled] != false}
        opts = Util.ash_opts(tenant_id, actor)
        existing = get_by_id(CompetitorApp, tenant_id, input[:id])

        result =
          if existing,
            do: existing |> Ash.Changeset.for_update(:update, attrs) |> Ash.update(opts),
            else: CompetitorApp |> Ash.Changeset.for_create(:create, attrs) |> Ash.create(opts)

        with {:ok, competitor} <- result do
          Util.audit(tenant_id, if(existing, do: "competitor.updated", else: "competitor.created"),
            entity_type: "competitor",
            entity_id: competitor.id,
            actor: actor
          )

          {:ok, competitor.id}
        end
    end
  end

  defp get_by_id(resource, tenant_id, id) when is_binary(id) and id != "" do
    case Ash.get(resource, id, Util.system(tenant_id, not_found_error?: false)) do
      {:ok, row} -> row
      _ -> nil
    end
  end

  defp get_by_id(_resource, _tenant_id, _id), do: nil

  @doc "Deletes a competitor."
  def delete_competitor(tenant_id, id, actor) do
    with %CompetitorApp{} = competitor <- get_by_id(CompetitorApp, tenant_id, id),
         :ok <- Ash.destroy(competitor, Util.ash_opts(tenant_id, actor)) do
      Util.audit(tenant_id, "competitor.deleted", entity_type: "competitor", entity_id: id, actor: actor)
      :ok
    else
      nil -> :ok
      error -> error
    end
  end

  defp entry_value(%{"label" => label}, max), do: label |> to_string() |> String.slice(0, max)
  defp entry_value(value, max) when is_binary(value), do: String.slice(value, 0, max)
  defp entry_value(value, max) when is_number(value), do: value |> to_string() |> String.slice(0, max)
  defp entry_value(_value, _max), do: ""

  defp blank(""), do: nil
  defp blank(value), do: value

  @doc "Imports the latest public reviews of a competitor. Returns `{:ok, %{created}}` or `{:error, %UserError{}}`."
  def poll_competitor(tenant_id, id) do
    case get_by_id(CompetitorApp, tenant_id, id) do
      %CompetitorApp{enabled: true} = competitor -> do_poll_competitor(tenant_id, competitor)
      _ -> {:ok, %{created: 0}}
    end
  end

  defp do_poll_competitor(tenant_id, competitor) do
    url =
      "https://itunes.apple.com/#{URI.encode_www_form(competitor.country)}/rss/customerreviews/page=1/id=#{URI.encode_www_form(competitor.apple_id)}/sortBy=mostRecent/json"

    result =
      with {:ok, response} <-
             ExternalHTTP.vendor_request(:get, url,
               headers: [{"user-agent", "MetriOwl/1"}],
               timeout: 15_000,
               max_body: 5 * 1024 * 1024,
               label: "Apple reviews feed"
             ),
           :ok <- ensure_ok(response, "Apple reviews feed"),
           {:ok, data} <- ExternalHTTP.json(response, "Apple reviews feed") do
        entries =
          case get_in(data, ["feed", "entry"]) do
            list when is_list(list) -> Enum.take(list, 1000)
            _ -> []
          end

        now = Util.now()

        rows =
          Enum.map(entries, fn entry ->
            rating =
              case Integer.parse(entry_value(entry["im:rating"], 10)) do
                {n, _} when n >= 1 -> min(5, n)
                _ -> 1
              end

            %{
              id: Util.uuid(),
              competitor_id: competitor.id,
              external_id: blank(entry_value(entry["id"], 500)) || Util.uuid(),
              rating: rating,
              title: blank(entry_value(entry["title"], 1000)),
              body: blank(entry_value(entry["content"], 20_000)),
              reviewer: blank(entry_value(get_in(entry, ["author", "name"]), 500)),
              territory: competitor.country,
              source_created_at: parse_time(entry_value(entry["updated"], 100)),
              created_at: now
            }
          end)

        {:ok, %{created: Util.insert_ignore(tenant_id, "competitor_reviews", rows)}}
      end

    now = Util.now()

    case result do
      {:ok, _} ->
        update_competitor(tenant_id, competitor.id, last_polled_at: now, last_error: nil, updated_at: now)
        result

      {:error, error} ->
        update_competitor(tenant_id, competitor.id,
          last_error: String.slice(error_text(error), 0, 1000),
          last_polled_at: now,
          updated_at: now
        )

        result
    end
  end

  defp update_competitor(tenant_id, id, set),
    do: Util.update_all(tenant_id, from(c in "competitor_apps", where: c.id == ^id), set)

  @doc "Polls every enabled competitor. Returns `%{checked, created, failed}`."
  def poll_all_competitors(tenant_id) do
    ids = Util.all(tenant_id, from(c in "competitor_apps", where: c.enabled == true, select: c.id))

    Enum.reduce(ids, %{checked: length(ids), created: 0, failed: 0}, fn id, acc ->
      case poll_competitor(tenant_id, id) do
        {:ok, %{created: n}} -> %{acc | created: acc.created + n}
        _ -> %{acc | failed: acc.failed + 1}
      end
    end)
  end

  defp competitor_tokens(text) do
    text |> Util.words(Stopwords.with(["apps"]), 4) |> MapSet.new()
  end

  @doc "Enabled competitors with 30-day review stats and top phrases."
  def competitor_intelligence(tenant_id) do
    since = Util.from_now(-30 * 86_400)

    tenant_id
    |> Util.all(
      from(c in "competitor_apps",
        where: c.enabled == true,
        order_by: [asc: c.name],
        select: %{
          id: c.id,
          name: c.name,
          apple_id: c.apple_id,
          country: c.country,
          last_polled_at: c.last_polled_at,
          last_error: c.last_error
        }
      )
    )
    |> Enum.map(fn c ->
      rows =
        Util.all(
          tenant_id,
          from(r in "competitor_reviews",
            where:
              r.competitor_id == ^c.id and
                fragment("COALESCE(?, ?)", r.source_created_at, r.created_at) >= type(^since, :utc_datetime_usec),
            select: %{rating: r.rating, title: r.title, body: r.body}
          )
        )

      count = length(rows)
      average = if count > 0, do: Enum.sum(Enum.map(rows, & &1.rating)) / count, else: 0.0
      low = Enum.count(rows, &(&1.rating <= 2))

      phrases =
        rows
        |> Enum.flat_map(&MapSet.to_list(competitor_tokens("#{&1.title || ""} #{&1.body || ""}")))
        |> Enum.frequencies()
        |> Enum.sort_by(fn {_phrase, n} -> -n end)
        |> Enum.take(12)
        |> Enum.map(fn {phrase, n} -> %{phrase: phrase, count: n} end)

      Map.merge(c, %{
        reviews_30d: count,
        average_rating: average,
        low_share: if(count > 0, do: low / count, else: 0.0),
        top_phrases: phrases
      })
    end)
  end

  @doc "Paused competitors (to re-enable them)."
  def paused_competitors(tenant_id) do
    Util.all(
      tenant_id,
      from(c in "competitor_apps",
        where: c.enabled == false,
        order_by: [asc: c.name],
        select: %{id: c.id, name: c.name, apple_id: c.apple_id, country: c.country, last_error: c.last_error}
      )
    )
  end

  # ---------------------------------------------------------------------------------------------------------------
  # Feedback sources
  # ---------------------------------------------------------------------------------------------------------------

  @doc "Normalizes `owner/repo` or a GitHub URL to the API endpoint `https://api.github.com/repos/owner/repo`."
  def normalize_github_repository(raw) do
    input = raw |> to_string() |> String.trim() |> String.replace(~r/\.git$/i, "") |> String.replace(~r/\/$/, "")

    {owner, repo} =
      if Regex.match?(~r/^[A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+$/, input) do
        [owner, repo] = String.split(input, "/", parts: 2)
        {owner, repo}
      else
        from_url(input)
      end

    repo = if is_binary(repo), do: String.replace(repo, ~r/\.git$/i, ""), else: repo

    cond do
      owner == :invalid_url ->
        {:error,
         UserError.new(
           "GitHub Repository muss als owner/repo oder GitHub-URL angegeben werden.",
           "The GitHub repository must be given as owner/repo or a GitHub URL."
         )}

      valid_part?(owner) and valid_part?(repo) ->
        {:ok, "https://api.github.com/repos/#{owner}/#{repo}"}

      true ->
        {:error,
         UserError.new(
           "Ungültiges GitHub Repository. Erwartet wird owner/repo.",
           "Invalid GitHub repository. Expected owner/repo."
         )}
    end
  end

  defp valid_part?(value), do: is_binary(value) and Regex.match?(~r/^[A-Za-z0-9_.-]{1,100}$/, value)

  defp from_url(input) do
    case URI.new(input) do
      {:ok, %URI{scheme: scheme, host: host, path: path}} when scheme in ["http", "https"] and is_binary(host) ->
        parts = String.split(path || "", "/", trim: true)

        case {String.downcase(host), parts} do
          {"github.com", [owner, repo | _]} -> {owner, repo}
          {"api.github.com", ["repos", owner, repo | _]} -> {owner, repo}
          _ -> {"", ""}
        end

      _ ->
        {:invalid_url, nil}
    end
  end

  @doc "`owner/repo` of a GitHub API endpoint, or nil."
  def repository_from_api(endpoint) when is_binary(endpoint) do
    case URI.new(endpoint) do
      {:ok, %URI{host: host, path: path}} when is_binary(host) ->
        case {String.downcase(host), String.split(path || "", "/", trim: true)} do
          {"api.github.com", ["repos", owner, repo | _]} -> "#{owner}/#{repo}"
          _ -> nil
        end

      _ ->
        nil
    end
  end

  def repository_from_api(_), do: nil

  defp stored_github?(tenant_id, %{kind: @db_kind, endpoint_encrypted: encrypted}) when is_binary(encrypted) do
    tenant_id |> Crypto.decrypt_secret_or_nil(encrypted) |> repository_from_api() |> is_binary()
  end

  defp stored_github?(_tenant_id, _row), do: false

  defp present_source(tenant_id, row) do
    if stored_github?(tenant_id, row) do
      repository = tenant_id |> Crypto.decrypt_secret_or_nil(row.endpoint_encrypted) |> repository_from_api()
      Map.merge(row, %{kind: @public_kind, repository: repository})
    else
      Map.put(row, :repository, nil)
    end
  end

  @doc """
  Creates or updates a feedback source. `input`: `id`, `app_id`, `name`, `kind`, `endpoint`, `token`, `enabled`.
  Endpoint and token are stored encrypted; blank values keep the stored ones. Returns `{:ok, id}`.
  """
  def save_feedback_source(tenant_id, input, actor) do
    name = String.trim(input[:name] || "")
    existing = get_by_id(FeedbackSource, tenant_id, input[:id])

    public_kind =
      if input[:kind] == @db_kind and stored_github?(tenant_id, existing), do: @public_kind, else: input[:kind]

    app_id = Util.clean(input[:app_id], 200)

    with :ok <- validate_kind(input[:kind]),
         :ok <- validate_source_name(name),
         {:ok, endpoint} <- source_endpoint(public_kind, Util.clean(input[:endpoint], 2000), existing),
         :ok <- validate_source_app(tenant_id, app_id, actor) do
      db_kind = if public_kind == @public_kind, do: @db_kind, else: public_kind
      token = Util.clean(input[:token], 5000)

      attrs =
        %{app_id: app_id, name: name, kind: db_kind, enabled: input[:enabled] != false}
        |> put_secret(:endpoint_encrypted, tenant_id, endpoint)
        |> put_secret(:token_encrypted, tenant_id, token)

      reset? = public_kind == @public_kind and (endpoint != nil or not stored_github?(tenant_id, existing))

      attrs =
        if reset?,
          do: Map.merge(attrs, %{github_backfill_page: 1, github_backfill_complete: false, last_polled_at: nil}),
          else: attrs

      opts = Util.ash_opts(tenant_id, actor)

      result =
        if existing do
          existing |> Ash.Changeset.for_update(:update, attrs) |> Ash.update(opts)
        else
          FeedbackSource
          |> Ash.Changeset.for_create(
            :create,
            Map.merge(%{github_backfill_page: 1, github_backfill_complete: false}, attrs)
          )
          |> Ash.create(opts)
        end

      with {:ok, source} <- result do
        Util.audit(tenant_id, if(existing, do: "feedback_source.updated", else: "feedback_source.created"),
          entity_type: "feedback_source",
          entity_id: source.id,
          actor: actor,
          detail: %{kind: public_kind, appId: app_id}
        )

        {:ok, source.id}
      end
    end
  end

  defp put_secret(attrs, _key, _tenant_id, nil), do: attrs
  defp put_secret(attrs, key, tenant_id, value), do: Map.put(attrs, key, Crypto.encrypt_secret(tenant_id, value))

  defp validate_kind(kind) when kind in @kinds, do: :ok
  defp validate_kind(_), do: {:error, UserError.new("Ungültige Feedback-Quelle.", "Invalid feedback source.")}

  defp validate_source_name(name) do
    if name == "" or String.length(name) > 120,
      do: {:error, UserError.new("Name fehlt oder ist zu lang.", "Name is missing or too long.")},
      else: :ok
  end

  defp source_endpoint(@public_kind, nil, nil),
    do: {:error, UserError.new("GitHub Repository fehlt.", "GitHub repository is missing.")}

  defp source_endpoint(@public_kind, nil, _existing), do: {:ok, nil}
  defp source_endpoint(@public_kind, endpoint, _existing), do: normalize_github_repository(endpoint)
  defp source_endpoint(_kind, nil, _existing), do: {:ok, nil}

  defp source_endpoint(_kind, endpoint, _existing) do
    case ExternalHTTP.validate_external_http_url(endpoint, "Feedback endpoint") do
      {:ok, _} -> {:ok, endpoint}
      error -> error
    end
  end

  defp validate_source_app(_tenant_id, nil, _actor), do: :ok

  defp validate_source_app(tenant_id, app_id, actor) do
    case Apps.fetch(tenant_id, app_id, actor) do
      {:ok, _} -> :ok
      error -> error
    end
  end

  @doc "Deletes a feedback source (and its items)."
  def delete_feedback_source(tenant_id, id, actor) do
    with %FeedbackSource{} = source <- get_by_id(FeedbackSource, tenant_id, id),
         :ok <- Ash.destroy(source, Util.ash_opts(tenant_id, actor)) do
      Util.audit(tenant_id, "feedback_source.deleted", entity_type: "feedback_source", entity_id: id, actor: actor)
      :ok
    else
      nil -> {:error, UserError.new("Feedback-Quelle nicht gefunden.", "Feedback source not found.")}
      error -> error
    end
  end

  defp text_field(value) when is_binary(value), do: value
  defp text_field(value) when is_number(value), do: to_string(value)
  defp text_field(_), do: ""

  defp first_text(item, keys) do
    Enum.find_value(keys, "", fn key ->
      case item[key] do
        value when value not in [nil, "", false, 0] -> text_field(value)
        _ -> nil
      end
    end)
  end

  defp finite_rating(value) when value in [nil, ""], do: nil

  defp finite_rating(value) do
    number =
      cond do
        is_number(value) -> value
        is_binary(value) -> parse_number(value)
        true -> nil
      end

    if number, do: number |> round() |> max(1) |> min(5)
  end

  defp parse_number(value) do
    case Float.parse(String.trim(value)) do
      {n, ""} -> n
      _ -> nil
    end
  end

  defp parse_time(nil), do: nil
  defp parse_time(""), do: nil

  defp parse_time(raw) when is_binary(raw) do
    case DateTime.from_iso8601(raw) do
      {:ok, dt, _} ->
        dt

      _ ->
        case Date.from_iso8601(raw) do
          {:ok, date} -> DateTime.new!(date, ~T[00:00:00], "Etc/UTC")
          _ -> nil
        end
    end
  end

  defp parse_time(_), do: nil

  defp safe_metadata(value) do
    case Jason.encode(value || %{}) do
      {:ok, raw} when byte_size(raw) <= 50_000 -> raw
      {:ok, _} -> ~s({"truncated":true})
      _ -> "{}"
    end
  end

  # Items without an id get a content-derived id, so feeds without ids are not re-imported on every poll.
  defp content_external_id(title, body, author, created_at) do
    digest = :crypto.hash(:sha256, Jason.encode!([title, body, author, created_at && iso_ms(created_at)]))
    "hash:" <> (digest |> Base.encode16(case: :lower) |> String.slice(0, 40))
  end

  defp iso_ms(%DateTime{} = dt), do: dt |> DateTime.truncate(:millisecond) |> DateTime.to_iso8601()

  @doc false
  def normalize_feedback_payload(payload) do
    rows =
      cond do
        is_list(payload) -> payload
        is_map(payload) and is_list(payload["items"]) -> payload["items"]
        is_map(payload) and is_list(payload["data"]) -> payload["data"]
        true -> []
      end

    rows
    |> Enum.take(1000)
    |> Enum.filter(&is_map/1)
    |> Enum.map(fn item ->
      title = item |> first_text(["title", "subject"]) |> Util.clean(1000)
      body = item |> first_text(["body", "text", "message", "content"]) |> String.trim() |> String.slice(0, 30_000)
      author = item |> first_text(["author", "user", "name"]) |> Util.clean(500)
      created_at = item |> first_text(["created_at", "createdAt", "date"]) |> Util.clean(100) |> parse_time()
      id = item |> first_text(["id", "external_id", "externalId"]) |> String.trim()

      %{
        external_id:
          String.slice(if(id == "", do: content_external_id(title, body, author, created_at), else: id), 0, 500),
        title: title,
        body: body,
        rating: finite_rating(item["rating"]),
        author: author,
        version: item |> first_text(["version", "app_version"]) |> Util.clean(200),
        created_at: created_at,
        metadata: safe_metadata(item["metadata"] || item)
      }
    end)
    |> Enum.filter(&(&1.body != ""))
  end

  @doc """
  Polls one source. Returns `{:ok, %{created, updated}}` or `{:error, %UserError{}}` (the error is stored as
  `last_error`). For GitHub sources `last_polled_at` is the incremental cursor and only advances on success.
  """
  def poll_feedback_source(tenant_id, id) do
    case get_by_id(FeedbackSource, tenant_id, id) do
      %FeedbackSource{enabled: true, endpoint_encrypted: encrypted} = source when is_binary(encrypted) ->
        do_poll_source(tenant_id, source)

      _ ->
        {:ok, %{created: 0, updated: 0}}
    end
  end

  defp do_poll_source(tenant_id, source) do
    started_at = Util.now()
    endpoint = Crypto.decrypt_secret_or_nil(tenant_id, source.endpoint_encrypted)
    token = Crypto.decrypt_secret_or_nil(tenant_id, source.token_encrypted)
    github? = stored_github?(tenant_id, source)

    result =
      cond do
        is_nil(endpoint) ->
          {:error, UserError.new("Endpunkt konnte nicht entschlüsselt werden.", "Endpoint could not be decrypted.")}

        github? ->
          poll_github_issues(tenant_id, source, endpoint, token)

        true ->
          poll_json(tenant_id, source, endpoint, token)
      end

    now = Util.now()

    case result do
      {:ok, _} ->
        update_source(tenant_id, source.id,
          last_polled_at: if(github?, do: started_at, else: now),
          last_error: nil,
          updated_at: now
        )

      {:error, error} ->
        update_source(tenant_id, source.id,
          last_polled_at: if(github?, do: source.last_polled_at, else: now),
          last_error: String.slice(error_text(error), 0, 1000),
          updated_at: now
        )
    end

    result
  end

  defp update_source(tenant_id, id, set),
    do: Util.update_all(tenant_id, from(s in "feedback_sources", where: s.id == ^id), set)

  defp error_text(%UserError{de: de}), do: de
  defp error_text(%{__exception__: true} = e), do: Exception.message(e)
  defp error_text(other), do: inspect(other)

  defp ensure_ok(%{status: status}, _label) when status in 200..299, do: :ok

  defp ensure_ok(%{status: status} = response, label) do
    detail = ExternalHTTP.upstream_error_detail(response)
    suffix = if detail == "", do: "", else: ": " <> detail
    {:error, UserError.new("#{label} HTTP #{status}#{suffix}", "#{label} HTTP #{status}#{suffix}")}
  end

  defp poll_json(tenant_id, source, endpoint, token) do
    headers = [{"accept", "application/json"}] ++ if(token, do: [{"authorization", "Bearer " <> token}], else: [])

    with {:ok, response} <-
           ExternalHTTP.request(:get, endpoint,
             headers: headers,
             label: "Feedback endpoint",
             max_body: 5 * 1024 * 1024
           ),
         :ok <- ensure_ok(response, "Feedback endpoint"),
         {:ok, payload} <- ExternalHTTP.json(response, "Feedback response") do
      now = Util.now()

      rows =
        payload
        |> normalize_feedback_payload()
        |> Enum.map(fn item ->
          %{
            id: Util.uuid(),
            source_id: source.id,
            app_id: source.app_id,
            external_id: item.external_id,
            title: item.title,
            body: item.body,
            rating: item.rating,
            author: item.author,
            version: item.version,
            status: "new",
            metadata_json: item.metadata,
            source_created_at: item.created_at,
            created_at: now,
            updated_at: now
          }
        end)

      {:ok, %{created: Util.insert_ignore(tenant_id, "feedback_items", rows), updated: 0}}
    end
  end

  # -- GitHub Issues -------------------------------------------------------------------------------------------------

  defp github_headers(token) do
    [
      {"accept", "application/vnd.github+json"},
      {"user-agent", "MetriOwl/1"},
      {"x-github-api-version", "2022-11-28"}
    ] ++ if(token, do: [{"authorization", "Bearer " <> token}], else: [])
  end

  defp github_json(url, headers, label, max_bytes \\ 5 * 1024 * 1024) do
    with {:ok, response} <- ExternalHTTP.vendor_request(:get, url, headers: headers, max_body: max_bytes, label: label),
         :ok <- ensure_ok(response, label) do
      ExternalHTTP.json(response, label)
    end
  end

  defp github_issue_comments(_repo_api, _number, count, _headers) when count <= 0, do: {:ok, []}

  defp github_issue_comments(repo_api, number, count, headers) do
    last_page = max(1, ceil(count / 100))

    fetch = fn page ->
      case github_json(
             "#{repo_api}/issues/#{number}/comments?per_page=100&page=#{page}",
             headers,
             "GitHub issue comments",
             3 * 1024 * 1024
           ) do
        {:ok, list} when is_list(list) -> {:ok, list}
        {:ok, _} -> {:ok, []}
        error -> error
      end
    end

    with {:ok, rows} <- fetch.(last_page),
         {:ok, rows} <- maybe_previous_page(fetch, rows, last_page) do
      {:ok,
       rows
       |> Enum.take(-20)
       |> Enum.map(fn comment ->
         %{
           id: to_string(comment["id"] || ""),
           author: Util.clean(get_in(comment, ["user", "login"]), 200),
           body: String.slice(to_string(comment["body"] || ""), 0, 1200),
           created_at: Util.clean(comment["created_at"], 100),
           updated_at: Util.clean(comment["updated_at"], 100),
           html_url: Util.clean(comment["html_url"], 1000),
           author_association: Util.clean(comment["author_association"], 100)
         }
       end)}
    end
  end

  defp maybe_previous_page(fetch, rows, last_page) when length(rows) < 20 and last_page > 1 do
    with {:ok, previous} <- fetch.(last_page - 1), do: {:ok, previous ++ rows}
  end

  defp maybe_previous_page(_fetch, rows, _last_page), do: {:ok, rows}

  defp github_issue_page(repo_api, page, headers, since, direction) do
    query =
      [state: "all", sort: "updated", direction: direction, per_page: "100", page: to_string(page)] ++
        if(since, do: [since: since], else: [])

    case github_json("#{repo_api}/issues?" <> URI.encode_query(query), headers, "GitHub issues") do
      {:ok, list} when is_list(list) -> {:ok, list}
      {:ok, _} -> {:ok, []}
      error -> error
    end
  end

  defp issues_only(rows),
    do: Enum.reject(rows, &(is_map(&1) and Map.has_key?(&1, "pull_request") and &1["pull_request"] != nil))

  defp poll_github_issues(tenant_id, source, repo_api, token) do
    case repository_from_api(repo_api) do
      nil ->
        {:error, UserError.new("Ungültiger GitHub Repository-Endpunkt.", "Invalid GitHub repository endpoint.")}

      repository ->
        headers = github_headers(token)

        since =
          source.last_polled_at &&
            source.last_polled_at |> DateTime.add(-120, :second) |> iso_ms()

        with {:ok, incremental, cursor, cursor_page} <- incremental_pages(source, repo_api, headers, since),
             {:ok, backfill, backfill_page, complete} <- backfill_pages(source, repo_api, headers) do
          {created, updated, budget} =
            store_issues(tenant_id, source, repo_api, repository, headers, incremental ++ backfill)

          backfilled = drain_comment_queue(tenant_id, source, repo_api, headers, budget)

          Util.update_all(tenant_id, from(s in "feedback_sources", where: s.id == ^source.id),
            github_backfill_page: backfill_page,
            github_backfill_complete: complete,
            github_sync_cursor: cursor,
            github_sync_page: cursor_page
          )

          {:ok, %{created: created, updated: updated + backfilled}}
        end
    end
  end

  # Incremental sync walks issues updated since the cursor oldest-first. When more pages are pending than the per-run
  # budget, the cursor (last updated_at seen) is persisted and the next run continues there; `since` is inclusive, so
  # the boundary issue is re-read (deduplicated); a full page sharing one timestamp advances the page instead.
  defp incremental_pages(source, repo_api, headers, since) do
    cursor = Util.clean(source.github_sync_cursor)
    page = if cursor, do: max(1, source.github_sync_page || 1), else: 1

    if is_nil(since) and is_nil(cursor) do
      {:ok, [], nil, 1}
    else
      from = cursor || since
      walk_incremental(repo_api, headers, from, page, 0, [], nil)
    end
  end

  defp walk_incremental(repo_api, headers, from, page, fetched, acc, last_updated) do
    if fetched >= github_incremental_pages_per_run() do
      if last_updated && last_updated > from,
        do: {:ok, acc, last_updated, 1},
        else: {:ok, acc, from, page}
    else
      with {:ok, rows} <- github_issue_page(repo_api, page, headers, from, "asc") do
        last_updated =
          Enum.reduce(rows, last_updated, fn issue, latest ->
            at = Util.clean(issue["updated_at"], 100)
            if at && (is_nil(latest) or at > latest), do: at, else: latest
          end)

        acc = acc ++ issues_only(rows)

        if length(rows) < 100,
          do: {:ok, acc, nil, 1},
          else: walk_incremental(repo_api, headers, from, page + 1, fetched + 1, acc, last_updated)
      end
    end
  end

  defp backfill_pages(%{github_backfill_complete: true} = source, _repo_api, _headers),
    do: {:ok, [], max(1, source.github_backfill_page || 1), true}

  defp backfill_pages(source, repo_api, headers) do
    start = max(1, source.github_backfill_page || 1)

    Enum.reduce_while(0..(@backfill_pages_per_run - 1), {:ok, [], 0, false}, fn offset, {:ok, acc, fetched, _} ->
      case github_issue_page(repo_api, start + offset, headers, nil, "desc") do
        {:ok, rows} ->
          acc = acc ++ issues_only(rows)

          if length(rows) < 100,
            do: {:halt, {:ok, acc, fetched + 1, true}},
            else: {:cont, {:ok, acc, fetched + 1, false}}

        error ->
          {:halt, error}
      end
    end)
    |> case do
      {:ok, rows, _fetched, true} -> {:ok, rows, start, true}
      {:ok, rows, fetched, false} when fetched > 0 -> {:ok, rows, start + max(1, fetched - 1), false}
      {:ok, rows, _fetched, false} -> {:ok, rows, start, false}
      error -> error
    end
  end

  defp store_issues(tenant_id, source, repo_api, repository, headers, issues) do
    issues
    |> Enum.reduce({[], MapSet.new()}, fn issue, {list, seen} ->
      key = to_string(issue["id"] || issue["number"] || Util.uuid())
      if MapSet.member?(seen, key), do: {list, seen}, else: {[issue | list], MapSet.put(seen, key)}
    end)
    |> elem(0)
    |> Enum.reverse()
    |> Enum.filter(&(&1["id"] && &1["number"]))
    |> Enum.reduce({0, 0, github_comment_fetches_per_run()}, fn issue, acc ->
      store_issue(tenant_id, source, repo_api, repository, headers, issue, acc)
    end)
  end

  defp store_issue(tenant_id, source, repo_api, repository, headers, issue, {created, updated, budget}) do
    external_id = "github:" <> String.slice(to_string(issue["id"]), 0, 450)
    comments_count = max(0, to_int(issue["comments"]))

    existing =
      Util.one(
        tenant_id,
        from(f in "feedback_items",
          where: f.source_id == ^source.id and f.external_id == ^external_id,
          select: %{
            id: f.id,
            title: f.title,
            body: f.body,
            author: f.author,
            metadata_json: f.metadata_json,
            source_created_at: f.source_created_at,
            updated_at: f.updated_at
          }
        )
      )

    previous = existing && parse_metadata(existing.metadata_json)

    {comments, error, omitted, budget} =
      issue_comments(previous, comments_count, budget, repo_api, issue["number"], headers)

    metadata = safe_metadata(issue_metadata(issue, repository, comments_count, comments, omitted, error))
    title = Util.clean(issue["title"], 1000)

    body =
      case issue["body"] |> to_string() |> String.trim() |> String.slice(0, 30_000) do
        "" -> "(Keine Beschreibung)"
        text -> text
      end

    author = Util.clean(get_in(issue, ["user", "login"]), 500)
    source_created = parse_time(Util.clean(issue["created_at"], 100))
    source_updated = parse_time(Util.clean(issue["updated_at"], 100)) || source_created || Util.now()

    cond do
      is_nil(existing) ->
        Util.insert_ignore(tenant_id, "feedback_items", [
          %{
            id: Util.uuid(),
            source_id: source.id,
            app_id: source.app_id,
            external_id: external_id,
            title: title,
            body: body,
            rating: nil,
            author: author,
            version: nil,
            status: "new",
            metadata_json: metadata,
            source_created_at: source_created,
            created_at: Util.now(),
            updated_at: source_updated
          }
        ])

        {created + 1, updated, budget}

      existing.title != title or existing.body != body or existing.author != author or
        existing.metadata_json != metadata or not same_time?(existing.source_created_at, source_created) or
          not same_time?(existing.updated_at, source_updated) ->
        Util.update_all(tenant_id, from(f in "feedback_items", where: f.id == ^existing.id),
          title: title,
          body: body,
          author: author,
          metadata_json: metadata,
          source_created_at: source_created,
          updated_at: source_updated
        )

        {created, updated + 1, budget}

      true ->
        {created, updated, budget}
    end
  end

  # Same comment count and a complete earlier fetch (e.g. only labels/state changed): keep the stored comments; else
  # fetch within the per-run budget, or mark them omitted for the backfill queue.
  defp issue_comments(_previous, 0, budget, _repo_api, _number, _headers), do: {[], nil, false, budget}

  defp issue_comments(previous, count, budget, repo_api, number, headers) do
    cond do
      reusable_comments?(previous, count) ->
        {previous["comments"], nil, false, budget}

      budget > 0 ->
        case github_issue_comments(repo_api, number, count, headers) do
          {:ok, list} -> {list, nil, false, budget - 1}
          {:error, e} -> {[], String.slice(error_text(e), 0, 500), true, budget - 1}
        end

      true ->
        {[], nil, true, budget}
    end
  end

  defp reusable_comments?(previous, count) do
    is_map(previous) and to_int(previous["comments_count"]) == count and previous["comments_omitted"] != true and
      previous["comments_error"] in [nil, ""] and is_list(previous["comments"])
  end

  defp same_time?(nil, nil), do: true
  defp same_time?(nil, _), do: false
  defp same_time?(_, nil), do: false

  defp same_time?(%NaiveDateTime{} = stored, %DateTime{} = new),
    do: NaiveDateTime.compare(stored, DateTime.to_naive(new)) == :eq

  defp same_time?(stored, new), do: stored == new

  defp issue_metadata(issue, repository, comments_count, comments, omitted, error) do
    milestone = issue["milestone"]

    %{
      provider: "github",
      repository: repository,
      issue_number: to_int(issue["number"]),
      state: Util.clean(issue["state"], 50),
      state_reason: Util.clean(issue["state_reason"], 100),
      locked: issue["locked"] == true,
      labels:
        if(is_list(issue["labels"]), do: issue["labels"], else: [])
        |> Enum.take(50)
        |> Enum.map(fn
          label when is_binary(label) ->
            %{name: label}

          label ->
            %{
              name: Util.clean(label["name"], 200),
              color: Util.clean(label["color"], 20),
              description: Util.clean(label["description"], 500)
            }
        end),
      assignees:
        if(is_list(issue["assignees"]), do: issue["assignees"], else: [])
        |> Enum.take(30)
        |> Enum.map(&%{login: Util.clean(&1["login"], 200), html_url: Util.clean(&1["html_url"], 1000)}),
      milestone:
        if(is_map(milestone),
          do: %{
            number: (to_int(milestone["number"]) > 0 && to_int(milestone["number"])) || nil,
            title: Util.clean(milestone["title"], 500),
            state: Util.clean(milestone["state"], 50),
            due_on: Util.clean(milestone["due_on"], 100),
            html_url: Util.clean(milestone["html_url"], 1000)
          }
        ),
      comments_count: comments_count,
      comments: comments,
      comments_omitted: omitted,
      comments_error: error,
      html_url: Util.clean(issue["html_url"], 1000),
      github_created_at: Util.clean(issue["created_at"], 100),
      github_updated_at: Util.clean(issue["updated_at"], 100),
      closed_at: Util.clean(issue["closed_at"], 100),
      author_association: Util.clean(issue["author_association"], 100)
    }
  end

  defp to_int(value) when is_integer(value), do: value
  defp to_int(value) when is_float(value), do: trunc(value)

  defp to_int(value) when is_binary(value) do
    case Integer.parse(value) do
      {n, _} -> n
      _ -> 0
    end
  end

  defp to_int(_), do: 0

  defp parse_metadata(raw) do
    case Util.json(raw, nil) do
      %{} = map -> map
      _ -> nil
    end
  end

  # Items stored with comments_omitted (budget exhausted or fetch error) get their comments with the remaining
  # budget, most recently updated first (partial index feedback_items_comment_backfill_idx).
  defp drain_comment_queue(_tenant_id, _source, _repo_api, _headers, budget) when budget <= 0, do: 0

  defp drain_comment_queue(tenant_id, source, repo_api, headers, budget) do
    queue =
      Util.all(
        tenant_id,
        from(f in "feedback_items",
          where:
            f.source_id == ^source.id and
              (like(f.metadata_json, ~s(%"comments_omitted":true%)) or like(f.metadata_json, ~s(%"comments_omitted":1%))),
          order_by: [desc: f.updated_at],
          limit: ^budget,
          select: %{id: f.id, metadata_json: f.metadata_json}
        )
      )

    Enum.count(queue, fn item ->
      meta = parse_metadata(item.metadata_json)
      number = meta && to_int(meta["issue_number"])

      if meta && number > 0 do
        next =
          case github_issue_comments(repo_api, number, max(0, to_int(meta["comments_count"])), headers) do
            {:ok, comments} ->
              Map.merge(meta, %{"comments" => comments, "comments_omitted" => false, "comments_error" => nil})

            {:error, error} ->
              attempts = to_int(meta["comments_backfill_attempts"]) + 1

              Map.merge(meta, %{
                "comments_error" => String.slice(error_text(error), 0, 500),
                "comments_backfill_attempts" => attempts,
                "comments_omitted" => attempts < 3
              })
          end

        Util.update_all(tenant_id, from(f in "feedback_items", where: f.id == ^item.id),
          metadata_json: safe_metadata(next)
        )

        true
      else
        false
      end
    end)
  end

  @doc "Polls every enabled source with an endpoint. Returns `%{checked, created, updated, failed}`."
  def poll_all_feedback_sources(tenant_id) do
    ids =
      Util.all(
        tenant_id,
        from(s in "feedback_sources", where: s.enabled == true and not is_nil(s.endpoint_encrypted), select: s.id)
      )

    Enum.reduce(ids, %{checked: length(ids), created: 0, updated: 0, failed: 0}, fn id, acc ->
      case poll_feedback_source(tenant_id, id) do
        {:ok, result} -> %{acc | created: acc.created + result.created, updated: acc.updated + result.updated}
        _ -> %{acc | failed: acc.failed + 1}
      end
    end)
  end

  # ---------------------------------------------------------------------------------------------------------------
  # Inbox
  # ---------------------------------------------------------------------------------------------------------------

  @doc """
  Adds feedback manually (`source_id`, `app_id`, `title`, `body`, `rating`, `author`, `version`). The source's app
  wins; a different submitted app is rejected. Returns `{:ok, id}`.
  """
  def add_manual_feedback(tenant_id, input, actor) do
    body = String.trim(input[:body] || "")
    source = get_by_id(FeedbackSource, tenant_id, input[:source_id])
    submitted_app = Util.clean(input[:app_id], 200)

    cond do
      body == "" ->
        {:error, UserError.new("Feedbacktext fehlt.", "Feedback text is missing.")}

      String.length(body) > 30_000 ->
        {:error, UserError.new("Feedbacktext ist zu lang.", "Feedback text is too long.")}

      is_nil(source) ->
        {:error, UserError.new("Feedback-Quelle nicht gefunden.", "Feedback source not found.")}

      source.app_id && submitted_app && source.app_id != submitted_app ->
        {:error,
         UserError.new(
           "Feedback-App stimmt nicht mit der Quelle überein.",
           "The feedback app does not match the source."
         )}

      true ->
        insert_manual(tenant_id, source, submitted_app, body, input, actor)
    end
  end

  defp insert_manual(tenant_id, source, submitted_app, body, input, actor) do
    app_id = source.app_id || submitted_app

    with :ok <- validate_source_app(tenant_id, app_id, actor) do
      id = Util.uuid()
      now = Util.now()

      result =
        FeedbackItem
        |> Ash.Changeset.for_create(:create, %{
          id: id,
          source_id: source.id,
          app_id: app_id,
          external_id: "manual:#{id}",
          title: Util.clean(input[:title], 1000),
          body: body,
          rating: finite_rating(input[:rating]),
          author: Util.clean(input[:author], 500),
          version: Util.clean(input[:version], 200),
          status: "new",
          metadata_json: "{}",
          source_created_at: now
        })
        |> Ash.create(Util.ash_opts(tenant_id, actor))

      with {:ok, item} <- result do
        Util.audit(tenant_id, "feedback_item.created", entity_type: "feedback_item", entity_id: item.id, actor: actor)
        {:ok, item.id}
      end
    end
  end

  # ---------------------------------------------------------------------------------------------------------------
  # System feedback (interface for other areas: no actor check, system work only)
  # ---------------------------------------------------------------------------------------------------------------

  @system_kinds ["in_app", "support_github"]
  @system_source_names %{"in_app" => "In-App", "support_github" => "GitHub (Support)"}

  @doc """
  The feedback entry of the GitHub issue `issue_id` (GitHub's global id) of `repo` (`owner/name`) from a feedback source
  of kind "GitHub Issues" that polls this repository, or `nil` (change `add-github-issues-inbox`: a GitHub
  conversation of the support inbox links this entry instead of adding a second one). Returns the item id.
  """
  def github_issue_item(tenant_id, repo, issue_id)
      when is_binary(tenant_id) and is_binary(repo) and is_integer(issue_id) do
    wanted = String.downcase(repo)
    external_id = "github:#{issue_id}"

    source_ids =
      FeedbackSource
      |> Ash.Query.filter(kind == ^@db_kind)
      |> Ash.read!(Util.system(tenant_id))
      |> Enum.filter(fn source ->
        repository =
          tenant_id |> Crypto.decrypt_secret_or_nil(source.endpoint_encrypted) |> repository_from_api()

        is_binary(repository) and String.downcase(repository) == wanted
      end)
      |> Enum.map(& &1.id)

    case source_ids do
      [] ->
        nil

      ids ->
        FeedbackItem
        |> Ash.Query.filter(source_id in ^ids and external_id == ^external_id)
        |> Ash.Query.limit(1)
        |> Ash.read_one!(Util.system(tenant_id))
        |> case do
          %FeedbackItem{id: id} -> id
          nil -> nil
        end
    end
  end

  def github_issue_item(_tenant_id, _repo, _issue_id), do: nil

  @doc """
  The built-in feedback source of `kind` (`"in_app"` or `"support_github"`, written by the support area) of an app; created on first use
  without endpoint (never polled). `{:ok, source_id}` or `{:error, UserError}` (unknown kind or app). Safe against
  concurrent calls: at most one source per app and kind.
  """
  def ensure_system_source(tenant_id, app_id, kind) when is_binary(tenant_id) and is_binary(app_id) do
    cond do
      kind not in @system_kinds ->
        {:error, UserError.new("Ungültige Feedback-Quelle.", "Invalid feedback source.")}

      is_nil(Apps.get(tenant_id, app_id)) ->
        {:error, UserError.new("App nicht gefunden.", "App not found.")}

      true ->
        MetriOwl.KeyLock.with_lock("feedback-system-source:#{tenant_id}:#{app_id}:#{kind}", fn ->
          case system_source(tenant_id, app_id, kind) do
            %FeedbackSource{id: id} -> {:ok, id}
            nil -> create_system_source(tenant_id, app_id, kind)
          end
        end)
    end
  end

  defp system_source(tenant_id, app_id, kind) do
    FeedbackSource
    |> Ash.Query.filter(app_id == ^app_id and kind == ^kind)
    |> Ash.Query.sort(created_at: :asc, id: :asc)
    |> Ash.Query.limit(1)
    |> Ash.read_one!(Util.system(tenant_id))
  end

  defp create_system_source(tenant_id, app_id, kind) do
    with {:ok, source} <-
           FeedbackSource
           |> Ash.Changeset.for_create(:create, %{
             app_id: app_id,
             name: @system_source_names[kind],
             kind: kind,
             enabled: true,
             github_backfill_page: 1,
             github_backfill_complete: false
           })
           |> Ash.create(Util.system(tenant_id)) do
      Util.audit(tenant_id, "feedback_source.created",
        entity_type: "feedback_source",
        entity_id: source.id,
        actor: "system",
        detail: %{kind: kind, appId: app_id}
      )

      {:ok, source.id}
    end
  end

  @doc """
  Adds one feedback entry to a system source (`ensure_system_source/3`). `input`: `external_id` (required, e.g. the
  conversation id; adding the same one again returns the existing entry), `title`, `body`, `version`, `author`,
  `metadata` (map, e.g. category and link), `created_at`. The entry belongs to the app of the source and starts as
  `new`. Returns `{:ok, item_id}` or `{:error, UserError}`.
  """
  def add_system_feedback(tenant_id, source_id, input) when is_binary(tenant_id) and is_binary(source_id) do
    external_id = Util.clean(input[:external_id], 200)

    with %FeedbackSource{kind: kind} = source when kind in @system_kinds <-
           get_by_id(FeedbackSource, tenant_id, source_id),
         true <- not is_nil(external_id) || {:error, UserError.new("Kennung fehlt.", "The external id is missing.")} do
      case existing_item(tenant_id, source.id, external_id) do
        %FeedbackItem{id: id} ->
          {:ok, id}

        nil ->
          now = Util.now()

          with {:ok, item} <-
                 FeedbackItem
                 |> Ash.Changeset.for_create(:create, %{
                   source_id: source.id,
                   app_id: source.app_id,
                   external_id: external_id,
                   title: Util.clean(input[:title], 1000),
                   body: input[:body] |> text_field() |> String.slice(0, 30_000),
                   author: Util.clean(input[:author], 500),
                   version: Util.clean(input[:version], 200),
                   status: "new",
                   metadata_json: safe_metadata(input[:metadata]),
                   source_created_at: input[:created_at] || now
                 })
                 |> Ash.create(Util.system(tenant_id)) do
            {:ok, item.id}
          end
      end
    else
      nil -> {:error, UserError.new("Feedback-Quelle nicht gefunden.", "Feedback source not found.")}
      %FeedbackSource{} -> {:error, UserError.new("Ungültige Feedback-Quelle.", "Invalid feedback source.")}
      {:error, _} = error -> error
    end
  end

  defp existing_item(tenant_id, source_id, external_id) do
    FeedbackItem
    |> Ash.Query.filter(source_id == ^source_id and external_id == ^external_id)
    |> Ash.Query.limit(1)
    |> Ash.read_one!(Util.system(tenant_id))
  end

  @doc """
  Deletes feedback entries of system sources by id (the support area removes the entry of a deleted conversation).
  Entries of other sources (GitHub, JSON endpoints, manual) are never touched. Links to feature requests and other
  entities go with the entry. Returns the number of deleted entries.
  """
  def delete_system_feedback(_tenant_id, []), do: 0

  def delete_system_feedback(tenant_id, item_ids) when is_binary(tenant_id) and is_list(item_ids) do
    ids = Enum.filter(item_ids, &is_binary/1)

    Util.delete_all(
      tenant_id,
      from(f in "feedback_items",
        join: s in "feedback_sources",
        on: s.id == f.source_id,
        where: f.id in ^ids and s.kind in ^@system_kinds
      )
    )
  end

  @doc "Feedback item visible to the actor."
  def get_item(tenant_id, id, actor \\ nil) do
    case is_binary(id) && Ash.get(FeedbackItem, id, Util.ash_opts(tenant_id, actor) ++ [not_found_error?: false]) do
      {:ok, %FeedbackItem{} = item} -> {:ok, item}
      _ -> {:error, UserError.new("Feedback nicht gefunden.", "Feedback not found.")}
    end
  end

  @doc "Links a feedback item to a feature request, incident, known issue or review of the same app."
  def link_feedback_item(tenant_id, input, actor) do
    entity_type = input[:entity_type]
    entity_id = String.slice(input[:entity_id] || "", 0, 200)

    with :ok <- validate_link_type(entity_type),
         {:ok, item} <- get_item(tenant_id, input[:feedback_item_id], actor),
         {:ok, target_app} <- linked_entity_app(tenant_id, entity_type, input[:entity_id]),
         :ok <- same_app(item.app_id, target_app),
         {:ok, _} <- create_link(tenant_id, item.id, entity_type, entity_id, actor),
         {:ok, _} <-
           item |> Ash.Changeset.for_update(:update, %{status: "linked"}) |> Ash.update(Util.ash_opts(tenant_id, actor)) do
      Util.audit(tenant_id, "feedback_item.linked",
        entity_type: "feedback_item",
        entity_id: item.id,
        actor: actor,
        detail: %{targetType: entity_type, targetId: entity_id}
      )

      :ok
    end
  end

  defp validate_link_type(type) when type in ["feature_request", "incident", "known_issue", "review"], do: :ok
  defp validate_link_type(_), do: {:error, UserError.new("Ungültiges Link-Ziel.", "Invalid link target.")}

  defp linked_entity_app(tenant_id, type, id) when is_binary(id) and id != "" do
    table =
      case type do
        "feature_request" -> "feature_requests"
        "incident" -> "incidents"
        "known_issue" -> "known_issues"
        "review" -> "reviews"
      end

    case Util.one(tenant_id, from(t in table, where: t.id == ^id, select: t.app_id)) do
      nil -> {:error, UserError.new("Link-Ziel wurde nicht gefunden.", "Link target was not found.")}
      app_id -> {:ok, app_id}
    end
  end

  defp linked_entity_app(_tenant_id, _type, _id),
    do: {:error, UserError.new("Link-Ziel wurde nicht gefunden.", "Link target was not found.")}

  defp same_app(nil, _target), do: :ok
  defp same_app(app, app), do: :ok

  defp same_app(_, _),
    do:
      {:error,
       UserError.new(
         "Feedback und Link-Ziel gehören nicht zur selben App.",
         "Feedback and link target do not belong to the same app."
       )}

  defp create_link(tenant_id, item_id, type, entity_id, actor) do
    existing =
      FeedbackLink
      |> Ash.Query.filter(feedback_item_id == ^item_id and entity_type == ^type and entity_id == ^entity_id)
      |> Ash.read_one!(Util.system(tenant_id))

    if existing do
      {:ok, existing}
    else
      FeedbackLink
      |> Ash.Changeset.for_create(:create, %{feedback_item_id: item_id, entity_type: type, entity_id: entity_id})
      |> Ash.create(Util.ash_opts(tenant_id, actor))
    end
  end

  @doc "Sets the status of a feedback item (new, triaged, linked, resolved, ignored)."
  def set_feedback_status(tenant_id, id, status, actor) do
    if status in @statuses do
      with {:ok, item} <- get_item(tenant_id, id, actor),
           {:ok, _} <-
             item |> Ash.Changeset.for_update(:update, %{status: status}) |> Ash.update(Util.ash_opts(tenant_id, actor)) do
        Util.audit(tenant_id, "feedback_item.status_changed",
          entity_type: "feedback_item",
          entity_id: id,
          actor: actor,
          detail: %{status: status}
        )

        :ok
      end
    else
      {:error, UserError.new("Ungültiger Feedback-Status.", "Invalid feedback status.")}
    end
  end

  @doc """
  Inbox rows (new, triaged, linked first, then by latest activity) with source and app names. `app_ids` (viewer's
  apps, `nil` = all) is applied in SQL before the limit; app-less feedback stays included (pages show it to admins).
  """
  def inbox(tenant_id, limit \\ 200, app_ids \\ nil) do
    limit = limit |> max(1) |> min(500)

    query =
      from f in "feedback_items",
        join: s in "feedback_sources",
        on: s.id == f.source_id,
        left_join: a in "apps",
        on: a.id == f.app_id,
        order_by: [
          asc:
            fragment(
              "CASE ? WHEN 'new' THEN 0 WHEN 'triaged' THEN 1 WHEN 'linked' THEN 2 ELSE 3 END",
              f.status
            ),
          desc: fragment("COALESCE(?, ?, ?)", f.updated_at, f.source_created_at, f.created_at)
        ],
        limit: ^limit,
        select: %{
          id: f.id,
          source_id: f.source_id,
          app_id: f.app_id,
          external_id: f.external_id,
          title: f.title,
          body: f.body,
          rating: f.rating,
          author: f.author,
          version: f.version,
          status: f.status,
          metadata_json: f.metadata_json,
          source_created_at: f.source_created_at,
          created_at: f.created_at,
          updated_at: f.updated_at,
          source_name: s.name,
          source_kind: s.kind,
          source_endpoint_encrypted: s.endpoint_encrypted,
          app_name: a.name
        }

    query = if app_ids, do: where(query, [f], is_nil(f.app_id) or f.app_id in ^app_ids), else: query

    tenant_id
    |> Util.all(query)
    |> Enum.map(fn row ->
      kind =
        if stored_github?(tenant_id, %{kind: row.source_kind, endpoint_encrypted: row.source_endpoint_encrypted}),
          do: @public_kind,
          else: row.source_kind

      row |> Map.delete(:source_endpoint_encrypted) |> Map.put(:source_kind, kind)
    end)
  end

  @doc "Feedback sources (enabled first, by name) with app name and public kind; secrets are never returned."
  def list_sources(tenant_id) do
    tenant_id
    |> Util.all(
      from(s in "feedback_sources",
        left_join: a in "apps",
        on: a.id == s.app_id,
        order_by: [desc: s.enabled, asc: s.name],
        select: %{
          id: s.id,
          app_id: s.app_id,
          name: s.name,
          kind: s.kind,
          endpoint_encrypted: s.endpoint_encrypted,
          enabled: s.enabled,
          last_polled_at: s.last_polled_at,
          last_error: s.last_error,
          app_name: a.name
        }
      )
    )
    |> Enum.map(&(tenant_id |> present_source(&1) |> Map.delete(:endpoint_encrypted)))
  end
end
