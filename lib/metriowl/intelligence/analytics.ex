defmodule MetriOwl.Intelligence.Analytics do
  @moduledoc """
  Review analytics (owner: Intelligence, port of `src/lib/analytics.ts`): trend detection (last 7 days vs. the 28 days
  before), similar reviews and the aggregates of the analytics page. Aggregates run in SQL over the effective-date
  indexes; callers pass the app ids the viewer may see.
  """

  import Ecto.Query
  require MetriOwl.Intelligence.Util

  alias MetriOwl.Intelligence.{Stopwords, Util}

  @day 86_400

  # Window conditions on the effective review time (inline query expressions; dynamics cannot nest in aggregates).
  defmacrop since(r, ts) do
    quote do: Util.effective_at(unquote(r)) >= type(^unquote(ts), :utc_datetime_usec)
  end

  defmacrop before(r, ts) do
    quote do: Util.effective_at(unquote(r)) < type(^unquote(ts), :utc_datetime_usec)
  end

  defmacrop between(r, from, to) do
    quote do: since(unquote(r), unquote(from)) and before(unquote(r), unquote(to))
  end

  defmacrop responded(r) do
    quote do
      fragment("COALESCE(?, '') != ''", field(unquote(r), :published_response_body)) or
        field(unquote(r), :status) in ["published", "pending_publish"]
    end
  end

  @closed ~w(published pending_publish ignored no_reply imported)
  @publish_events ~w(review.web_published review.submitted review.api_published)

  @doc """
  Active trends per app: `[%{key, app_id, kind, severity, title, detail}]` (`kind` is `"rating_drop"` or
  `"label_spike"`). Titles/details are German (canonical form for stored notifications); pass `locale: "en"` for
  display. Options: `:app_id`, `:locale`. Used by trend alerts.
  """
  def detect_trends(tenant_id, opts \\ []) do
    app_id = opts[:app_id]
    now = Util.now()
    cut7 = DateTime.add(now, -7 * @day, :second)
    cut35 = DateTime.add(now, -35 * @day, :second)

    apps =
      Util.all(
        tenant_id,
        from(a in "apps", select: %{id: a.id, name: a.name})
        |> then(fn q -> if app_id, do: where(q, [a], a.id == ^app_id), else: q end)
      )

    base =
      from(r in "reviews", where: Util.effective_at(r) >= type(^cut35, :utc_datetime_usec))
      |> then(fn q -> if app_id, do: where(q, [r], r.app_id == ^app_id), else: q end)

    windows =
      tenant_id
      |> Util.all(
        from(r in base,
          group_by: r.app_id,
          select: %{
            app_id: r.app_id,
            cur_n: filter(count(), since(r, cut7)),
            cur_sum: filter(sum(r.rating), since(r, cut7)),
            prev_n: filter(count(), before(r, cut7)),
            prev_sum: filter(sum(r.rating), before(r, cut7))
          }
        )
      )
      |> Map.new(&{&1.app_id, &1})

    label_windows =
      tenant_id
      |> Util.all(
        from(r in base,
          join: a in "review_label_assignments",
          on: a.review_id == r.id,
          group_by: [r.app_id, a.label_id],
          select: %{
            app_id: r.app_id,
            label_id: a.label_id,
            cur_n: filter(count(), since(r, cut7)),
            prev_n: filter(count(), before(r, cut7))
          }
        )
      )
      |> Map.new(&{{&1.app_id, &1.label_id}, &1})

    labels =
      Util.all(
        tenant_id,
        from(l in "review_labels",
          where: l.enabled == true and l.slug not in ["praise", "other"],
          order_by: [asc: l.created_at, asc: l.id],
          select: %{id: l.id, name: l.name}
        )
      )

    alerts =
      Enum.flat_map(apps, fn app ->
        rating_drop(app, windows[app.id]) ++
          Enum.flat_map(labels, &label_spike(app, &1, label_windows[{app.id, &1.id}]))
      end)

    case opts[:locale] do
      "en" ->
        Enum.map(alerts, fn alert ->
          %{
            alert
            | title: MetriOwlWeb.IntelI18n.text(alert.title, "en"),
              detail: MetriOwlWeb.IntelI18n.text(alert.detail, "en")
          }
        end)

      _ ->
        alerts
    end
  end

  defp num(nil), do: 0
  defp num(%Decimal{} = d), do: Decimal.to_integer(d)
  defp num(n), do: n

  defp rating_drop(_app, nil), do: []

  defp rating_drop(app, window) do
    current = num(window.cur_n)
    previous = num(window.prev_n)

    if current >= 3 and previous >= 3 do
      avg_now = num(window.cur_sum) / current
      avg_previous = num(window.prev_sum) / previous
      drop = avg_previous - avg_now

      if drop >= 0.75 do
        [
          %{
            key: "rating-drop:#{app.id}",
            app_id: app.id,
            kind: "rating_drop",
            severity: if(drop >= 1.25, do: "critical", else: "warning"),
            title: "Bewertungstrend bei #{app.name}",
            detail:
              "Ø #{Util.de_decimal(avg_now, 2)} Sterne in den letzten 7 Tagen gegenüber Ø #{Util.de_decimal(avg_previous, 2)} in den 28 Tagen davor."
          }
        ]
      else
        []
      end
    else
      []
    end
  end

  defp label_spike(app, label, counts) do
    current = if counts, do: num(counts.cur_n), else: 0
    previous_weekly = if(counts, do: num(counts.prev_n), else: 0) / 4

    if current >= 3 and current >= max(3, previous_weekly * 2) do
      [
        %{
          key: "label-spike:#{app.id}:#{label.id}",
          app_id: app.id,
          kind: "label_spike",
          severity: if(current >= max(5, previous_weekly * 3), do: "critical", else: "warning"),
          title: "#{label.name} nimmt bei #{app.name} zu",
          detail:
            "#{current} Reviews in den letzten 7 Tagen; vorheriger 4-Wochen-Schnitt: #{Util.de_decimal(previous_weekly * 1.0, 1)} pro Woche."
        }
      ]
    else
      []
    end
  end

  # ---------------------------------------------------------------------------------------------------------------
  # Similar reviews
  # ---------------------------------------------------------------------------------------------------------------

  defp similarity_tokens(title, body) do
    "#{title || ""} #{body || ""}" |> Util.words(Stopwords.with(["app", "apps"])) |> MapSet.new()
  end

  @doc """
  Reviews similar to `review_id` (text 68 %, labels 16 %, same app +0.08, same version +0.05, same rating +0.03;
  score ≥0.16), best first. `app_ids` (viewer's apps, `nil` = all) is applied before ranking/limit.
  Returns `[%{review: map, score: float}]`.
  """
  def similar_reviews(tenant_id, review_id, limit \\ 10, app_ids \\ nil) do
    target =
      Util.one(
        tenant_id,
        from(r in "reviews",
          where: r.id == ^review_id,
          select: %{
            id: r.id,
            app_id: r.app_id,
            app_version: r.app_version,
            rating: r.rating,
            title: r.title,
            body: r.body
          }
        )
      )

    if target, do: rank_similar(tenant_id, target, limit, app_ids), else: []
  end

  defp rank_similar(tenant_id, target, limit, app_ids) do
    labels =
      tenant_id
      |> Util.all(from(a in "review_label_assignments", select: {a.review_id, a.label_id}))
      |> Enum.reduce(%{}, fn {review, label}, acc ->
        Map.update(acc, review, MapSet.new([label]), &MapSet.put(&1, label))
      end)

    target_tokens = similarity_tokens(target.title, target.body)
    target_labels = Map.get(labels, target.id, MapSet.new())

    candidates =
      from(r in "reviews",
        where: r.id != ^target.id,
        select: %{
          id: r.id,
          app_id: r.app_id,
          app_version: r.app_version,
          rating: r.rating,
          title: r.title,
          body: r.body,
          status: r.status,
          territory: r.territory,
          published_response_body: r.published_response_body,
          apple_created_at: r.apple_created_at,
          created_at: r.created_at
        }
      )
      |> then(fn q -> if app_ids, do: where(q, [r], r.app_id in ^app_ids), else: q end)

    tenant_id
    |> Util.all(candidates)
    |> Enum.map(fn review ->
      text_score = Util.jaccard(target_tokens, similarity_tokens(review.title, review.body))
      label_score = Util.jaccard(target_labels, Map.get(labels, review.id, MapSet.new()))
      same_app = if review.app_id == target.app_id, do: 0.08, else: 0.0
      version = if target.app_version && review.app_version == target.app_version, do: 0.05, else: 0.0
      rating = if review.rating == target.rating, do: 0.03, else: 0.0
      %{review: review, score: min(1.0, text_score * 0.68 + label_score * 0.16 + same_app + version + rating)}
    end)
    |> Enum.filter(&(&1.score >= 0.16))
    |> Enum.sort_by(& &1.score, :desc)
    |> Enum.take(limit)
  end

  # ---------------------------------------------------------------------------------------------------------------
  # Analytics page
  # ---------------------------------------------------------------------------------------------------------------

  @doc """
  Data for the analytics page, aggregated in SQL (`analyticsPageData`). `app_ids`: visible apps (`nil` = all);
  `period` in days; `buckets` are `%{from: ms, to: ms}` (ranges `(from, to]`). Windows: current = age ∈ (−1d, period],
  previous = (period, 2·period]. Returns `%{metrics, cur, prev, per_app, buckets}`. Option `:now` fixes the reference
  time (compact overview of the API, tests). Option `:day` (a `Date`) replaces the windows: current = that UTC day,
  previous = the day before.
  """
  def page_data(tenant_id, app_ids, period, buckets, opts \\ []) do
    ids = app_ids || Util.all(tenant_id, from(a in "apps", select: a.id))
    now = Keyword.get_lazy(opts, :now, &Util.now/0)
    cut7 = DateTime.add(now, -7 * @day, :second)
    cut30 = DateTime.add(now, -30 * @day, :second)
    {prev_from, cur_from, cur_to} = time_windows(opts[:day], now, period)

    per_app_rows =
      Util.all(
        tenant_id,
        from(r in "reviews",
          where: r.app_id in ^ids,
          group_by: r.app_id,
          select: %{
            app_id: r.app_id,
            n: count(),
            rating_sum: sum(r.rating),
            n7: filter(count(), since(r, cut7)),
            sum7: filter(sum(r.rating), since(r, cut7)),
            n30: filter(count(), since(r, cut30)),
            responded: filter(count(), responded(r)),
            open: filter(count(), r.status not in ^@closed),
            overdue:
              filter(
                count(),
                r.status not in ^@closed and not is_nil(r.sla_due_at) and r.sla_due_at <= type(^now, :utc_datetime_usec)
              ),
            r1: filter(count(), r.rating == 1),
            r2: filter(count(), r.rating == 2),
            r3: filter(count(), r.rating == 3),
            r4: filter(count(), r.rating == 4),
            r5: filter(count(), r.rating == 5),
            unmapped: filter(count(), fragment("COALESCE(?, '') = ''", r.app_version)),
            cn: filter(count(), between(r, cur_from, cur_to)),
            cs: filter(sum(r.rating), between(r, cur_from, cur_to)),
            cl: filter(count(), between(r, cur_from, cur_to) and r.rating <= 2),
            cr: filter(count(), between(r, cur_from, cur_to) and responded(r)),
            pn: filter(count(), between(r, prev_from, cur_from)),
            ps: filter(sum(r.rating), between(r, prev_from, cur_from)),
            pl: filter(count(), between(r, prev_from, cur_from) and r.rating <= 2),
            pr: filter(count(), between(r, prev_from, cur_from) and responded(r))
          }
        )
      )
      |> Enum.map(fn row -> Map.new(row, fn {k, v} -> {k, if(k == :app_id, do: v, else: num(v))} end) end)

    sum = fn key -> per_app_rows |> Enum.map(&Map.get(&1, key, 0)) |> Enum.sum() end
    hours = response_hours(tenant_id, ids, {cur_from, cur_to, prev_from})

    total = sum.(:n)
    n7 = sum.(:n7)

    metrics = %{
      total: total,
      last7: n7,
      last30: sum.(:n30),
      average_rating: ratio(sum.(:rating_sum), total),
      average_rating7: ratio(sum.(:sum7), n7),
      response_rate: ratio(sum.(:responded), total),
      avg_response_hours: hours.all,
      open: sum.(:open),
      overdue: sum.(:overdue),
      rating_counts: Enum.map(1..5, &%{rating: &1, count: sum.(String.to_existing_atom("r#{&1}"))}),
      label_counts: label_counts(tenant_id, app_ids, ids),
      territories: territories(tenant_id, ids),
      version_stats: version_stats(tenant_id, ids),
      unmapped_versions: sum.(:unmapped)
    }

    window = fn n, s, l, r, h ->
      %{total: n, average_rating: ratio(s, n), response_rate: ratio(r, n), avg_response_hours: h, low: l}
    end

    %{
      metrics: metrics,
      cur: window.(sum.(:cn), sum.(:cs), sum.(:cl), sum.(:cr), hours.cur),
      prev: window.(sum.(:pn), sum.(:ps), sum.(:pl), sum.(:pr), hours.prev),
      per_app:
        Map.new(per_app_rows, fn row ->
          {row.app_id,
           %{
             count: row.cn,
             avg: if(row.cn > 0, do: row.cs / row.cn),
             previous_avg: if(row.pn > 0, do: row.ps / row.pn),
             low: if(row.cn > 0, do: row.cl / row.cn),
             open: row.open,
             overdue: row.overdue
           }}
        end),
      buckets: bucket_stats(tenant_id, ids, buckets)
    }
  end

  # The bounds are exclusive at the start: a day begins with the last microsecond of the day before.
  defp time_windows(%Date{} = day, _now, _period) do
    start = day |> DateTime.new!(~T[00:00:00.000000], "Etc/UTC") |> DateTime.add(-1, :microsecond)
    {DateTime.add(start, -@day, :second), start, DateTime.add(start, @day, :second)}
  end

  defp time_windows(nil, now, period) do
    {DateTime.add(now, -2 * period * @day, :second), DateTime.add(now, -period * @day, :second),
     DateTime.add(now, @day, :second)}
  end

  defp ratio(_n, 0), do: 0.0
  defp ratio(n, d), do: n / d

  defp response_hours(tenant_id, ids, {cur_from, cur_to, prev_from}) do
    first_publish =
      from(l in "audit_logs",
        where: l.entity_type == "review" and not is_nil(l.entity_id) and l.event in ^@publish_events,
        group_by: l.entity_id,
        select: %{entity_id: l.entity_id, published_at: min(l.created_at)}
      )

    rows =
      Util.all(
        tenant_id,
        from(r in "reviews",
          join: p in subquery(first_publish),
          on: p.entity_id == r.id,
          where: r.app_id in ^ids and p.published_at >= Util.effective_at(r),
          select: {p.published_at, Util.effective_at(r), between(r, cur_from, cur_to), between(r, prev_from, cur_from)}
        )
      )

    {all, cur, prev} =
      Enum.reduce(rows, {[], [], []}, fn {published, created, in_cur?, in_prev?}, {all, cur, prev} ->
        hours = NaiveDateTime.diff(published, created, :millisecond) / 3_600_000
        {[hours | all], if(in_cur?, do: [hours | cur], else: cur), if(in_prev?, do: [hours | prev], else: prev)}
      end)

    %{all: average(all), cur: average(cur), prev: average(prev)}
  end

  defp average([]), do: nil
  defp average(values), do: Enum.sum(values) / length(values)

  defp label_counts(tenant_id, app_ids, ids) do
    query =
      from(a in "review_label_assignments",
        join: l in "review_labels",
        on: l.id == a.label_id,
        group_by: l.name,
        order_by: [desc: count(), asc: l.name],
        limit: 15,
        select: {l.name, count()}
      )

    query =
      if app_ids,
        do: from([a, l] in query, join: r in "reviews", on: r.id == a.review_id, where: r.app_id in ^ids),
        else: query

    Util.all(tenant_id, query)
  end

  defp territories(tenant_id, ids) do
    Util.all(
      tenant_id,
      from(r in "reviews",
        where: r.app_id in ^ids and fragment("COALESCE(?, '') != ''", r.territory),
        group_by: r.territory,
        order_by: [desc: count(), asc: r.territory],
        limit: 15,
        select: {r.territory, count()}
      )
    )
  end

  defp version_stats(tenant_id, ids) do
    tenant_id
    |> Util.all(
      from(r in "reviews",
        where: r.app_id in ^ids and fragment("COALESCE(?, '') != ''", r.app_version),
        group_by: fragment("1"),
        order_by: [desc: count()],
        limit: 20,
        select: %{
          version:
            fragment(
              "? || CASE WHEN COALESCE(?, '') != '' THEN ' · ' || ? ELSE '' END",
              r.app_version,
              r.platform,
              r.platform
            ),
          count: count(),
          average_rating: type(avg(r.rating), :float)
        }
      )
    )
  end

  defp bucket_stats(_tenant_id, _ids, []), do: []

  defp bucket_stats(tenant_id, ids, buckets) do
    ends = Enum.map(buckets, &DateTime.to_naive(DateTime.from_unix!(trunc(&1.to), :millisecond)))
    from_ts = DateTime.from_unix!(trunc(hd(buckets).from), :millisecond)
    to_ts = DateTime.from_unix!(trunc(List.last(buckets).to), :millisecond)
    empty = Enum.map(buckets, fn _ -> %{count: 0, rating_sum: 0, neg: 0, mid: 0, pos: 0} end)

    tenant_id
    |> Util.all(
      from(r in "reviews",
        where:
          r.app_id in ^ids and Util.effective_at(r) > type(^from_ts, :utc_datetime_usec) and
            Util.effective_at(r) <= type(^to_ts, :utc_datetime_usec),
        select: {Util.effective_at(r), r.rating}
      )
    )
    |> Enum.reduce(empty, fn {at, rating}, stats ->
      index = Enum.find_index(ends, &(NaiveDateTime.compare(at, &1) != :gt)) || length(ends) - 1

      List.update_at(stats, index, fn s ->
        s = %{s | count: s.count + 1, rating_sum: s.rating_sum + rating}

        cond do
          rating <= 2 -> %{s | neg: s.neg + 1}
          rating == 3 -> %{s | mid: s.mid + 1}
          true -> %{s | pos: s.pos + 1}
        end
      end)
    end)
  end
end
