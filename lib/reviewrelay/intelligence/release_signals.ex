defmodule ReviewRelay.Intelligence.ReleaseSignals do
  @moduledoc """
  Read-only views of the Releases/Signals tabs (ports of `releaseCanaryScores` and `reviewCoverageByApp` of
  `src/lib/advanced-intelligence.ts`, which only render data). The stored advanced-intelligence tables are written
  by Insights.
  """

  import Ecto.Query
  require ReviewRelay.Intelligence.Util

  alias ReviewRelay.Intelligence.Util

  defp clamp(value), do: value |> max(0) |> min(100)
  defp num(nil), do: 0
  defp num(%Decimal{} = d), do: Decimal.to_float(d)
  defp num(n), do: n

  @doc """
  Early release warnings: the five newest versions per enabled app with at most 50 reviews, scored from the 1–2★
  share, the average and an early bonus (≤10 reviews). Stage 10/25/50. Sorted by score.
  """
  def canary_scores(tenant_id) do
    apps = Util.all(tenant_id, from(a in "apps", where: a.enabled == true, select: %{id: a.id, name: a.name}))

    versions =
      tenant_id
      |> Util.all(
        from(r in "reviews",
          join: a in "apps",
          on: a.id == r.app_id,
          where: a.enabled == true and not is_nil(r.app_version),
          group_by: [r.app_id, r.app_version],
          select: %{
            app_id: r.app_id,
            version: r.app_version,
            first_seen: min(Util.effective_at(r)),
            count: count(),
            avg_rating: type(avg(r.rating), :float),
            low: filter(count(), r.rating <= 2)
          }
        )
      )
      |> Enum.group_by(& &1.app_id)

    apps
    |> Enum.flat_map(fn app ->
      versions
      |> Map.get(app.id, [])
      |> Enum.sort_by(& &1.first_seen, {:desc, NaiveDateTime})
      |> Enum.take(5)
      |> Enum.filter(&(&1.count > 0 and &1.count <= 50))
      |> Enum.map(fn v ->
        low_share = num(v.low) / v.count
        average = num(v.avg_rating)
        score = clamp(round(low_share * 65 + (5 - average) * 10 + if(v.count <= 10, do: 10, else: 0)))

        %{
          app_id: app.id,
          app_name: app.name,
          version: v.version,
          count: v.count,
          average_rating: average,
          low_rating_share: low_share,
          canary_score: score,
          stage:
            cond do
              v.count <= 10 -> 10
              v.count <= 25 -> 25
              true -> 50
            end
        }
      end)
    end)
    |> Enum.sort_by(& &1.canary_score, :desc)
  end

  @doc """
  Handling coverage per enabled app: answered critical reviews (severity ≥60), handled incidents, linked feature
  feedback and follow-up campaigns for fixed issues, weighted 35/25/20/20. Lowest first.
  """
  def coverage_by_app(tenant_id) do
    critical =
      tenant_id
      |> Util.all(
        from(r in "reviews",
          join: i in "review_insights",
          on: i.review_id == r.id,
          where: i.severity_score >= 60,
          group_by: r.app_id,
          select: {r.app_id, %{total: count(), answered: filter(count(), not is_nil(r.published_response_body))}}
        )
      )
      |> Map.new()

    grouped = fn query -> tenant_id |> Util.all(query) |> Map.new() end

    incidents = grouped.(from(i in "incidents", group_by: i.app_id, select: {i.app_id, count()}))

    investigated =
      grouped.(
        from(i in "incidents",
          where: not is_nil(i.known_issue_id) or not is_nil(i.github_issue_number) or i.status != "open",
          group_by: i.app_id,
          select: {i.app_id, count()}
        )
      )

    feature_review_ids =
      from(a in "review_label_assignments",
        join: l in "review_labels",
        on: l.id == a.label_id,
        where: l.slug == "feature-request",
        select: a.review_id
      )

    feature_reviews =
      grouped.(
        from(r in "reviews",
          where: r.id in subquery(feature_review_ids),
          group_by: r.app_id,
          select: {r.app_id, count()}
        )
      )

    feature_linked =
      grouped.(
        from(r in "reviews",
          where: r.id in subquery(from(x in "feature_request_reviews", select: x.review_id)),
          group_by: r.app_id,
          select: {r.app_id, count()}
        )
      )

    fixed =
      grouped.(from(k in "known_issues", where: k.status == "fixed", group_by: k.app_id, select: {k.app_id, count()}))

    campaigns =
      grouped.(
        from(c in "followup_campaigns",
          group_by: c.app_id,
          select: {c.app_id, fragment("COUNT(DISTINCT ?)", c.known_issue_id)}
        )
      )

    tenant_id
    |> Util.all(from(a in "apps", where: a.enabled == true, select: %{id: a.id, name: a.name}))
    |> Enum.map(fn app ->
      c = Map.get(critical, app.id, %{total: 0, answered: 0})
      rate = fn done, total -> if total > 0, do: done / total, else: 1.0 end

      row = %{
        app_id: app.id,
        app_name: app.name,
        total_critical: c.total,
        answered: c.answered,
        incidents: Map.get(incidents, app.id, 0),
        investigated: Map.get(investigated, app.id, 0),
        feature_reviews: Map.get(feature_reviews, app.id, 0),
        feature_linked: Map.get(feature_linked, app.id, 0),
        fixed_eligible: Map.get(fixed, app.id, 0),
        campaigns: Map.get(campaigns, app.id, 0)
      }

      score =
        clamp(
          round(
            rate.(row.answered, row.total_critical) * 35 + rate.(row.investigated, row.incidents) * 25 +
              rate.(row.feature_linked, row.feature_reviews) * 20 + rate.(row.campaigns, row.fixed_eligible) * 20
          )
        )

      Map.put(row, :score, score)
    end)
    |> Enum.sort_by(& &1.score)
  end
end
