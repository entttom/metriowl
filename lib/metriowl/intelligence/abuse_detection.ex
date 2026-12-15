defmodule MetriOwl.Intelligence.AbuseDetection do
  @moduledoc """
  Review anomaly signals (port of `src/lib/abuse-detection.ts`): the last 24 h of each enabled app against the 28-day
  baseline before – negative rating spikes, clusters of identical texts and territory concentration. Signals are
  hints to check, not proof of manipulation. A signal created within the 24 h window (open, acknowledged or
  dismissed) is updated instead of being raised again.
  """

  import Ecto.Query
  require Ash.Query
  require MetriOwl.Intelligence.Util

  alias MetriOwl.Intelligence.{AbuseSignal, Util}

  @states ~w(acknowledged dismissed open)

  defp normalized_text(value) do
    value
    |> to_string()
    |> String.downcase()
    |> :unicode.characters_to_nfkc_binary()
    |> String.replace(~r/[^\p{L}\p{N}]+/u, " ")
    |> String.trim()
    |> String.replace(~r/\s+/u, " ")
  end

  @doc "Runs the detection for every enabled app. Returns `%{created, updated}`."
  def detect(tenant_id) do
    now = Util.now()
    recent_start = DateTime.add(now, -24 * 3600, :second)
    baseline_start = DateTime.add(now, -29 * 86_400, :second)

    apps = Util.all(tenant_id, from(a in "apps", where: a.enabled == true, select: a.id))

    Enum.reduce(apps, %{created: 0, updated: 0}, fn app_id, acc ->
      recent =
        Util.all(
          tenant_id,
          from(r in "reviews",
            where: r.app_id == ^app_id and Util.effective_at(r) >= type(^recent_start, :utc_datetime_usec),
            select: %{rating: r.rating, body: r.body, territory: r.territory}
          )
        )

      baseline =
        Util.all(
          tenant_id,
          from(r in "reviews",
            where:
              r.app_id == ^app_id and Util.effective_at(r) >= type(^baseline_start, :utc_datetime_usec) and
                Util.effective_at(r) < type(^recent_start, :utc_datetime_usec),
            select: r.rating
          )
        )

      if recent == [] do
        acc
      else
        app_signals(tenant_id, app_id, recent, baseline, recent_start, now)
        |> Enum.reduce(acc, fn
          true, acc -> %{acc | created: acc.created + 1}
          false, acc -> %{acc | updated: acc.updated + 1}
        end)
      end
    end)
  end

  defp app_signals(tenant_id, app_id, recent, baseline, window_start, now) do
    count = length(recent)
    baseline_daily = length(baseline) / 28
    one_star = Enum.count(recent, &(&1.rating == 1)) / count
    baseline_one = if baseline == [], do: 0.0, else: Enum.count(baseline, &(&1 == 1)) / length(baseline)
    volume_ratio = count / max(1, baseline_daily)

    max_duplicate =
      recent
      |> Enum.map(&normalized_text(&1.body))
      |> Enum.filter(&(String.length(&1) >= 8))
      |> Enum.frequencies()
      |> Map.values()
      |> Enum.max(fn -> 0 end)

    {top_territory, top_count} =
      recent
      |> Enum.frequencies_by(&to_string(&1.territory || "unknown"))
      |> Enum.max_by(fn {_t, n} -> n end, fn -> {"unknown", 0} end)

    territory_share = top_count / count

    suspicious_volume = count >= 8 and volume_ratio >= 3 and one_star >= max(0.65, baseline_one + 0.25)
    suspicious_duplicates = max_duplicate >= max(3, Float.ceil(count * 0.25))
    suspicious_territory = count >= 10 and territory_share >= 0.8 and one_star >= 0.6
    upsert = &upsert(tenant_id, app_id, &1, &2, &3, &4, window_start, now)

    [
      if suspicious_volume do
        score = min(100, round(45 + min(30, (volume_ratio - 3) * 8) + one_star * 25))

        upsert.(
          "rating_spike",
          score,
          "Ungewöhnlicher Anstieg negativer Reviews erkannt; dies ist ein Anomalie-Signal und kein Beweis für Manipulation.",
          %{
            recentCount: count,
            baselineDaily: Float.round(baseline_daily * 1.0, 2),
            volumeRatio: Float.round(volume_ratio * 1.0, 2),
            oneStarShare: Float.round(one_star * 1.0, 3),
            baselineOneStarShare: Float.round(baseline_one * 1.0, 3)
          }
        )
      end,
      if suspicious_duplicates do
        score = min(100, 60 + round(max_duplicate / count * 40))

        upsert.(
          "duplicate_text_cluster",
          score,
          "Mehrere stark identische Review-Texte in kurzer Zeit erkannt; als möglicher externer Kampagnenhinweis markieren, nicht als bestätigten Angriff.",
          %{recentCount: count, maxIdenticalTextCount: max_duplicate}
        )
      end,
      if suspicious_territory do
        score = min(100, 50 + round(territory_share * 30 + one_star * 20))

        upsert.(
          "territory_concentration",
          score,
          "Ungewöhnlich starke Länder-/Regionen-Konzentration negativer Reviews erkannt.",
          %{
            recentCount: count,
            territory: top_territory,
            territoryShare: Float.round(territory_share * 1.0, 3),
            oneStarShare: Float.round(one_star * 1.0, 3)
          }
        )
      end
    ]
    |> Enum.reject(&is_nil/1)
  end

  # true = new signal, false = existing signal of the window updated.
  defp upsert(tenant_id, app_id, type, score, summary, evidence, window_start, now) do
    opts = Util.system(tenant_id)
    severity = if score >= 80, do: "high", else: "warning"

    attrs = %{
      score: score * 1.0,
      severity: severity,
      summary: summary,
      evidence_json: Jason.encode!(evidence),
      window_start: DateTime.to_iso8601(window_start),
      window_end: DateTime.to_iso8601(now)
    }

    existing =
      AbuseSignal
      |> Ash.Query.filter(app_id == ^app_id and signal_type == ^type and created_at >= ^window_start)
      |> Ash.Query.sort(created_at: :desc)
      |> Ash.Query.limit(1)
      |> Ash.read_one!(opts)

    if existing do
      existing |> Ash.Changeset.for_update(:update, attrs) |> Ash.update!(opts)
      false
    else
      AbuseSignal
      |> Ash.Changeset.for_create(:create, Map.merge(attrs, %{app_id: app_id, signal_type: type, state: "open"}))
      |> Ash.create!(opts)

      true
    end
  end

  @doc "Latest 200 signals (optionally of one app), visible to the actor, with `app_name`."
  def list(tenant_id, actor \\ nil, app_id \\ nil) do
    AbuseSignal
    |> then(fn q -> if app_id, do: Ash.Query.filter(q, app_id == ^app_id), else: q end)
    |> Ash.Query.sort(created_at: :desc)
    |> Ash.Query.limit(200)
    |> Ash.Query.load(app: [:name])
    |> Ash.read!(Util.ash_opts(tenant_id, actor))
    |> Enum.map(&Map.put(&1, :app_name, &1.app && &1.app.name))
  end

  @doc """
  Marks an open signal of an app the actor can see as acknowledged (Ash action `:acknowledge`: editors and admins).
  An already acknowledged signal stays as it is. `{:ok, signal, changed?}`, `{:error, :not_found}` (unknown, foreign
  app) or `{:error, %UserError{}}` (dismissed).
  """
  def acknowledge(tenant_id, id, actor) do
    opts = Util.ash_opts(tenant_id, actor)

    case is_binary(id) && Ash.get(AbuseSignal, id, opts ++ [not_found_error?: false]) do
      {:ok, %AbuseSignal{state: "acknowledged"} = signal} ->
        {:ok, signal, false}

      {:ok, %AbuseSignal{state: "open"} = signal} ->
        with {:ok, updated} <- signal |> Ash.Changeset.for_update(:acknowledge, %{}, opts) |> Ash.update(opts),
             do: {:ok, updated, true}

      {:ok, %AbuseSignal{}} ->
        {:error,
         MetriOwl.UserError.new(
           "Nur offene Anomalien können zur Kenntnis genommen werden.",
           "Only open anomalies can be acknowledged."
         )}

      _ ->
        {:error, :not_found}
    end
  end

  @doc "Sets the state of a signal (open, acknowledged, dismissed)."
  def set_state(tenant_id, id, state, actor \\ nil)

  def set_state(tenant_id, id, state, actor) when state in @states do
    opts = Util.ash_opts(tenant_id, actor)

    case is_binary(id) && Ash.get(AbuseSignal, id, opts ++ [not_found_error?: false]) do
      {:ok, %AbuseSignal{} = signal} ->
        with {:ok, _} <- signal |> Ash.Changeset.for_update(:update, %{state: state}) |> Ash.update(opts), do: :ok

      _ ->
        {:error, MetriOwl.UserError.new("Anomalie nicht gefunden.", "Anomaly not found.")}
    end
  end

  def set_state(_tenant_id, _id, _state, _actor),
    do: {:error, MetriOwl.UserError.new("Ungültiger Anomalie-Status.", "Invalid anomaly status.")}
end
