defmodule MetriOwl.Reviews.WorkQueue do
  @moduledoc """
  The /reviews work queue (`src/lib/review-work-queue.ts`): scopes, filters, localized search aliases, Unicode-aware
  search, sorts, scope counts, id selection for "select all matching", export
  rows and the headline summary used by the dashboard and Inbox Zero.

  Access filtering is part of every query: reads run with the actor, so the Review read policy restricts the rows to
  the actor's apps before LIMIT/COUNT.
  """

  require Ash.Query
  require Ash.Sort

  alias MetriOwl.Actor
  alias MetriOwl.Reviews.{Display, Review}
  alias MetriOwl.Tenancy
  alias MetriOwlWeb.UILabels

  @scopes ~w(all open mine unassigned overdue)
  @sorts ~w(date_desc date_asc rating_desc rating_asc sla_asc)
  @status_values ~w(imported new notified draft_ready awaiting_approval approved pending_publish published snoozed ignored no_reply failed error publish_failed)
  @priority_values ~w(low normal high urgent)
  @route_values ~w(general support development)
  @status_groups %{"new" => ["new", "notified"], "no_reply" => ["no_reply", "ignored"]}
  @query_keys ~w(scope q app version rating status assignee label language priority route sort)

  def scopes, do: @scopes
  def sorts, do: @sorts
  def query_keys, do: @query_keys

  def parse_scope(value) when value in @scopes, do: value
  def parse_scope(_), do: "all"

  @doc "/reviews query params → filters (scope defaults to \"open\")."
  def parse_params(params, locale \\ "de") do
    params = Map.new(params, fn {k, v} -> {to_string(k), v} end)
    get = fn key -> params |> Map.get(key, "") |> to_string() end
    rating = parse_int(get.("rating"))

    %{
      scope: if(get.("scope") != "", do: parse_scope(get.("scope")), else: "open"),
      query: String.trim(get.("q")),
      app_id: get.("app"),
      app_version: get.("version"),
      rating: if(rating in 1..5, do: rating, else: 0),
      status: get.("status"),
      assignee_id: get.("assignee"),
      label_id: get.("label"),
      language: normalize_language(get.("language")),
      priority: if(get.("priority") in @priority_values, do: get.("priority"), else: ""),
      route: if(get.("route") in @route_values, do: get.("route"), else: ""),
      sort: if(get.("sort") in @sorts, do: get.("sort"), else: "date_desc"),
      locale: locale
    }
  end

  defp parse_int(value) do
    case Integer.parse(to_string(value)) do
      {n, _} -> n
      :error -> 0
    end
  end

  @doc "Query string (without page) for the filters, in the same key order as the Node.js version."
  def query_string(filters, opts \\ []) do
    pairs = [
      {"scope", if(Keyword.get(opts, :scope, true), do: filters.scope)},
      {"q", filters.query},
      {"app", filters.app_id},
      {"version", filters.app_version},
      {"rating", if(filters.rating > 0, do: Integer.to_string(filters.rating))},
      {"status", filters.status},
      {"assignee", filters.assignee_id},
      {"label", filters.label_id},
      {"language", Map.get(filters, :language, "")},
      {"priority", filters.priority},
      {"route", filters.route},
      {"sort", if(filters.sort == "date_desc", do: nil, else: filters.sort)}
    ]

    pairs |> Enum.reject(fn {_k, v} -> v in [nil, ""] end) |> URI.encode_query()
  end

  # ------------------------------------------------------------------------------------------------ query building

  defp base_query(filters, now) do
    Review
    |> apply_search(filters, now)
    |> filter_if(filters.app_id != "", fn q, v -> Ash.Query.filter(q, app_id == ^v) end, filters.app_id)
    |> filter_if(filters.app_version != "", fn q, v -> Ash.Query.filter(q, app_version == ^v) end, filters.app_version)
    |> filter_if(filters.rating in 1..5, fn q, v -> Ash.Query.filter(q, rating == ^v) end, filters.rating)
    |> filter_if(filters.status != "", fn q, v -> Ash.Query.filter(q, status in ^v) end, status_group(filters.status))
    |> assignee_filter(filters.assignee_id)
    |> filter_if(
      filters.label_id != "",
      fn q, v -> Ash.Query.filter(q, exists(label_assignments, label_id == ^v)) end,
      filters.label_id
    )
    |> language_filter(Map.get(filters, :language, ""))
    |> filter_if(
      filters.priority != "",
      fn q, v -> Ash.Query.filter(q, exists(triage_state, priority == ^v)) end,
      filters.priority
    )
    |> filter_if(
      filters.route != "",
      fn q, v -> Ash.Query.filter(q, exists(triage_state, route == ^v)) end,
      filters.route
    )
  end

  # "de" matches "de", "de-AT" and "de_AT" (BCP 47 from the AI, Google's reviewerLanguage with underscore).
  defp language_filter(query, ""), do: query

  defp language_filter(query, code) do
    dash = code <> "-%"
    underscore = code <> "\\_%"

    Ash.Query.filter(
      query,
      fragment("lower(?)", detected_language) == ^code or ilike(detected_language, ^dash) or
        ilike(detected_language, ^underscore)
    )
  end

  @doc ~s|Primary language subtag in lower case ("de-AT" → "de"), "" for anything else.|
  def normalize_language(value) do
    case Regex.run(~r/^\s*([A-Za-z]{2,3})(?:[-_][A-Za-z0-9]+)*\s*$/, to_string(value)) do
      [_, code] -> String.downcase(code)
      _ -> ""
    end
  end

  defp filter_if(query, true, fun, value), do: fun.(query, value)
  defp filter_if(query, _false, _fun, _value), do: query

  defp assignee_filter(query, ""), do: query
  defp assignee_filter(query, "unassigned"), do: Ash.Query.filter(query, is_nil(assigned_user_id))
  defp assignee_filter(query, id), do: Ash.Query.filter(query, assigned_user_id == ^id)

  defp status_group(status), do: Map.get(@status_groups, Display.canonical_status(status), [status])

  defp apply_search(query, %{query: ""}, _now), do: query

  defp apply_search(query, %{query: raw, locale: locale}, now) do
    pattern = "%" <> escape_like(raw) <> "%"
    aliases = search_aliases(raw, locale)
    alias_statuses = aliases.statuses
    alias_priorities = aliases.priorities
    alias_routes = aliases.routes
    overdue? = aliases.overdue
    closed = Display.closed_statuses()

    # PostgreSQL 17's built-in UTF-8 collation makes case folding independent of the database's default locale.
    Ash.Query.filter(
      query,
      fragment("?::text COLLATE pg_catalog.pg_c_utf8 ILIKE ?", id, ^pattern) or
        fragment("?::text COLLATE pg_catalog.pg_c_utf8 ILIKE ?", title, ^pattern) or
        fragment("?::text COLLATE pg_catalog.pg_c_utf8 ILIKE ?", body, ^pattern) or
        fragment("?::text COLLATE pg_catalog.pg_c_utf8 ILIKE ?", reviewer_nickname, ^pattern) or
        fragment("?::text COLLATE pg_catalog.pg_c_utf8 ILIKE ?", territory, ^pattern) or
        fragment("?::text COLLATE pg_catalog.pg_c_utf8 ILIKE ?", app_version, ^pattern) or
        fragment("?::text COLLATE pg_catalog.pg_c_utf8 ILIKE ?", platform, ^pattern) or
        fragment("?::text COLLATE pg_catalog.pg_c_utf8 ILIKE ?", published_response_body, ^pattern) or
        fragment("?::text COLLATE pg_catalog.pg_c_utf8 ILIKE ?", status, ^pattern) or
        exists(app, fragment("?::text COLLATE pg_catalog.pg_c_utf8 ILIKE ?", name, ^pattern)) or
        exists(assigned_user, fragment("?::text COLLATE pg_catalog.pg_c_utf8 ILIKE ?", display_name, ^pattern)) or
        exists(
          triage_state,
          fragment("?::text COLLATE pg_catalog.pg_c_utf8 ILIKE ?", priority, ^pattern) or
            fragment("?::text COLLATE pg_catalog.pg_c_utf8 ILIKE ?", route, ^pattern)
        ) or
        exists(
          label_assignments,
          label.enabled == true and fragment("?::text COLLATE pg_catalog.pg_c_utf8 ILIKE ?", label.name, ^pattern)
        ) or
        status in ^alias_statuses or
        exists(triage_state, priority in ^alias_priorities or route in ^alias_routes) or
        (^overdue? and not is_nil(sla_due_at) and sla_due_at <= ^now and status not in ^closed)
    )
  end

  defp escape_like(value), do: String.replace(value, ~r/[\\%_]/, fn match -> "\\" <> match end)

  defp search_aliases(raw, locale) do
    q = String.downcase(raw)

    %{
      statuses: Enum.filter(@status_values, &contains?(UILabels.review_status_label(&1, locale), q)),
      priorities: Enum.filter(@priority_values, &contains?(UILabels.priority_label(&1, locale), q)),
      routes: Enum.filter(@route_values, &contains?(UILabels.route_label(&1, locale), q)),
      overdue: String.contains?(if(locale == "en", do: "sla overdue", else: "sla überfällig"), q)
    }
  end

  defp contains?(label, q), do: label |> String.downcase() |> String.contains?(q)

  defp scope_query(query, scope, user_id, now) do
    closed = Display.closed_statuses()

    case scope do
      "open" ->
        Ash.Query.filter(query, status not in ^closed and (is_nil(snoozed_until) or snoozed_until <= ^now))

      "mine" ->
        Ash.Query.filter(
          query,
          assigned_user_id == ^user_id and status not in ^closed and
            (is_nil(snoozed_until) or snoozed_until <= ^now)
        )

      "unassigned" ->
        Ash.Query.filter(
          query,
          is_nil(assigned_user_id) and status not in ^closed and (is_nil(snoozed_until) or snoozed_until <= ^now)
        )

      "overdue" ->
        Ash.Query.filter(query, not is_nil(sla_due_at) and sla_due_at <= ^now and status not in ^closed)

      _ ->
        query
    end
  end

  defp sort_query(query, sort) do
    effective = Ash.Sort.expr_sort(fragment("COALESCE(?, ?)", apple_created_at, created_at), :utc_datetime_usec)

    sorts =
      case sort do
        "date_asc" -> [{effective, :asc}, {:id, :asc}]
        "rating_desc" -> [{:rating, :desc}, {effective, :desc}, {:id, :desc}]
        "rating_asc" -> [{:rating, :asc}, {effective, :desc}, {:id, :desc}]
        "sla_asc" -> [{:sla_due_at, :asc_nils_last}, {effective, :desc}, {:id, :desc}]
        _ -> [{effective, :desc}, {:id, :desc}]
      end

    Ash.Query.sort(query, sorts)
  end

  defp scoped(actor, filters, now) do
    filters
    |> base_query(now)
    |> scope_query(filters.scope, actor.user_id, now)
  end

  defp opts(%Actor{} = actor), do: Tenancy.opts(actor)

  defp count(query, actor), do: Ash.count!(query, opts(actor))

  # ------------------------------------------------------------------------------------------------ public queries

  @doc """
  One page of the work queue. Returns `%{rows, labels_by_review, scope_counts, matched_count, total_pages,
  current_page, page_start, page_end, statuses, versions, has_accessible_reviews}`.
  """
  def query(%Actor{} = actor, filters, opts \\ []) do
    now = Keyword.get(opts, :now, DateTime.utc_now())
    page_size = Keyword.get(opts, :page_size, 50)
    requested_page = max(1, Keyword.get(opts, :page, 1))
    base = base_query(filters, now)

    scope_counts =
      Map.new(@scopes, fn scope ->
        {scope_key(scope), base |> scope_query(scope, actor.user_id, now) |> count(actor)}
      end)

    matched = Map.fetch!(scope_counts, scope_key(filters.scope))
    total_pages = max(1, ceil_div(matched, page_size))
    current_page = requested_page |> max(1) |> min(total_pages)
    offset = (current_page - 1) * page_size

    rows =
      base
      |> scope_query(filters.scope, actor.user_id, now)
      |> sort_query(filters.sort)
      |> Ash.Query.offset(offset)
      |> Ash.Query.limit(page_size)
      |> Ash.Query.load([:app, :assigned_user, :triage_state, label_assignments: :label])
      |> Ash.read!(opts(actor))

    statuses =
      Review
      |> Ash.Query.distinct([:status])
      |> Ash.Query.select([:status])
      |> Ash.read!(opts(actor))
      # TS: ORDER BY the stored status, then canonicalize (first occurrence wins)
      |> Enum.map(& &1.status)
      |> Enum.sort()
      |> Enum.map(&Display.canonical_status/1)
      |> Enum.uniq()

    %{
      rows: rows,
      labels_by_review: Map.new(rows, &{&1.id, label_names(&1)}),
      scope_counts: scope_counts,
      matched_count: matched,
      total_pages: total_pages,
      current_page: current_page,
      page_start: if(matched > 0, do: offset + 1, else: 0),
      page_end: offset + length(rows),
      statuses: statuses,
      versions: versions(actor, filters.app_id),
      languages: languages(actor),
      has_accessible_reviews: statuses != []
    }
  end

  defp ceil_div(a, b), do: div(a + b - 1, b)

  @doc """
  Rows `offset..offset+limit` of the filtered view in view order (API paging) with app, assignee, triage state and
  labels loaded. Returns `%{rows, more?}`; `more?` is true when further rows follow.
  """
  def page(%Actor{} = actor, filters, offset, limit, opts \\ []) do
    now = Keyword.get(opts, :now, DateTime.utc_now())
    limit = max(1, limit)

    rows =
      actor
      |> scoped(filters, now)
      |> sort_query(filters.sort)
      |> Ash.Query.offset(max(0, offset))
      |> Ash.Query.limit(limit + 1)
      |> Ash.Query.load([:app, :assigned_user, :triage_state, label_assignments: :label])
      |> Ash.read!(opts(actor))

    %{rows: Enum.take(rows, limit), more?: length(rows) > limit}
  end

  @scope_keys %{"all" => :all, "open" => :open, "mine" => :mine, "unassigned" => :unassigned, "overdue" => :overdue}

  @doc "Atom key of a scope in `scope_counts`."
  def scope_key(scope), do: Map.fetch!(@scope_keys, scope)

  @doc "Enabled label names of a loaded review, sorted case-insensitively."
  def label_names(%Review{label_assignments: assignments}) when is_list(assignments) do
    assignments
    |> Enum.map(& &1.label)
    |> Enum.filter(&(&1 && &1.enabled))
    |> Enum.map(& &1.name)
    |> Enum.sort_by(&String.downcase/1)
  end

  def label_names(_), do: []

  # Languages that occur among the actor's reviews, as primary subtags.
  defp languages(actor) do
    Review
    |> Ash.Query.filter(not is_nil(detected_language) and detected_language != "")
    |> Ash.Query.distinct([:detected_language])
    |> Ash.Query.select([:detected_language])
    |> Ash.read!(opts(actor))
    |> Enum.map(&normalize_language(&1.detected_language))
    |> Enum.reject(&(&1 == ""))
    |> Enum.uniq()
    |> Enum.sort()
  end

  defp versions(actor, app_id) do
    Review
    |> Ash.Query.filter(not is_nil(app_version) and app_version != "")
    |> then(&if(app_id != "", do: Ash.Query.filter(&1, app_id == ^app_id), else: &1))
    |> Ash.Query.distinct([:app_version])
    |> Ash.Query.select([:app_version])
    |> Ash.read!(opts(actor))
    |> Enum.map(& &1.app_version)
    |> Enum.sort(&(version_compare(&1, &2) != :lt))
  end

  @doc "Natural (numeric-aware) comparison of version strings."
  def version_compare(a, b) do
    split = fn v -> Regex.split(~r/(\d+)/, v, include_captures: true, trim: true) |> Enum.map(&to_part/1) end
    compare_parts(split.(a), split.(b))
  end

  defp to_part(part) do
    case Integer.parse(part) do
      {n, ""} -> {0, n}
      _ -> {1, part}
    end
  end

  defp compare_parts([], []), do: :eq
  defp compare_parts([], _), do: :lt
  defp compare_parts(_, []), do: :gt

  defp compare_parts([a | ra], [b | rb]) do
    cond do
      a == b -> compare_parts(ra, rb)
      a < b -> :lt
      true -> :gt
    end
  end

  @doc "First `limit` rows of a scope (dashboard panels)."
  def list_rows(%Actor{} = actor, scope, sort, limit) do
    now = DateTime.utc_now()
    filters = Map.merge(parse_params(%{}), %{scope: scope, sort: sort})

    actor
    |> scoped(filters, now)
    |> sort_query(sort)
    |> Ash.Query.limit(max(1, limit))
    |> Ash.Query.load([:app])
    |> Ash.read!(opts(actor))
  end

  @doc "Ids of a filtered view in view order, capped (\"select all N matching\")."
  def ids_for_filters(%Actor{} = actor, filters, limit) do
    actor
    |> scoped(filters, DateTime.utc_now())
    |> sort_query(filters.sort)
    |> Ash.Query.select([:id])
    |> Ash.Query.limit(max(1, limit))
    |> Ash.read!(opts(actor))
    |> Enum.map(& &1.id)
  end

  @doc "Number of rows an export would contain."
  def count_export_rows(%Actor{} = actor, filters) do
    actor |> scoped(filters, DateTime.utc_now()) |> count(actor)
  end

  @doc "All ids of the filtered view in view order (stable snapshot for chunked exports)."
  def export_ids(%Actor{} = actor, filters) do
    actor
    |> scoped(filters, DateTime.utc_now())
    |> sort_query(filters.sort)
    |> Ash.Query.select([:id])
    |> Ash.read!(opts(actor))
    |> Enum.map(& &1.id)
  end

  @doc "Lazily loads export rows in chunks of 500 (keeps the id order)."
  def export_stream(%Actor{} = actor, ids) do
    ids
    |> Stream.chunk_every(500)
    |> Stream.flat_map(fn chunk ->
      by_id =
        Review
        |> Ash.Query.filter(id in ^chunk)
        |> Ash.Query.load([:app, :assigned_user, :triage_state, label_assignments: :label])
        |> Ash.read!(opts(actor))
        |> Map.new(&{&1.id, &1})

      chunk |> Enum.map(&Map.get(by_id, &1)) |> Enum.reject(&is_nil/1)
    end)
  end

  @doc """
  Counts and the first rows for the compact overview of the API (`GET /v1/home/summary`), with the definitions of the
  scope tabs: `%{open, mine, overdue, due_today, top_scope, top}`. `due_today` counts open reviews whose deadline is
  still ahead but falls before `:day_end` (end of the viewer's day; without it 0). `top` holds up to `:limit` (3)
  reviews (app loaded) in work-queue order (newest first) of the scope `"mine"` when reviews are assigned to the
  actor, otherwise of `"open"` (`top_scope`). Options: `:app_id` (one app), `:app_ids` (several apps, wins over
  `:app_id`), `:scope` (`"auto"` as described, `"mine"` or `"open"` for a fixed scope of `top`), `:now`, `:day_end`,
  `:limit`. Access filtering as in every query here: only the actor's apps.
  """
  def home(%Actor{} = actor, opts \\ []) do
    now = Keyword.get(opts, :now, DateTime.utc_now())
    day_end = Keyword.get(opts, :day_end)
    limit = max(1, Keyword.get(opts, :limit, 3))
    app_ids = Keyword.get(opts, :app_ids)
    filters = Map.merge(parse_params(%{}), %{app_id: (is_nil(app_ids) && Keyword.get(opts, :app_id)) || ""})

    base =
      filters
      |> base_query(now)
      |> then(&if(is_list(app_ids), do: Ash.Query.filter(&1, app_id in ^app_ids), else: &1))

    count = fn scope -> base |> scope_query(scope, actor.user_id, now) |> count(actor) end
    mine = if is_binary(actor.user_id), do: count.("mine"), else: 0

    due_today =
      case day_end do
        %DateTime{} ->
          base
          |> scope_query("open", actor.user_id, now)
          |> Ash.Query.filter(not is_nil(sla_due_at) and sla_due_at > ^now and sla_due_at <= ^day_end)
          |> count(actor)

        _ ->
          0
      end

    top_scope =
      case Keyword.get(opts, :scope, "auto") do
        "mine" -> "mine"
        "open" -> "open"
        _auto -> if mine > 0, do: "mine", else: "open"
      end

    top =
      base
      |> scope_query(top_scope, actor.user_id, now)
      |> sort_query(filters.sort)
      |> Ash.Query.limit(limit)
      |> Ash.Query.load([:app])
      |> Ash.read!(opts(actor))

    %{
      open: count.("open"),
      mine: mine,
      overdue: count.("overdue"),
      due_today: due_today,
      top_scope: top_scope,
      top: top
    }
  end

  @doc """
  Headline counts for dashboard, Inbox Zero and navigation (same definitions as the scope tabs):
  `%{all, open, mine, unassigned, overdue, due_soon, new, awaiting_approval, published, pending_publish}`.
  """
  def summary(%Actor{} = actor, opts \\ []) do
    now = Keyword.get(opts, :now, DateTime.utc_now())
    soon = DateTime.add(now, Keyword.get(opts, :due_soon_hours, 2) * 3600, :second)
    closed = Display.closed_statuses()
    count = fn q -> count(q, actor) end

    %{
      all: count.(Review),
      open: Review |> scope_query("open", actor.user_id, now) |> then(count),
      mine: Review |> scope_query("mine", actor.user_id, now) |> then(count),
      unassigned: Review |> scope_query("unassigned", actor.user_id, now) |> then(count),
      overdue: Review |> scope_query("overdue", actor.user_id, now) |> then(count),
      due_soon:
        Review
        |> Ash.Query.filter(sla_due_at > ^now and sla_due_at <= ^soon and status not in ^closed)
        |> then(count),
      new: Review |> Ash.Query.filter(status in ["new", "notified"]) |> then(count),
      awaiting_approval: Review |> Ash.Query.filter(status == "awaiting_approval") |> then(count),
      published: Review |> Ash.Query.filter(status == "published") |> then(count),
      pending_publish: Review |> Ash.Query.filter(status == "pending_publish") |> then(count)
    }
  end
end
