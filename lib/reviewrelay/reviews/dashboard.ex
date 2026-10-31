defmodule ReviewRelay.Reviews.Dashboard do
  @moduledoc """
  Read-only queries for the dashboard (`src/lib/dashboard.ts`): active incidents, the app health strip and the admin
  backup reminder. Every query is restricted to the actor's accessible apps.
  """

  require Ash.Query
  require Ash.Sort
  require Logger

  alias ReviewRelay.Actor
  alias ReviewRelay.Reviews.{App, Display, Review}
  alias ReviewRelay.Tenancy

  @day_ms 86_400_000

  defp safe(fun, default) do
    fun.()
  rescue
    error ->
      Logger.warning("[dashboard] query failed: #{Exception.message(error)}")
      default
  end

  defp app_scope(query, %Actor{app_ids: :all}, _field), do: query
  defp app_scope(query, %Actor{app_ids: ids}, :app_id), do: Ash.Query.filter(query, app_id in ^ids)

  @doc "Active (not resolved) incidents, critical and larger ones first, plus the total: `%{rows, total}`."
  def active_incidents(%Actor{} = actor, limit \\ 3) do
    sys = Tenancy.system_opts(actor.tenant_id)

    safe(
      fn ->
        base = ReviewRelay.Intelligence.Incident |> Ash.Query.filter(status != "resolved") |> app_scope(actor, :app_id)

        rows =
          base
          |> Ash.Query.sort([
            {Ash.Sort.expr_sort(if(severity == "critical", do: 0, else: 1), :integer), :asc},
            {:review_count, :desc},
            {:updated_at, :desc}
          ])
          |> Ash.Query.limit(max(1, limit))
          |> Ash.Query.load(:app)
          |> Ash.read!(sys)

        %{rows: rows, total: Ash.count!(base, sys)}
      end,
      %{rows: [], total: 0}
    )
  end

  @doc "Enabled accessible apps with health score, open reviews and active incidents; weakest first."
  def app_health(%Actor{} = actor, limit \\ 8) do
    sys = Tenancy.system_opts(actor.tenant_id)
    apps = App |> Ash.Query.filter(enabled == true) |> Ash.read!(Tenancy.opts(actor))
    ids = Enum.map(apps, & &1.id)
    closed = Display.closed_statuses()

    scores =
      safe(
        fn ->
          ReviewRelay.Insights.AppHealthScore
          |> Ash.Query.filter(app_id in ^ids)
          |> Ash.read!(sys)
          |> Map.new(&{&1.app_id, &1.score})
        end,
        %{}
      )

    open =
      Review
      |> Ash.Query.filter(app_id in ^ids and status not in ^closed)
      |> Ash.Query.select([:app_id])
      |> Ash.read!(sys)
      |> Enum.frequencies_by(& &1.app_id)

    incidents =
      safe(
        fn ->
          ReviewRelay.Intelligence.Incident
          |> Ash.Query.filter(app_id in ^ids and status != "resolved")
          |> Ash.Query.select([:app_id])
          |> Ash.read!(sys)
          |> Enum.frequencies_by(& &1.app_id)
        end,
        %{}
      )

    apps
    |> Enum.map(fn app ->
      %{
        app_id: app.id,
        name: app.name,
        score: Map.get(scores, app.id),
        open_reviews: Map.get(open, app.id, 0),
        active_incidents: Map.get(incidents, app.id, 0)
      }
    end)
    |> Enum.sort_by(fn row -> {if(is_nil(row.score), do: 1, else: 0), row.score || 0, String.downcase(row.name)} end)
    |> Enum.take(limit)
  end

  @doc """
  Admin backup reminder or nil: external backup failed or older than 3 days, or — without an external target — no
  backup downloaded in the last 30 days. `%{kind: :external_error | :external_stale | :manual_stale, last_backup_at}`.
  """
  def backup_reminder(tenant_id, now \\ DateTime.utc_now()) do
    sys = Tenancy.system_opts(tenant_id)

    external =
      safe(fn -> Ash.get!(ReviewRelay.Settings.ExternalBackupSetting, 1, Keyword.put(sys, :error?, false)) end, nil)

    if external && external.enabled do
      last = Map.get(external, :last_backup_at)

      cond do
        Map.get(external, :last_error) not in [nil, ""] ->
          %{kind: :external_error, last_backup_at: last}

        is_nil(last) or DateTime.diff(now, last, :millisecond) > 3 * @day_ms ->
          %{kind: :external_stale, last_backup_at: last}

        true ->
          nil
      end
    else
      manual =
        safe(
          fn ->
            ReviewRelay.Accounts.AuditLog
            |> Ash.Query.filter(event == "backup.database_downloaded")
            |> Ash.Query.sort(created_at: :desc)
            |> Ash.Query.limit(1)
            |> Ash.read_one!(sys)
          end,
          nil
        )

      last = manual && manual.created_at

      if is_nil(last) or DateTime.diff(now, last, :millisecond) > 30 * @day_ms,
        do: %{kind: :manual_stale, last_backup_at: last},
        else: nil
    end
  end
end
