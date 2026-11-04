defmodule ReviewRelay.Sales.Reports do
  @moduledoc """
  Periodic performance reports (`SalesReport`: weekly and monthly, per app and workspace-wide). **Owner:
  intelligence agent (3). Consumers: UI agent (`/sales/reports`), `Sales.ReportDelivery` (announces new reports),
  `Sales.AISummary`.**

  ## Generation (`generate_due/3`)

  Called by the worker after each sync. Weekly report: for the last complete Monday-Sunday (Pacific report days), once
  the data through Sunday is imported (so normally from Monday afternoon/Tuesday); monthly: for the last calendar month,
  from the 6th on. `summary_text` is stored as JSON `{"de":..., "en":...}`; `summary` carries both, `summary_text` the
  requested `locale:` (default German).
  Missing source data → no report (never an empty or invented one); re-runs are idempotent (unique
  `[:kind, :period_start, :app_id]`) and may refresh a report only until it was delivered. The body is built from
  `Metrics`/`Combined`/`Insights` with the system actor, then split by protection level:

  * `body` (visible to everyone with access to the app): `t:body/0` – downloads, engagement, reviews, insights.
  * `finance` (**financial actors only**, a field policy on the resource): `t:finance/0`; `nil` for others.

  `summary_text` is rule-generated and evidence-bound; `recommendations` are rule-based, each with a stable `code`.
  `ai_summary` is only filled on request (`Sales.AISummary.explain/2`).

  Shapes: see the types below (`t:report/0`).
  """

  alias ReviewRelay.Actor
  alias ReviewRelay.{Audit, Tenancy}
  alias ReviewRelay.Insights.SQL
  alias ReviewRelay.Sales.{Availability, Filters, Insights, Kpis, Metrics, Money, Query, ReportText, SalesReport, Stub}

  require Ash.Query
  require Logger
  alias ReviewRelay.UserError

  @type kind :: String.t()

  @typedoc "Non-financial KPI map: `Kpis.t/0` without the money keys."
  @type body_kpis :: %{required(Kpis.count_key()) => non_neg_integer() | nil}

  @type review_stats :: %{count: non_neg_integer() | nil, avg_rating: float() | nil, negative: non_neg_integer() | nil}

  @type store_part :: %{store: String.t(), kpis: body_kpis(), previous: body_kpis() | nil, status: atom() | nil}

  @type body :: %{
          stores: [store_part()],
          kpis: body_kpis(),
          previous: body_kpis() | nil,
          delta: Kpis.delta() | nil,
          top_countries: [%{country: String.t(), downloads: non_neg_integer() | nil, share_of_downloads: float() | nil}],
          reviews: %{current: review_stats(), previous: review_stats() | nil},
          insights: [
            %{id: String.t(), kind: String.t(), severity: String.t(), confidence: String.t(), app_id: String.t() | nil}
          ],
          availability: Availability.t()
        }

  @type finance :: %{
          stores: [%{store: String.t(), revenue: Money.t() | nil, proceeds: Money.t() | nil}],
          proceeds: Money.t() | nil,
          revenue: Money.t() | nil,
          refund_proceeds: Money.t() | nil,
          previous: %{proceeds: Money.t() | nil, revenue: Money.t() | nil, refund_proceeds: Money.t() | nil} | nil,
          delta: %{proceeds: %{String.t() => Kpis.change()} | nil},
          summary: %{de: String.t(), en: String.t()} | nil,
          recommendations: [recommendation()],
          insights: [map()]
        }

  @type recommendation :: %{code: String.t(), de: String.t(), en: String.t(), evidence: map()}

  @type report :: %{
          id: String.t(),
          kind: kind(),
          app_id: String.t() | nil,
          app_name: String.t() | nil,
          period_start: Date.t(),
          period_end: Date.t(),
          body: body(),
          finance: finance() | nil,
          summary_text: String.t() | nil,
          summary: %{de: String.t(), en: String.t()} | nil,
          recommendations: [recommendation()],
          ai_summary: String.t() | nil,
          ai_model: String.t() | nil,
          delivered_at: DateTime.t() | nil,
          created_at: DateTime.t()
        }

  @typedoc "`kind`, `app_id`, `limit` (default 25, max 100), `offset`."
  @type opts :: [kind: kind(), app_id: String.t(), limit: pos_integer(), offset: non_neg_integer()]

  @doc """
  Generates the reports that are due at `now` (UTC `DateTime`). Idempotent. Options: `weeks:` (how many recent
  complete weeks to cover, default 2 so that a sync gap is caught up) and `months:` (default 1).

  A report is generated for a period only when the period is **complete according to the imported data** (data through
  its last day, no missing day in it, sales rows for the subject), not merely because the wall clock says so; the
  wall-clock part is only the earliest day (a week ends on Sunday, a month is due after the 5th). A report that was
  already delivered is never touched; an unchanged one is not rewritten.
  """
  @spec generate_due(String.t(), DateTime.t(), keyword()) :: :ok
  def generate_due(tenant_id, now, opts \\ []) do
    if Query.valid_tenant?(tenant_id) do
      try do
        do_generate(tenant_id, now, opts)
      rescue
        error -> Logger.error("sales reports failed: #{Exception.message(error)}")
      end
    end

    :ok
  end

  defp do_generate(tenant_id, now, opts) do
    today = Filters.pacific_date(now)
    actor = Query.system_actor(tenant_id)
    ctx = Query.ctx(actor, today: today)
    apps = Query.run(ctx, fn -> Query.apps(ctx, nil) end)
    subjects = [nil | apps]

    periods =
      weekly_periods(Filters.latest_report_day(today), Keyword.get(opts, :weeks, 2)) ++
        monthly_periods(today, Keyword.get(opts, :months, 1))

    for {kind, from, to} <- periods, app <- subjects do
      build_and_store(tenant_id, actor, ctx, kind, from, to, app, today)
    end

    :ok
  end

  @doc false
  # The last `count` complete Monday-Sunday weeks that ended on or before `latest`.
  def weekly_periods(latest, count) do
    last_sunday = Date.add(latest, -rem(Date.day_of_week(latest), 7))
    for k <- 0..(count - 1)//1, do: {"weekly", Date.add(last_sunday, -7 * k - 6), Date.add(last_sunday, -7 * k)}
  end

  @doc false
  # The last `count` calendar months that are due (a month is due after the 5th of the next one).
  def monthly_periods(today, count) do
    back = if today.day > 5, do: 1, else: 2
    first = today |> Date.beginning_of_month() |> Date.shift(month: -back)
    for k <- 0..(count - 1)//1, start = Date.shift(first, month: -k), do: {"monthly", start, Date.end_of_month(start)}
  end

  defp build_and_store(tenant_id, actor, ctx, kind, from, to, app, today) do
    filters =
      Filters.normalize_filters(
        %{from: from, to: to, granularity: :day, compare: :previous_period, app_ids: app && [app.id]},
        today: today
      )

    availability = Metrics.availability(actor, filters, today: today)

    complete? =
      (availability.measures.sales or Map.get(availability.measures, :installs, false)) and
        availability.data_through != nil and
        Date.compare(availability.data_through, to) != :lt and
        Enum.all?(availability.missing_days, &(not in_range?(&1, from, to)))

    if complete?, do: store(tenant_id, build(actor, ctx, filters, kind, app, today))
  end

  defp in_range?(day, from, to), do: Date.compare(day, from) != :lt and Date.compare(day, to) != :gt

  # ------------------------------------------------------------------------------------------------ building

  defp build(actor, ctx, filters, kind, app, today) do
    opts = [today: today]
    overview = Metrics.overview(actor, filters, opts)
    current = overview.kpis.current
    previous = overview.kpis.previous
    body_kpis = Kpis.strip_money(current)
    body_prev = previous && Kpis.strip_money(previous)
    delta = if overview.kpis.delta, do: Map.drop(overview.kpis.delta, Kpis.money_keys())
    {from, to} = {filters.from, filters.to}
    prev_range = overview.previous_range

    {reviews_now, reviews_prev, releases, incidents, sources} =
      Query.run(ctx, fn ->
        apps = app && [app.id]
        review_data? = Query.reviews_until(ctx, apps, to) > 0

        {review_stats(ctx, apps, from, to, review_data?),
         prev_range && review_stats(ctx, apps, elem(prev_range, 0), elem(prev_range, 1), review_data?),
         Query.releases(ctx, apps, Date.add(from, -7), to), Query.incidents(ctx, apps, from, to), Query.sources(ctx)}
      end)

    insights =
      actor
      |> Insights.list(
        Enum.reject(
          [app_id: app && app.id, state: ["open", "acknowledged", "resolved"], since: from, limit: 200],
          fn {_k, v} -> is_nil(v) end
        )
      )
      |> Enum.filter(&(Date.compare(&1.period_start, to) != :gt and Date.compare(&1.period_end, from) != :lt))

    body = %{
      kpis: body_kpis,
      previous: body_prev,
      delta: delta,
      stores:
        for s <- report_stores(overview) do
          %{
            store: s.store,
            kpis: Kpis.strip_money(s.kpis.current),
            previous: s.kpis.previous && Kpis.strip_money(s.kpis.previous),
            status: s.availability.status
          }
        end,
      top_countries:
        actor
        |> Metrics.by_country(filters, opts)
        |> Enum.take(5)
        |> Enum.map(&Map.take(&1, [:country, :downloads, :share_of_downloads])),
      reviews: %{current: reviews_now, previous: reviews_prev},
      insights:
        for(
          i <- insights,
          not i.financial,
          do: %{id: i.id, kind: i.kind, severity: i.severity, confidence: i.confidence, app_id: i.app_id}
        ),
      availability: overview.availability
    }

    facts = %{body: body, releases: releases, incidents: incidents, sources?: sources != []}
    summary = ReportText.summary(Map.merge(body, %{period_start: from, period_end: to}), app && app.name)

    finance = %{
      stores:
        for(
          s <- report_stores(overview),
          do: %{store: s.store, revenue: s.kpis.current.revenue, proceeds: s.kpis.current.proceeds}
        ),
      proceeds: current.proceeds,
      revenue: current.revenue,
      refund_proceeds: current.refund_proceeds,
      previous: previous && Map.take(previous, Kpis.money_keys()),
      delta: %{proceeds: overview.kpis.delta && overview.kpis.delta.proceeds}
    }

    finance_extra = %{
      summary: ReportText.finance_summary(finance),
      recommendations: ReportText.finance_recommendations(finance),
      insights:
        for(
          i <- insights,
          i.financial,
          do: %{id: i.id, kind: i.kind, severity: i.severity, confidence: i.confidence, app_id: i.app_id}
        )
    }

    %{
      kind: kind,
      app_id: app && app.id,
      period_start: from,
      period_end: to,
      body_json: body |> encode_body() |> Jason.encode!(),
      finance_json: finance |> encode_finance(finance_extra) |> Jason.encode!(),
      summary_text: Jason.encode!(summary),
      recommendations_json: facts |> ReportText.recommendations() |> Jason.encode!()
    }
  end

  # Only stores that have figures in the period get a section.
  defp report_stores(overview),
    do: Enum.reject(overview.stores, &ReviewRelay.Sales.Rollup.empty_kpis?(&1.kpis.current))

  defp review_stats(_ctx, _apps, _from, _to, false), do: %{count: nil, avg_rating: nil, negative: nil}

  defp review_stats(ctx, apps, from, to, true) do
    rows = Query.review_rows(ctx, apps, from, to, nil)
    count = rows |> Enum.map(& &1.n) |> Enum.sum()

    %{
      count: count,
      avg_rating: ReviewRelay.Sales.Stats.ratio(rows |> Enum.map(& &1.sum) |> Enum.sum(), count),
      negative: rows |> Enum.map(& &1.negative) |> Enum.sum()
    }
  end

  defp store(tenant_id, attrs) do
    sys = Tenancy.system_opts(tenant_id)
    existing = find(sys, attrs)

    cond do
      existing && existing.delivered_at -> :ok
      existing && same?(existing, attrs) -> :ok
      true -> SalesReport |> Ash.Changeset.for_create(:upsert, attrs, sys) |> Ash.create!(sys)
    end
  end

  defp find(sys, %{kind: kind, period_start: from, app_id: nil}) do
    SalesReport |> Ash.Query.filter(kind == ^kind and period_start == ^from and is_nil(app_id)) |> Ash.read_one!(sys)
  end

  defp find(sys, %{kind: kind, period_start: from, app_id: app_id}) do
    SalesReport |> Ash.Query.filter(kind == ^kind and period_start == ^from and app_id == ^app_id) |> Ash.read_one!(sys)
  end

  defp same?(existing, attrs) do
    Enum.all?(
      [:body_json, :finance_json, :summary_text, :recommendations_json],
      &(Map.get(existing, &1) == Map.fetch!(attrs, &1))
    )
  end

  # ------------------------------------------------------------------------------------------------ JSON

  defp encode_body(body), do: body |> SQL.json_safe() |> jsonify()

  defp encode_finance(finance, extra) do
    %{
      "stores" =>
        Enum.map(finance.stores, fn s ->
          %{"store" => s.store, "revenue" => Money.to_json(s.revenue), "proceeds" => Money.to_json(s.proceeds)}
        end),
      "proceeds" => Money.to_json(finance.proceeds),
      "revenue" => Money.to_json(finance.revenue),
      "refund_proceeds" => Money.to_json(finance.refund_proceeds),
      "previous" =>
        finance.previous &&
          Map.new(finance.previous, fn {key, money} -> {Atom.to_string(key), Money.to_json(money)} end),
      "delta" =>
        finance.delta.proceeds &&
          Map.new(finance.delta.proceeds, fn {cur, change} ->
            {cur, %{"abs" => change.abs && Decimal.to_string(change.abs, :normal), "pct" => change.pct}}
          end),
      "summary" => extra.summary,
      "recommendations" => extra.recommendations,
      "insights" => extra.insights
    }
    |> jsonify()
  end

  # Atoms and tuples to JSON-friendly values (maps keep their keys as strings).
  defp jsonify(%{} = map) when not is_struct(map), do: Map.new(map, fn {k, v} -> {to_string(k), jsonify(v)} end)
  defp jsonify(list) when is_list(list), do: Enum.map(list, &jsonify/1)
  defp jsonify(value) when is_atom(value) and value not in [nil, true, false], do: Atom.to_string(value)
  defp jsonify(value), do: value

  # ------------------------------------------------------------------------------------------------ reads

  @doc "Reports visible to the actor, newest period first; `finance` is always `nil` in the list (use `get/2`)."
  @spec list(Actor.t(), opts()) :: [report()]
  def list(actor, opts \\ []) do
    with %Actor{tenant_id: tenant_id} <- actor, true <- Query.valid_tenant?(tenant_id) do
      limit = opts |> Keyword.get(:limit, 25) |> max(1) |> min(100)

      query =
        SalesReport
        |> filter_opt(:kind, opts[:kind])
        |> filter_opt(:app_id, opts[:app_id])
        |> Ash.Query.sort(period_start: :desc, created_at: :desc)
        |> Ash.Query.limit(limit)
        |> Ash.Query.offset(Keyword.get(opts, :offset, 0))

      case Ash.read(query, Tenancy.opts(actor)) do
        {:ok, records} -> to_maps(records, actor, false, opts)
        _ -> []
      end
    else
      _ -> []
    end
  end

  defp filter_opt(query, _field, nil), do: query
  defp filter_opt(query, :kind, kind), do: Ash.Query.filter(query, kind == ^kind)
  defp filter_opt(query, :app_id, app_id), do: Ash.Query.filter(query, app_id == ^app_id)

  @doc """
  One report; `finance` is `nil` unless the actor is financial. `{:error, UserError}` when unknown or inaccessible.
  `opts[:locale]` (`"de"` default or `"en"`) selects the language of `summary_text`; `summary` always has both.
  """
  @spec get(Actor.t(), String.t(), keyword()) :: {:ok, report()} | {:error, UserError.t()}
  def get(actor, id, opts \\ [])

  def get(%Actor{tenant_id: tenant_id} = actor, id, opts) when is_binary(id) do
    with true <- Query.valid_tenant?(tenant_id),
         {:ok, %SalesReport{} = record} <-
           Ash.get(SalesReport, id, Keyword.put(Tenancy.opts(actor), :not_found_error?, false)) do
      {:ok, record |> List.wrap() |> to_maps(actor, true, opts) |> List.first()}
    else
      _ -> Stub.not_found()
    end
  end

  def get(_actor, _id, _opts), do: Stub.not_found()

  @doc "Records that a report was delivered (announced); delivered reports are never rewritten. System use."
  @spec mark_delivered(String.t(), String.t()) :: :ok
  def mark_delivered(tenant_id, id) do
    sys = Tenancy.system_opts(tenant_id)

    case Ash.get(SalesReport, id, Keyword.put(sys, :not_found_error?, false)) do
      {:ok, %SalesReport{delivered_at: nil} = record} ->
        record |> Ash.Changeset.for_update(:update, %{delivered_at: DateTime.utc_now()}, sys) |> Ash.update!(sys)
        Audit.log(tenant_id, "sales.report_delivered", entity_type: "sales_report", entity_id: id, actor: "system")
        :ok

      _ ->
        :ok
    end
  end

  # ------------------------------------------------------------------------------------------------ mapping

  defp to_maps([], _actor, _finance?, _opts), do: []

  defp to_maps(records, %Actor{tenant_id: tenant_id} = actor, with_finance?, opts) do
    ids = records |> Enum.map(& &1.app_id) |> Enum.reject(&is_nil/1) |> Enum.uniq()

    names =
      case ids do
        [] ->
          %{}

        _ ->
          ReviewRelay.Reviews.App
          |> Ash.Query.filter(id in ^ids)
          |> Ash.Query.select([:id, :name])
          |> Ash.read!(Tenancy.system_opts(tenant_id))
          |> Map.new(&{&1.id, &1.name})
      end

    financial? = with_finance? and ReviewRelay.Sales.Access.financial?(actor)
    locale = if to_string(Keyword.get(opts, :locale, "de")) == "en", do: :en, else: :de
    Enum.map(records, &to_map(&1, names, financial?, locale))
  end

  defp to_map(%SalesReport{} = r, names, financial?, locale) do
    summary = decode_summary(r.summary_text)

    %{
      id: r.id,
      kind: r.kind,
      app_id: r.app_id,
      app_name: Map.get(names, r.app_id),
      period_start: r.period_start,
      period_end: r.period_end,
      body: decode_body(SQL.decode(r.body_json, %{})),
      finance: if(financial? and is_binary(r.finance_json), do: decode_finance(SQL.decode(r.finance_json, %{}))),
      summary_text: summary && Map.get(summary, locale),
      summary: summary,
      recommendations: decode_recommendations(r.recommendations_json),
      ai_summary: r.ai_summary,
      ai_model: r.ai_model,
      delivered_at: r.delivered_at,
      created_at: r.created_at
    }
  end

  defp decode_summary(json) when is_binary(json) do
    case SQL.decode(json, nil) do
      %{"de" => de, "en" => en} -> %{de: de, en: en}
      _ -> nil
    end
  end

  defp decode_summary(_), do: nil

  defp decode_recommendations(json) do
    json
    |> SQL.decode([])
    |> Enum.map(fn rec -> %{code: rec["code"], de: rec["de"], en: rec["en"], evidence: rec["evidence"] || %{}} end)
  end

  defp decode_body(m) do
    %{
      kpis: kpis(m["kpis"]) || Kpis.empty(false),
      previous: kpis(m["previous"]),
      delta: delta(m["delta"]),
      stores:
        Enum.map(m["stores"] || [], fn st ->
          %{
            store: st["store"],
            kpis: kpis(st["kpis"]) || Kpis.empty(false),
            previous: kpis(st["previous"]),
            status:
              st["status"] && Enum.find(Availability.statuses(), :no_source, &(Atom.to_string(&1) == st["status"]))
          }
        end),
      top_countries:
        Enum.map(m["top_countries"] || [], fn c ->
          %{country: c["country"], downloads: c["downloads"], share_of_downloads: c["share_of_downloads"]}
        end),
      reviews: %{
        current: review(get_in(m, ["reviews", "current"])) || %{count: nil, avg_rating: nil, negative: nil},
        previous: review(get_in(m, ["reviews", "previous"]))
      },
      insights:
        Enum.map(m["insights"] || [], fn i ->
          %{id: i["id"], kind: i["kind"], severity: i["severity"], confidence: i["confidence"], app_id: i["app_id"]}
        end),
      availability: availability(m["availability"])
    }
  end

  defp kpis(nil), do: nil
  defp kpis(map), do: Map.new(Kpis.count_keys(), &{&1, map[Atom.to_string(&1)]})

  defp delta(nil), do: nil

  defp delta(map) do
    Map.new(Kpis.count_keys(), fn key ->
      change = map[Atom.to_string(key)] || %{}
      {key, %{abs: change["abs"], pct: change["pct"]}}
    end)
  end

  defp review(nil), do: nil
  defp review(map), do: %{count: map["count"], avg_rating: map["avg_rating"], negative: map["negative"]}

  defp availability(nil), do: Availability.no_source()

  defp availability(m) do
    %{
      status: Enum.find(Availability.statuses(), :no_source, &(Atom.to_string(&1) == m["status"])),
      last_success_at: parse_datetime(m["last_success_at"]),
      data_through: parse_date(m["data_through"]),
      missing_days: Enum.flat_map(m["missing_days"] || [], &List.wrap(parse_date(&1))),
      note: m["note"] && %{de: m["note"]["de"], en: m["note"]["en"]},
      source_count: m["source_count"] || 0,
      measures: %{
        sales: get_in(m, ["measures", "sales"]) == true,
        analytics: get_in(m, ["measures", "analytics"]) == true,
        installs: get_in(m, ["measures", "installs"]) == true,
        subscriptions: get_in(m, ["measures", "subscriptions"]) == true,
        finance: false
      }
    }
  end

  defp parse_date(nil), do: nil

  defp parse_date(text) do
    case Date.from_iso8601(text) do
      {:ok, date} -> date
      _ -> nil
    end
  end

  defp parse_datetime(nil), do: nil

  defp parse_datetime(text) do
    case DateTime.from_iso8601(text) do
      {:ok, dt, _} -> dt
      _ -> nil
    end
  end

  defp decode_finance(m) do
    %{
      stores:
        Enum.map(m["stores"] || [], fn st ->
          %{store: st["store"], revenue: Money.from_json(st["revenue"]), proceeds: Money.from_json(st["proceeds"])}
        end),
      proceeds: Money.from_json(m["proceeds"]),
      revenue: Money.from_json(m["revenue"]),
      refund_proceeds: Money.from_json(m["refund_proceeds"]),
      previous:
        m["previous"] &&
          %{
            proceeds: Money.from_json(m["previous"]["proceeds"]),
            revenue: Money.from_json(m["previous"]["revenue"]),
            refund_proceeds: Money.from_json(m["previous"]["refund_proceeds"])
          },
      delta: %{
        proceeds:
          m["delta"] &&
            Map.new(m["delta"], fn {cur, change} ->
              {cur, %{abs: Money.to_decimal(change["abs"]), pct: change["pct"]}}
            end)
      },
      summary: m["summary"] && %{de: m["summary"]["de"], en: m["summary"]["en"]},
      recommendations: decode_recommendations(Jason.encode!(m["recommendations"] || [])),
      insights: m["insights"] || []
    }
  end
end
