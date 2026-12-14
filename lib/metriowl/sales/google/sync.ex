defmodule MetriOwl.Sales.Google.Sync do
  @moduledoc """
  One import pass for a **Google Play source** (`store: "google_play"`), called by `MetriOwl.Sales.Sync` for every
  enabled source of the tenant under the node-global per-source lock (the post-pass steps - insights, reports, alerts,
  report delivery - still run once per tenant pass for both stores). Runs as the system actor.

  ## What a pass does

  1. **List** the bucket (`pubsite_prod_rev_<developer id>`, read only) per enabled report type and month prefix:
     `sales/` (`sales_enabled`), `earnings/` (`finance_enabled`) and, for every app of the source's Google Play
     connection with a package name, `stats/installs/installs_<package>_` (`analytics_enabled`). Files older than the
     month of `history_from` are ignored. The listing gives every object's `md5Hash` (or `generation`), which is the
     **change token**: an object whose token equals the stored import's `checksum` is *never downloaded again*. This
     also is the correction check: Google re-writes closed months for some days after they ended, and the next pass sees
     the new token - no fixed "last N months" window is needed, and re-checking costs one listing, not a download.
  2. **Download** only new or changed objects, **newest month first** (sales, earnings, installs of a month before the
     older months), verify the MD5 against the listing, unpack ZIPs in memory (entry-count and size caps, see
     `Google.Archive`), and hand the CSVs to `Sales.Importer.import_google/5` (replace the object's rows in one
     transaction, rebuild `sales_daily`). A failing object is recorded on its import (`error`, back-off 3 h per attempt up
     to 24 h) and never blocks the others.
  3. Update the source: `capabilities` per report type, `status`, `sales_synced_through`, `finance_synced_through`,
     `last_success_at`, `last_error`, `rate_limited_until`.

  ## Budgets, limits, resilience

  A pass has a time budget (4 minutes) and a request budget (200 listings and downloads); what is left is picked up by
  the next pass (`status: "backfilling"` while objects are still due, the worker snoozes 2 minutes while a backfill made
  progress). `429` and rate-limit style `403` set `rate_limited_until` and stop the pass; `5xx`/network errors stop it
  as `error` and retry next pass; `401` or a service account that cannot be used is `attention`; a `403` on a report
  type marks that capability `forbidden` and the source `attention` with guidance on the Play Console permission (the
  other report types are still imported; switch the report type off to clear the warning); `404` on the bucket is
  `attention` (wrong bucket id). No tight loops: nothing is retried within a pass except the single token refresh.
  Demo mode and `DemoMode.outbound_allowed?() == false` never reach this module (`Sales.Sync` guards).

  ## Data freshness (monthly files)

  Google writes **one file per month** that grows daily (sales: orders of the month so far, UTC days; installs: Pacific
  days, UNVERIFIED). A day's orders therefore appear with the next daily update of the month file, not as separate day
  reports. `sales_synced_through` is **the last day covered by the newest file's content**: for a closed month
  (ended more than 2 days ago) its last day, for the running month the date of the latest order row in the file (a
  quiet day at the end of the file is not "covered" - the UI says "data through"), `nil` when no sales file was
  imported. It does **not** express contiguity (there is no per-day gap detection for Google); missing months are
  reported by `Sources.status/1` as `google.missing_months`. `finance_synced_through` is the newest month with an
  imported earnings file.

  ## Options

  `force: true` (also retry failed objects before their back-off), `today: Date` (UTC day, tests),
  `time_budget_ms`, `request_budget`.
  """

  import Ecto.Query, only: [from: 2]

  require Ash.Query

  alias MetriOwl.Repo
  alias MetriOwl.Reviews.{App, GooglePlayConnection}
  alias MetriOwl.Sales.Google.{Archive, Client, Errors}
  alias MetriOwl.Sales.{Importer, Insights, SalesSource}
  alias MetriOwl.Tenancy
  alias MetriOwl.Workers.TenantJob

  @time_budget_ms 240_000
  @request_budget 200
  @kind_order %{"google_sales" => 0, "google_earnings" => 1, "google_installs" => 2}

  @sales_re ~r"\Asales/salesreport_(\d{4})(\d{2})(?:[^/]*)\.(?:zip|csv)\z"
  @earnings_re ~r"\Aearnings/earnings_(\d{4})(\d{2})(?:[^/]*)\.(?:zip|csv)\z"
  @installs_re ~r"\Astats/installs/installs_(.+)_(\d{4})(\d{2})_(overview|country)\.csv\z"

  @doc "Runs the pass for one source; returns the summary `Sales.Sync` needs (`status`, `fetched`, `more_work?`, ...)."
  @spec sync_source(String.t(), struct(), keyword()) :: map()
  def sync_source(tenant_id, %SalesSource{} = source, opts \\ []) do
    now = DateTime.utc_now()

    case usable(tenant_id, source, now) do
      {:ok, connection} -> run(tenant_id, source, connection, now, opts)
      {:skip, status, reason} -> skip(tenant_id, source, status, reason)
    end
  end

  # ------------------------------------------------------------------------------------------------ preconditions

  defp usable(tenant_id, source, now) do
    connection = source.google_play_connection_id && get_connection(tenant_id, source.google_play_connection_id)

    cond do
      not Client.valid_bucket?(source.gcs_bucket) -> {:skip, "attention", :bucket_missing}
      is_nil(connection) -> {:skip, "disconnected", :no_connection}
      connection.enabled == false -> {:skip, "paused", :connection_disabled}
      rate_limited?(source, now) -> {:skip, source.status, :rate_limited}
      true -> {:ok, connection}
    end
  end

  defp rate_limited?(%{rate_limited_until: %DateTime{} = until}, now), do: DateTime.compare(until, now) == :gt
  defp rate_limited?(_, _), do: false

  defp get_connection(tenant_id, id) do
    Ash.get!(GooglePlayConnection, id, Tenancy.system_opts(tenant_id, not_found_error?: false))
  rescue
    _ -> nil
  end

  defp skip(tenant_id, source, status, reason) do
    if reason in [:no_connection, :connection_disabled] and source.status != status do
      update_source(tenant_id, source, %{status: status})
    end

    %{
      source_id: source.id,
      status: status,
      skipped: reason,
      fetched: 0,
      more_work?: false,
      rate_limited_until: if(reason == :rate_limited, do: source.rate_limited_until)
    }
  end

  # ------------------------------------------------------------------------------------------------ pass

  defp run(tenant_id, source, connection, now, opts) do
    update_source(tenant_id, source, %{last_sync_started_at: now})
    TenantJob.step(%{slug: tenant_id}, "sales relink (google)", fn -> Importer.relink_google(tenant_id, source) end)

    TenantJob.step(%{slug: tenant_id}, "sales reset installs (google)", fn ->
      Importer.reset_orphaned_installs(tenant_id, source.id)
    end)

    pass = %{
      tenant_id: tenant_id,
      source: source,
      ctx: Client.ctx(tenant_id, connection, source.gcs_bucket),
      now: now,
      today: opts[:today] || Date.utc_today(),
      force?: opts[:force] == true,
      deadline: System.monotonic_time(:millisecond) + (opts[:time_budget_ms] || @time_budget_ms),
      requests_left: opts[:request_budget] || @request_budget,
      halted: nil,
      problems: [],
      caps: decode_map(source.capabilities_json),
      stats: %{fetched: 0, imported: 0, corrected: 0, unchanged: 0, failed: 0},
      more_work: false
    }

    pass
    |> list_phase()
    |> download_phase()
    |> finish()
  end

  defp can_continue?(pass) do
    pass.halted == nil and pass.requests_left > 0 and System.monotonic_time(:millisecond) < pass.deadline
  end

  defp spend(pass), do: %{pass | requests_left: pass.requests_left - 1}

  defp halt(%{halted: nil} = pass, reason), do: %{pass | halted: reason}
  defp halt(pass, _reason), do: pass

  defp bump(pass, key), do: update_in(pass.stats[key], &(&1 + 1))

  defp problem(pass, reason) do
    code = Errors.classify(reason)

    if Enum.any?(pass.problems, &(Errors.classify(&1) == code)),
      do: pass,
      else: %{pass | problems: pass.problems ++ [reason]}
  end

  # ------------------------------------------------------------------------------------------------ listing

  defp list_phase(pass) do
    source = pass.source

    pass
    |> Map.put(:entries, [])
    |> list_kind("sales", source.sales_enabled, ["sales/"])
    |> list_kind("finance", source.finance_enabled, ["earnings/"])
    |> list_kind("analytics", source.analytics_enabled, install_prefixes(pass))
  end

  defp install_prefixes(pass) do
    connection_id = pass.source.google_play_connection_id

    App
    |> Ash.Query.filter(google_play_connection_id == ^connection_id and not is_nil(google_package_name))
    |> Ash.read!(Tenancy.system_opts(pass.tenant_id))
    |> Enum.map(& &1.google_package_name)
    |> Enum.filter(&Regex.match?(~r/\A[A-Za-z0-9._-]{1,200}\z/, &1))
    |> Enum.uniq()
    |> Enum.sort()
    |> Enum.map(&"stats/installs/installs_#{&1}_")
  end

  defp list_kind(pass, _cap, false, _prefixes), do: pass
  defp list_kind(pass, _cap, _enabled, []), do: pass

  defp list_kind(pass, cap, true, prefixes) do
    {pass, objects, outcome} =
      Enum.reduce_while(prefixes, {pass, [], :ok}, fn prefix, {pass, acc, _} ->
        if can_continue?(pass) do
          pass = spend(pass)

          case Client.list_objects(pass.ctx, prefix) do
            {:ok, objects} -> {:cont, {pass, acc ++ objects, :ok}}
            {:error, reason} -> {:halt, {pass, acc, {:error, reason}}}
          end
        else
          {:halt, {budget_exhausted(pass), acc, :budget}}
        end
      end)

    pass = apply_listing(pass, cap, objects, outcome)
    entries = objects |> Enum.flat_map(&entry(&1, pass.source)) |> Enum.filter(&wanted?(&1, pass))
    %{pass | entries: pass.entries ++ entries}
  end

  defp apply_listing(pass, cap, objects, :ok) do
    put_cap(pass, cap, if(objects == [], do: "empty", else: "ok"))
  end

  defp apply_listing(pass, _cap, _objects, :budget), do: pass

  defp apply_listing(pass, cap, _objects, {:error, :forbidden}) do
    pass |> put_cap(cap, "forbidden") |> problem(:forbidden)
  end

  defp apply_listing(pass, _cap, _objects, {:error, reason})
       when reason in [:unauthorized, :bad_credentials, :bucket_missing] do
    pass |> problem(reason) |> halt({:fatal, reason})
  end

  defp apply_listing(pass, _cap, _objects, {:error, {:rate_limited, until}}), do: halt(pass, {:rate_limited, until})
  defp apply_listing(pass, _cap, _objects, {:error, :outbound_disabled}), do: halt(pass, {:fatal, :outbound_disabled})
  defp apply_listing(pass, _cap, _objects, {:error, reason}), do: halt(pass, {:upstream, reason})

  defp put_cap(pass, cap, state), do: %{pass | caps: Map.put(pass.caps, cap, state)}

  # ------------------------------------------------------------------------------------------------ entries

  @doc false
  # Maps a listed object to a plan entry; `[]` for everything that is not a report we import.
  @spec entry(map(), struct()) :: [map()]
  def entry(object, _source) do
    name = object.name

    cond do
      match = Regex.run(@sales_re, name) -> plan(object, "google_sales", match, %{})
      match = Regex.run(@earnings_re, name) -> plan(object, "google_earnings", match, %{})
      match = Regex.run(@installs_re, name) -> installs_plan(object, match)
      true -> []
    end
  end

  defp installs_plan(object, [_, package, year, month, type]) do
    plan(object, "google_installs", [nil, year, month], %{package: package, source_type: type})
  end

  defp plan(object, kind, [_, year, month | _], extra) do
    case Date.new(String.to_integer(year), String.to_integer(month), 1) do
      {:ok, date} -> [Map.merge(%{kind: kind, month: date, object: object, name: Path.basename(object.name)}, extra)]
      _ -> []
    end
  end

  defp wanted?(entry, pass) do
    first = history_month(pass.source, pass.today)
    last = pass.today |> Date.beginning_of_month() |> Date.shift(month: 1)
    Date.compare(entry.month, first) != :lt and Date.compare(entry.month, last) != :gt
  end

  defp history_month(source, today) do
    Date.beginning_of_month(source.history_from || Date.shift(today, month: -24))
  end

  # ------------------------------------------------------------------------------------------------ download

  defp download_phase(pass) do
    window = history_month(pass.source, pass.today)
    imports = Importer.list_imports(pass.tenant_id, pass.source.id, Importer.google_kinds(), window)
    existing = Map.new(imports, &{{&1.kind, &1.period_start, &1.discriminator}, &1})

    due =
      pass.entries
      |> Enum.filter(&due?(&1, Map.get(existing, {&1.kind, &1.month, &1.name}), pass))
      |> Enum.sort_by(fn e -> {-Date.to_gregorian_days(e.month), Map.fetch!(@kind_order, e.kind), e.name} end)

    process(pass, due)
  end

  # New object, changed token, or a failed/pending import whose retry time arrived (or `force`).
  defp due?(_entry, nil, _pass), do: true

  defp due?(entry, import, pass) do
    changed? = import.checksum != entry.object.token

    if changed? or import.status in ["pending", "error", "partial"],
      do: retry_due?(import, pass),
      else: false
  end

  defp retry_due?(import, pass) do
    pass.force? or is_nil(import.next_attempt_at) or DateTime.compare(import.next_attempt_at, pass.now) != :gt
  end

  defp process(pass, []), do: pass

  defp process(pass, [entry | rest]) do
    if can_continue?(pass) do
      pass |> spend() |> fetch_one(entry) |> process(rest)
    else
      budget_exhausted(pass)
    end
  end

  # Objects are left for the next pass; after a halt (error, rate limit) that is not "more work".
  defp budget_exhausted(%{halted: nil} = pass), do: %{pass | more_work: true}
  defp budget_exhausted(pass), do: pass

  defp fetch_one(pass, entry) do
    object = entry.object

    case Client.download(pass.ctx, object.name, object.md5) do
      {:ok, %{raw: raw}} ->
        import_object(bump(pass, :fetched), entry, raw)

      {:error, reason} ->
        object_failed(pass, entry, reason)
    end
  end

  defp import_object(pass, entry, raw) do
    case Archive.csv_entries(raw) do
      {:ok, files} ->
        info =
          entry
          |> Map.take([:kind, :month, :name, :package, :source_type])
          |> Map.merge(%{token: entry.object.token, bytes: byte_size(raw)})

        case Importer.import_google(pass.tenant_id, pass.source, info, Enum.map(files, & &1.data)) do
          {:ok, %{outcome: outcome}} -> bump(pass, outcome)
          {:error, reason} -> object_failed(pass, entry, reason, not match?({:invalid_report, _}, reason))
        end

      {:error, reason} ->
        object_failed(pass, entry, reason)
    end
  end

  # Returns the pass with the problem recorded and the object marked failed (unless the import already did).
  defp object_failed(pass, entry, reason, mark? \\ true) do
    spec = Importer.google_spec(entry.kind, entry.month, entry.name)
    classify_failure(pass, entry, spec, reason, mark?)
  end

  defp classify_failure(pass, _entry, _spec, {:rate_limited, until}, _mark?), do: halt(pass, {:rate_limited, until})

  defp classify_failure(pass, entry, spec, reason, mark?) when reason in [:unauthorized, :bad_credentials] do
    mark(pass, spec, entry.object.token, reason, mark?, 900)
    pass |> problem(reason) |> halt({:fatal, reason}) |> bump(:failed)
  end

  defp classify_failure(pass, entry, spec, :forbidden, mark?) do
    mark(pass, spec, entry.object.token, :forbidden, mark?, 3600)
    pass |> put_cap(cap_of(entry.kind), "forbidden") |> problem(:forbidden) |> bump(:failed)
  end

  defp classify_failure(pass, entry, spec, {:upstream, _} = reason, mark?) do
    mark(pass, spec, entry.object.token, reason, mark?, 900)
    pass |> halt({:upstream, reason}) |> bump(:failed)
  end

  defp classify_failure(pass, entry, spec, reason, mark?) do
    mark(pass, spec, entry.object.token, reason, mark?, nil)

    pass =
      if Errors.persistent?(reason) or match?({:invalid_report, _}, reason),
        do: problem(pass, reason),
        else: pass

    bump(pass, :failed)
  end

  defp mark(pass, spec, token, reason, true, retry_in) do
    opts = [checksum: token, retry_complete: true] ++ if(retry_in, do: [retry_in: retry_in], else: [])
    Importer.mark_failed(pass.tenant_id, pass.source, spec, reason, opts)
    :ok
  end

  defp mark(_pass, _spec, _token, _reason, false, _retry_in), do: :ok

  defp cap_of("google_sales"), do: "sales"
  defp cap_of("google_earnings"), do: "finance"
  defp cap_of("google_installs"), do: "analytics"

  # ------------------------------------------------------------------------------------------------ finish

  defp finish(pass) do
    source = pass.source
    tenant_id = pass.tenant_id
    outcome = outcome(pass)
    through = sales_through(pass)
    finance_through = finance_through(pass)
    now = DateTime.utc_now()

    attrs =
      %{
        status: outcome.status,
        sales_synced_through: through,
        finance_synced_through: finance_through || source.finance_synced_through,
        rate_limited_until: outcome.rate_limited_until
      }
      |> Map.merge(caps_change(pass, source))
      |> Map.merge(outcome.error_attrs)
      |> Map.merge(if outcome.success?, do: %{last_success_at: now}, else: %{})
      |> Map.merge(if source.resync_requested_at && outcome.success?, do: %{resync_requested_at: nil}, else: %{})

    update_source(tenant_id, source, attrs)
    notify_health(pass, outcome)

    %{
      source_id: source.id,
      status: outcome.status,
      fetched: pass.stats.fetched,
      stats: pass.stats,
      more_work?: pass.more_work,
      rate_limited_until: outcome.rate_limited_until,
      synced_through: through
    }
  end

  defp caps_change(pass, source) do
    if pass.caps == decode_map(source.capabilities_json),
      do: %{},
      else: %{capabilities_json: Jason.encode!(Map.put(pass.caps, "checked_at", iso_now()))}
  end

  defp iso_now, do: DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601()

  defp outcome(pass) do
    base = %{success?: false, rate_limited_until: nil, error_attrs: %{}, status: "ok", reason: nil}
    now = DateTime.utc_now()

    cond do
      match?({:fatal, _}, pass.halted) ->
        {:fatal, reason} = pass.halted
        failure(base, "attention", reason, now)

      match?({:upstream, _}, pass.halted) ->
        {:upstream, reason} = pass.halted
        failure(base, "error", reason, now)

      pass.problems != [] ->
        failure(%{base | rate_limited_until: limited(pass)}, "attention", hd(pass.problems), now)

      true ->
        success = pass.halted == nil or (match?({:rate_limited, _}, pass.halted) and pass.stats.fetched > 0)

        %{
          base
          | success?: success,
            rate_limited_until: limited(pass),
            status: if(pass.more_work, do: "backfilling", else: "ok"),
            error_attrs: if(success, do: %{last_error: nil}, else: %{})
        }
    end
  end

  defp failure(base, status, reason, now) do
    %{base | status: status, reason: reason, error_attrs: %{last_error: Errors.store_text(reason), last_error_at: now}}
  end

  defp limited(%{halted: {:rate_limited, until}}), do: until
  defp limited(_), do: nil

  defp notify_health(pass, %{status: status, reason: reason}) do
    previous = pass.source.status
    text = reason && Errors.store_text(reason)

    cond do
      status == "attention" ->
        Insights.report_sync_failure(pass.tenant_id, pass.source.id, text)

      status == "error" and previous == "error" ->
        Insights.report_sync_failure(pass.tenant_id, pass.source.id, text)

      # A healthy pass clears the failure only once no report is failing any more: a pass that merely did not
      # retry the failing report yet is no recovery (otherwise every retry would announce the failure anew). Not
      # tied to the previous status, so a failure kept open by such a pass is cleared by a later healthy one.
      status in ["ok", "backfilling"] ->
        unless Importer.failing?(pass.tenant_id, pass.source.id),
          do: Insights.clear_sync_failure(pass.tenant_id, pass.source.id)

      true ->
        :ok
    end
  end

  # ------------------------------------------------------------------------------------------------ data through

  # The last day covered by the newest complete sales file (see the module doc).
  defp sales_through(%{source: %{sales_enabled: false}}), do: nil

  defp sales_through(pass) do
    window = history_month(pass.source, pass.today)

    pass.tenant_id
    |> Importer.list_imports(pass.source.id, ["google_sales"], window)
    |> Enum.filter(&(&1.status == "complete"))
    |> Enum.sort_by(& &1.period_start, {:desc, Date})
    |> Enum.find_value(&covered_until(&1, pass))
  end

  defp covered_until(import, pass) do
    if Date.compare(import.period_end, Date.add(pass.today, -2)) == :lt do
      import.period_end
    else
      prefix = Tenancy.prefix(pass.tenant_id)

      Repo.one(from(f in "sales_facts", where: f.import_id == ^import.id, select: max(f.report_date)), prefix: prefix)
    end
  end

  defp finance_through(pass) do
    window = history_month(pass.source, pass.today)

    pass.tenant_id
    |> Importer.list_imports(pass.source.id, ["google_earnings"], window)
    |> Enum.filter(&(&1.status == "complete"))
    |> Enum.map(& &1.period_start)
    |> Enum.max(Date, fn -> nil end)
    |> case do
      nil -> nil
      date -> Calendar.strftime(date, "%Y-%m")
    end
  end

  # ------------------------------------------------------------------------------------------------ helpers

  defp update_source(tenant_id, source, attrs) do
    opts = Tenancy.system_opts(tenant_id)

    case Ash.get(SalesSource, source.id, Keyword.put(opts, :not_found_error?, false)) do
      {:ok, %SalesSource{} = current} -> current |> Ash.Changeset.for_update(:update, attrs, opts) |> Ash.update!(opts)
      _ -> nil
    end
  end

  defp decode_map(json) when is_binary(json) do
    case Jason.decode(json) do
      {:ok, %{} = map} -> map
      _ -> %{}
    end
  end

  defp decode_map(_), do: %{}
end
