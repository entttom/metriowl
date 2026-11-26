defmodule MetriOwl.ProductAnalytics.DemoData do
  @moduledoc """
  Synthetic product analytics for the demo workspace (`MetriOwl.DemoSeed.Workspace.insert_configuration/1`):
  one app key per demo app and platform, feature definitions, ~60 days of installations, sessions and events with
  feature states, versions that follow the demo release notes, and the aggregates computed by the maintenance job.

  **Everything here is invented** and generated deterministically with its own random seed (the global seed of the
  demo is restored afterwards, so the rest of the demo content does not change). No request leaves the server.
  """

  alias MetriOwl.ProductAnalytics.{Keys, Maintenance}
  alias MetriOwl.Repo

  @days 45
  @seed {20_261_121, 17, 4}

  # {country, region, weight} of the invented senders (GeoIP results; no IP addresses exist in the demo).
  @places [
    {"AT", "Vienna", 0.22},
    {"AT", "Styria", 0.08},
    {"DE", "Bavaria", 0.18},
    {"DE", "Berlin", 0.12},
    {"DE", "North Rhine-Westphalia", 0.1},
    {"CH", "Zurich", 0.1},
    {"US", "California", 0.08},
    {"GB", "England", 0.07},
    {"NL", "North Holland", 0.05}
  ]

  @errors [
    {"DecodingError", "keyNotFound(CodingKeys(stringValue: \"plan\"))", "error", "handled"},
    {"URLError", "The request timed out.", "error", "handled"},
    {"EXC_BAD_ACCESS", "KERN_INVALID_ADDRESS at 0x0000000000000010", "fatal", "crash"},
    {"IllegalStateException", "Fragment not attached to a context.", "fatal", "unhandled"}
  ]

  @apps %{
    pulse: %{
      installs: 60,
      platforms: [{"ios", 0.8}, {"ipados", 0.2}],
      versions: [{"3.8.2", 999}, {"3.9.0", 58}, {"3.9.1", 30}, {"4.0.0", 11}],
      events: ~w(workout_started workout_completed plan_opened sleep_logged ai_coach_opened settings_opened),
      features: [
        {"workouts", "Workouts", ~w(workout_started workout_completed), 0.92},
        {"sleep", "Schlaftracking", ~w(sleep_logged), 0.41},
        {"ai_coach", "KI-Coach", ~w(ai_coach_opened), 0.27},
        {"notifications", "Mitteilungen", [], 0.63}
      ]
    },
    budget: %{
      installs: 40,
      platforms: [{"android", 1.0}],
      versions: [{"2.14.4", 999}, {"2.15.0", 50}, {"2.15.3", 20}],
      events: ~w(expense_created budget_opened bank_sync_started bank_sync_failed export_created),
      features: [
        {"bank_sync", "Bankanbindung", ~w(bank_sync_started), 0.58},
        {"budgets", "Budgets", ~w(budget_opened), 0.71},
        {"export", "Export", ~w(export_created), 0.18},
        {"notifications", "Mitteilungen", [], 0.55}
      ]
    },
    cook: %{
      installs: 50,
      platforms: [{"ios", 0.5}, {"ipados", 0.1}, {"android", 0.4}],
      versions: [{"5.1.4", 999}, {"5.2.0", 40}, {"5.2.1", 6}],
      events: ~w(recipe_opened recipe_saved shopping_list_opened meal_plan_created ai_recipe_generated),
      features: [
        {"shopping_list", "Einkaufsliste", ~w(shopping_list_opened), 0.77},
        {"meal_plan", "Wochenplan", ~w(meal_plan_created), 0.39},
        {"ai_recipes", "KI-Rezepte", ~w(ai_recipe_generated), 0.22},
        {"notifications", "Mitteilungen", [], 0.48}
      ]
    }
  }

  @doc "Seeds the demo tenant. `ctx` needs `tenant_id`, `prefix`, `now` and `apps` (`%{key => %{id: …}}`)."
  def seed(%{tenant_id: tenant_id, prefix: prefix, now: now, apps: apps}) do
    previous = :rand.export_seed()
    :rand.seed(:exsss, @seed)

    try do
      today = DateTime.to_date(now)
      ts = now |> DateTime.to_naive() |> NaiveDateTime.truncate(:microsecond)

      for {key, spec} <- @apps, app = apps[key], app do
        insert_keys(tenant_id, prefix, app.id, spec, ts)
        insert_features(prefix, app.id, spec, ts)
        insert_flags(prefix, app.id, ts)
        installs = installations(app.id, spec, today)
        insert(prefix, "pa_installations", Enum.map(installs, &installation_row/1))
        {sessions, events} = activity(app.id, spec, installs, ts)
        insert(prefix, "pa_sessions", sessions)
        insert(prefix, "pa_events", events)
        insert(prefix, "pa_errors", error_reports(app.id, sessions, ts))
        insert(prefix, "pa_feature_daily", feature_history(app.id, spec, installs, today, ts))
      end

      Maintenance.run(tenant_id, today: today, now: now)
      :ok
    after
      restore_seed(previous)
    end
  end

  def seed(_ctx), do: :ok

  # `:rand` keeps its state in the process dictionary; without an earlier seed there is nothing to restore.
  defp restore_seed(:undefined), do: Process.delete(:rand_seed)
  defp restore_seed(state), do: :rand.seed(state)

  # ------------------------------------------------------------------------------------------------ keys, features

  defp insert_keys(tenant_id, prefix, app_id, spec, ts) do
    platforms =
      spec.platforms
      |> Enum.map(fn {p, _} -> if p == "ipados", do: "ios", else: p end)
      |> Enum.uniq()

    for platform <- platforms do
      id = Ash.UUID.generate()
      key = Keys.generate()

      Repo.insert_all(
        "pa_app_keys",
        [
          %{
            id: id,
            app_id: app_id,
            key: key,
            platform: platform,
            label: "Produktion",
            status: "active",
            created_by: "demo",
            last_used_at: ts,
            created_at: NaiveDateTime.add(ts, -70 * 86_400),
            updated_at: ts
          }
        ],
        prefix: prefix
      )

      Repo.insert_all(
        "pa_key_directory",
        [%{key_hash: Keys.digest(key), tenant_id: tenant_id, key_id: id, created_at: ts}],
        prefix: "public"
      )
    end
  end

  defp insert_features(prefix, app_id, spec, ts) do
    rows =
      spec.features
      |> Enum.with_index()
      |> Enum.map(fn {{key, label, events, _p}, i} ->
        %{
          id: Ash.UUID.generate(),
          app_id: app_id,
          key: key,
          label: label,
          usage_events: events,
          position: i,
          created_at: ts,
          updated_at: ts
        }
      end)

    insert(prefix, "pa_features", rows)
  end

  defp insert_flags(prefix, app_id, ts) do
    rows =
      for {key, value, env} <- [
            {"new_onboarding", "on", ""},
            {"paywall_variant", "b", "release"},
            {"verbose_logging", "1", "debug"}
          ] do
        %{
          id: Ash.UUID.generate(),
          app_id: app_id,
          key: key,
          value: value,
          environment: env,
          enabled: true,
          created_at: ts,
          updated_at: ts
        }
      end

    insert(prefix, "pa_feature_flags", rows)
  end

  # ------------------------------------------------------------------------------------------------ installations

  defp installations(app_id, spec, today) do
    for _ <- 1..spec.installs do
      first = Date.add(today, -:rand.uniform(@days) + 1)
      platform = weighted(spec.platforms)
      # retention: a share of the installations stays, the rest fades out
      loyal = :rand.uniform() < 0.35

      active_days =
        Date.range(first, today)
        |> Enum.filter(fn day ->
          age = Date.diff(day, first)
          age == 0 or :rand.uniform() < if(loyal, do: 0.55, else: 0.45 * :math.exp(-age / 6))
        end)

      states =
        Map.new(spec.features, fn {key, _label, _events, p} -> {key, :rand.uniform() < p} end)

      {country, region, _} = place()

      %{
        app_id: app_id,
        id: Ecto.UUID.generate(),
        platform: platform,
        country: country,
        region: region,
        device: device(platform),
        first: first,
        days: active_days,
        states: states,
        versions: spec.versions,
        today: today
      }
    end
  end

  defp installation_row(install) do
    first_day = hd(install.days)
    last_day = List.last(install.days)

    %{
      id: Ash.UUID.generate(),
      app_id: install.app_id,
      installation_id: install.id,
      platform: install.platform,
      first_seen_at: at(first_day, 9),
      last_seen_at: at(last_day, 20),
      first_version: version_on(install, first_day),
      current_version: version_on(install, last_day),
      current_build: "",
      os_name: os_name(install.platform),
      os_version: os_version(install.platform),
      is_debug: false,
      feature_state: install.states,
      feature_state_at: at(last_day, 9)
    }
  end

  # ------------------------------------------------------------------------------------------------ activity

  defp activity(app_id, spec, installs, now) do
    installs
    |> Enum.flat_map(fn install ->
      Enum.flat_map(install.days, fn day ->
        for n <- 1..(1 + if(:rand.uniform() < 0.3, do: 1, else: 0)) do
          session(app_id, spec, install, day, n, now)
        end
      end)
    end)
    |> Enum.reject(&match?({_, []}, &1))
    |> Enum.unzip()
    |> then(fn {sessions, events} -> {sessions, List.flatten(events)} end)
  end

  # Events never lie in the future: on the current day only up to `now`.
  defp session(app_id, spec, install, day, n, now) do
    latest = if Date.compare(day, NaiveDateTime.to_date(now)) == :eq, do: max(now.hour - 1, 0), else: 22
    hour = min(5 + n * 4 + :rand.uniform(9), latest)
    start = at(day, hour)
    sid = session_id(install.platform, start)
    version = version_on(install, day)
    used = Enum.filter(spec.features, fn {key, _, _, _} -> install.states[key] end)

    names =
      ["app_started"] ++
        if(Date.diff(day, install.first) |> rem(7) == 0 and n == 1, do: ["feature_state"], else: []) ++
        for _ <- 1..(1 + :rand.uniform(3)), do: event_name(spec, used)

    events =
      names
      |> Enum.with_index()
      |> Enum.map(fn {name, i} ->
        event_at = NaiveDateTime.add(start, i * (30 + :rand.uniform(240)))

        %{
          app_id: app_id,
          platform: install.platform,
          event_name: name,
          event_at: event_at,
          day: day,
          received_at: event_at,
          session_id: sid,
          installation_id: install.id,
          is_debug: false,
          app_version: version,
          app_build: "",
          os_name: os_name(install.platform),
          os_version: os_version(install.platform),
          locale: "de",
          device_model: install.device,
          sdk_version: if(install.platform == "android", do: "aptabase-kotlin@0.1.0", else: "aptabase-swift@0.4.0"),
          props: demo_props(name, install),
          country_code: install.country,
          region_name: install.region,
          engine_name: "",
          engine_version: "",
          user_hash: demo_hash(install, day)
        }
      end)
      |> Enum.reject(&(NaiveDateTime.compare(&1.event_at, now) == :gt))

    session_row(app_id, install, sid, version, start, events)
  end

  defp session_row(_app_id, _install, _sid, _version, _start, []), do: {nil, []}

  defp session_row(app_id, install, sid, version, start, events) do
    last = List.last(events)

    session = %{
      id: Ash.UUID.generate(),
      app_id: app_id,
      session_id: sid,
      installation_id: install.id,
      platform: install.platform,
      app_version: version,
      os_name: os_name(install.platform),
      os_version: last.os_version,
      device_model: install.device,
      country_code: install.country,
      region_name: install.region,
      engine_name: "",
      user_hash: last.user_hash,
      is_debug: false,
      started_at: start,
      last_event_at: last.event_at,
      event_count: length(events)
    }

    {session, events}
  end

  defp demo_props("feature_state", install), do: Map.new(install.states, fn {k, v} -> {k, if(v, do: 1, else: 0)} end)
  defp demo_props("app_started", _install), do: %{"cold_start_ms" => 300 + :rand.uniform(900)}

  defp demo_props(name, _install) do
    if String.ends_with?(name, ["_completed", "_created", "_generated"]),
      do: %{"duration_s" => :rand.uniform(240)},
      else: %{}
  end

  defp event_name(spec, used) do
    feature_events = Enum.flat_map(used, fn {_, _, events, _} -> events end)
    pool = if feature_events != [] and :rand.uniform() < 0.7, do: feature_events, else: spec.events
    Enum.at(pool, :rand.uniform(length(pool)) - 1)
  end

  # Daily adoption history (the maintenance job only snapshots today): installations with a state not older than 30
  # days on that day.
  defp feature_history(app_id, spec, installs, today, ts) do
    for day <- Date.range(Date.add(today, -@days + 1), Date.add(today, -1)),
        reporting = Enum.filter(installs, &reporting_on?(&1, day)),
        {key, _label, _events, _p} <- spec.features do
      %{
        id: Ash.UUID.generate(),
        app_id: app_id,
        day: day,
        feature_key: key,
        app_version: "*",
        reporting: length(reporting),
        enabled: Enum.count(reporting, & &1.states[key]),
        updated_at: ts
      }
    end
  end

  defp reporting_on?(install, day),
    do: Enum.any?(install.days, &(Date.compare(&1, day) != :gt and Date.diff(day, &1) <= 30))

  # ------------------------------------------------------------------------------------------------ helpers

  # The newest release at or before the day; an installation updates within a few days of a release.
  defp version_on(install, day) do
    install.versions
    |> Enum.filter(fn {_version, days_ago} ->
      released = Date.add(install.today, -days_ago)
      lag = :erlang.phash2({install.id, days_ago}, 6)
      days_ago == 999 or Date.diff(day, released) >= lag
    end)
    |> List.last()
    |> elem(0)
  end

  defp weighted(entries) do
    r = :rand.uniform()

    Enum.reduce_while(entries, 0.0, fn {value, weight}, acc ->
      if r <= acc + weight, do: {:halt, value}, else: {:cont, acc + weight}
    end)
    |> case do
      value when is_binary(value) -> value
      _ -> entries |> List.last() |> elem(0)
    end
  end

  defp session_id("android", _start), do: Ecto.UUID.generate()

  defp session_id(_platform, start) do
    seconds = start |> DateTime.from_naive!("Etc/UTC") |> DateTime.to_unix()
    Integer.to_string(seconds * 100_000_000 + :rand.uniform(99_999_999))
  end

  defp os_name("ios"), do: "iOS"
  defp os_name("ipados"), do: "iPadOS"
  defp os_name("android"), do: "Android"
  defp os_name(_), do: ""

  defp os_version("android"), do: Enum.at(["15", "16", "16"], :rand.uniform(3) - 1)
  defp os_version(_), do: Enum.at(["26.0.1", "26.1", "26.1"], :rand.uniform(3) - 1)

  defp device("android"), do: Enum.at(["Pixel 9", "SM-S921B", "Pixel 8a"], :rand.uniform(3) - 1)
  defp device("ipados"), do: "iPad14,3"
  defp device(_), do: Enum.at(["iPhone17,3", "iPhone16,2", "iPhone15,4"], :rand.uniform(3) - 1)

  defp at(day, hour), do: NaiveDateTime.new!(day, Time.new!(hour, :rand.uniform(59), 0))

  defp place do
    r = :rand.uniform()

    Enum.reduce_while(@places, 0.0, fn {_, _, w} = p, acc ->
      if r <= acc + w, do: {:halt, p}, else: {:cont, acc + w}
    end)
    |> case do
      {_, _, _} = p -> p
      _ -> hd(@places)
    end
  end

  # Stand-in for the daily user hash (the demo has no IP addresses): stable per installation and day.
  defp demo_hash(install, day),
    do: :crypto.hash(:sha256, "#{install.id}|#{day}") |> binary_part(0, 16) |> Base.encode16(case: :lower)

  # About one error report per 25 sessions, attached to real demo sessions.
  defp error_reports(app_id, sessions, ts) do
    sessions
    |> Enum.filter(fn _ -> :rand.uniform() < 0.04 end)
    |> Enum.map(fn s ->
      {type, message, severity, kind} = Enum.at(@errors, :rand.uniform(length(@errors)) - 1)
      stack = "0 App 0x0000000100a4c1e0 #{type}.handle + 64\n1 App 0x0000000100a4b000 main + 120"
      at = NaiveDateTime.add(s.started_at, :rand.uniform(120))

      %{
        id: Ash.UUID.generate(),
        app_id: app_id,
        key_id: nil,
        occurred_at: at,
        received_at: at,
        day: NaiveDateTime.to_date(at),
        error_type: type,
        message: message,
        stack_trace: stack,
        fingerprint: MetriOwl.ProductAnalytics.ErrorReports.fingerprint(type, stack),
        severity: severity,
        kind: kind,
        platform: s.platform,
        os_name: s.os_name,
        os_version: s.os_version,
        app_version: s.app_version,
        app_build: "",
        sdk_version: if(s.platform == "android", do: "aptabase-kotlin@0.1.0", else: "aptabase-swift@0.4.0"),
        session_id: s.session_id,
        country_code: s.country_code,
        is_debug: false
      }
    end)
    |> Enum.reject(&(NaiveDateTime.compare(&1.occurred_at, ts) == :gt))
  end

  defp insert(_prefix, _table, []), do: :ok

  defp insert(prefix, table, rows),
    do: rows |> Enum.chunk_every(2000) |> Enum.each(&Repo.insert_all(table, &1, prefix: prefix))
end
