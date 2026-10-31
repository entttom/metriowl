defmodule ReviewRelay.Settings.ReleaseGates do
  @moduledoc """
  Release gates (port of `src/lib/release-gates.ts`): per app version with at least 3 reviews in the last 7 days a
  risk score 0..100 from the 1-star share, the average rating, telemetry events of the last 48 h and the existing
  release risk score. `>= 75` → hold, `>= 50` → warning, else clear.

  An acknowledged gate stays acknowledged until the score rises 10 points above the score at acknowledgement
  (`acknowledged_score`), the computed state becomes hold, or the gate clears.
  """

  require Ash.Query
  alias ReviewRelay.Insights.ReleaseRiskScore
  alias ReviewRelay.Public.TelemetrySignal
  alias ReviewRelay.Reviews.{App, Review}
  alias ReviewRelay.Settings.ReleaseGate
  alias ReviewRelay.Tenancy
  alias ReviewRelay.UserError

  @doc "State after a new evaluation, honouring an acknowledgement baseline (pure, unit-tested)."
  def state_after_acknowledgement(%{existing_state: "acknowledged"} = input) do
    baseline = input[:acknowledged_score] || input[:previous_score] || 0

    cond do
      input.computed_state == "clear" -> "clear"
      input.computed_state == "hold" or input.score >= baseline + 10 -> input.computed_state
      true -> "acknowledged"
    end
  end

  def state_after_acknowledgement(%{computed_state: state}), do: state

  @doc "Evaluates all versions. Returns `%{evaluated, warnings, holds}`."
  def evaluate(tenant_id, now \\ DateTime.utc_now()) do
    opts = Tenancy.system_opts(tenant_id)
    since = DateTime.add(now, -7 * 86_400, :second)
    telemetry_since = DateTime.add(now, -48 * 3600, :second)

    groups =
      Review
      |> Ash.Query.filter(not is_nil(app_version) and app_version != "")
      |> Ash.Query.select([:app_id, :app_version, :rating, :apple_created_at, :created_at])
      |> Ash.read!(opts)
      |> Enum.filter(fn r -> DateTime.compare(r.apple_created_at || r.created_at, since) != :lt end)
      |> Enum.group_by(&{&1.app_id, &1.app_version})
      |> Enum.filter(fn {_, rows} -> length(rows) >= 3 end)

    existing = ReleaseGate |> Ash.read!(opts) |> Map.new(&{{&1.app_id, &1.app_version}, &1})

    Enum.reduce(groups, %{evaluated: 0, warnings: 0, holds: 0}, fn {{app_id, version}, rows}, acc ->
      {score, evidence, reasons} = score(tenant_id, app_id, version, rows, telemetry_since)

      computed =
        cond do
          score >= 75 -> "hold"
          score >= 50 -> "warning"
          true -> "clear"
        end

      gate = Map.get(existing, {app_id, version})

      state =
        state_after_acknowledgement(%{
          existing_state: gate && gate.state,
          acknowledged_score: gate && gate.acknowledged_score,
          previous_score: gate && gate.score,
          computed_state: computed,
          score: score
        })

      attrs = %{
        state: state,
        score: score * 1.0,
        reason: if(reasons == [], do: "Signals within normal range", else: Enum.join(reasons, " · ")),
        evidence_json: Jason.encode!(evidence),
        updated_at: now
      }

      if gate do
        gate |> Ash.Changeset.for_update(:update, attrs) |> Ash.update!(opts)
      else
        ReleaseGate
        |> Ash.Changeset.for_create(
          :create,
          Map.merge(attrs, %{app_id: app_id, app_version: version, first_seen_at: now})
        )
        |> Ash.create!(opts)
      end

      %{
        acc
        | evaluated: acc.evaluated + 1,
          warnings: acc.warnings + if(state == "warning", do: 1, else: 0),
          holds: acc.holds + if(state == "hold", do: 1, else: 0)
      }
    end)
  end

  defp score(tenant_id, app_id, version, rows, telemetry_since) do
    opts = Tenancy.system_opts(tenant_id)
    count = length(rows)
    avg = Enum.sum(Enum.map(rows, & &1.rating)) / count
    one_share = Enum.count(rows, &(&1.rating == 1)) / count

    signals =
      TelemetrySignal
      |> Ash.Query.filter(app_id == ^app_id and app_version == ^version and last_seen_at >= ^telemetry_since)
      |> Ash.read!(opts)

    events = signals |> Enum.map(&(&1.event_count || 0)) |> Enum.sum()

    risk =
      ReleaseRiskScore
      |> Ash.Query.filter(app_id == ^app_id and version == ^version)
      |> Ash.Query.sort(updated_at: :desc)
      |> Ash.Query.limit(1)
      |> Ash.read_one!(opts)
      |> case do
        nil -> 0
        %{risk_score: value} -> value || 0
      end

    rating_part =
      cond do
        avg < 2 -> 35
        avg < 3 -> 20
        avg < 3.5 -> 10
        true -> 0
      end

    raw = one_share * 40 + rating_part + min(25, :math.log10(events + 1) * 8) + risk * 0.25
    score = raw |> min(100) |> round()

    evidence = %{
      reviewCount: count,
      averageRating: Float.round(avg * 1.0, 2),
      oneStarShare: Float.round(one_share * 1.0, 3),
      telemetryEvents: events,
      telemetrySignals: length(signals),
      existingReleaseRisk: risk,
      windowDays: 7
    }

    reasons =
      [
        one_share >= 0.5 && "#{round(one_share * 100)}% 1-star reviews",
        avg < 3 && "average rating #{:erlang.float_to_binary(avg * 1.0, decimals: 2)}",
        events > 0 && "#{events} telemetry events",
        risk >= 60 && "release risk #{risk}"
      ]
      |> Enum.filter(&is_binary/1)

    {score, evidence, reasons}
  end

  @doc "Gates (optionally of one app) with `app_name`, ordered hold → warning → acknowledged → clear, score desc."
  def list(tenant_id, app_id \\ nil) do
    opts = Tenancy.system_opts(tenant_id)
    apps = App |> Ash.read!(opts) |> Map.new(&{&1.id, &1.name})
    rank = %{"hold" => 0, "warning" => 1, "acknowledged" => 2}

    ReleaseGate
    |> then(fn q -> if app_id, do: Ash.Query.filter(q, app_id == ^app_id), else: q end)
    |> Ash.read!(opts)
    |> Enum.filter(&Map.has_key?(apps, &1.app_id))
    |> Enum.sort_by(&{Map.get(rank, &1.state, 3), -&1.score, -DateTime.to_unix(&1.updated_at, :microsecond)})
    |> Enum.map(&Map.put(Map.from_struct(&1), :app_name, Map.get(apps, &1.app_id)))
  end

  @doc "Acknowledges a gate in state warning/hold (records the score as baseline)."
  def acknowledge(tenant_id, actor, id) do
    now = DateTime.utc_now()

    case Ash.get(ReleaseGate, id, Tenancy.system_opts(tenant_id, not_found_error?: false)) do
      {:ok, %ReleaseGate{state: state} = gate} when state in ["warning", "hold"] ->
        with {:ok, gate} <-
               gate
               |> Ash.Changeset.for_update(:update, %{
                 state: "acknowledged",
                 acknowledged_score: gate.score,
                 acknowledged_at: now,
                 updated_at: now
               })
               |> Ash.update(Tenancy.opts(actor)) do
          ReviewRelay.Audit.log(tenant_id, "release_gate.acknowledged",
            entity_type: "release_gate",
            entity_id: gate.id,
            actor: actor,
            detail: %{score: gate.score}
          )

          {:ok, gate}
        end

      _ ->
        {:error,
         UserError.new(
           "Dieses Release Gate kann nicht bestätigt werden.",
           "This release gate cannot be acknowledged."
         )}
    end
  end
end
