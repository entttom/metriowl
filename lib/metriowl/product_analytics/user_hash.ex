defmodule MetriOwl.ProductAnalytics.UserHash do
  @moduledoc """
  Daily user hash, the way Aptabase counts "daily users" without an identifier from the app: for every event,
  `HMAC-SHA256(salt of the app and UTC day, client IP | User-Agent)`, shortened to 16 bytes (hex).

  * The salt is random per app and day (`pa_daily_salts`), used for its day and the next (late events), and deleted
    by the first maintenance run two days after its day (`purge/1`); after that a hash can no longer be linked to an
    IP address. The same device gets a different hash every day, so distinct hashes
    are only meaningful within one day ("daily users"; over a period: the average of the days).
  * The IP address is used in memory only (IPv6 reduced to its /64 by `MetriOwl.Auth.ClientIP`) and never stored.
  * Native SDKs do not send a meaningful User-Agent; like Aptabase, one is built from the system properties (OS,
    engine, locale). The web SDK's browser User-Agent is used as sent.
  * Within one session the first hash is kept (`pa_sessions.user_hash`), so an IP change does not split a session.
  * Events older than the previous UTC day get no hash. Switched off per workspace with
    `pa_settings.user_hash_enabled` (the salts are then deleted at once, see `MetriOwl.ProductAnalytics.Config`).
  """

  alias MetriOwl.Repo

  @keep_days 2

  @doc "Days (UTC) whose salt may still be created or used, relative to `today`."
  def hashable?(day, today), do: Date.diff(today, day) < @keep_days and Date.diff(day, today) <= 1

  @doc """
  Salts of `app_id` for `days` (inside the tenant transaction), created on first use: `%{day => salt}`. Days outside
  `hashable?/2` are left out.
  """
  def salts(app_id, days, today) do
    days = days |> Enum.uniq() |> Enum.filter(&hashable?(&1, today)) |> Enum.sort(Date)

    if days == [] do
      %{}
    else
      # Read first; only missing days are inserted (DO NOTHING takes no row lock on existing salts, so concurrent
      # ingestion of the same app is not serialised), then the salts another request created meanwhile are read.
      existing = read_salts(app_id, days)
      missing = Enum.reject(days, &Map.has_key?(existing, &1))

      if missing == [] do
        existing
      else
        Repo.query!(
          """
          INSERT INTO pa_daily_salts (app_id, day, salt)
          SELECT $1, v.day, v.salt FROM unnest($2::date[], $3::bytea[]) AS v(day, salt)
          ON CONFLICT (app_id, day) DO NOTHING
          """,
          [app_id, missing, Enum.map(missing, fn _ -> :crypto.strong_rand_bytes(16) end)]
        )

        Map.merge(existing, read_salts(app_id, missing))
      end
    end
  end

  defp read_salts(app_id, days) do
    Repo.query!("SELECT day, salt FROM pa_daily_salts WHERE app_id = $1 AND day = ANY($2::date[])", [app_id, days])
    |> Map.get(:rows)
    |> Map.new(fn [day, salt] -> {day, salt} end)
  end

  @doc "The hash of one client for a salt (nil without IP address)."
  def hash(_salt, nil, _agent), do: nil
  def hash(nil, _ip, _agent), do: nil

  def hash(salt, ip, agent) when is_binary(salt) and is_binary(ip) do
    :crypto.mac(:hmac, :sha256, salt, ip <> "|" <> (agent || ""))
    |> binary_part(0, 16)
    |> Base.encode16(case: :lower)
  end

  @doc "User-Agent for the hash: the browser's for web events, else one built from the system properties."
  def agent(%{platform: "web"}, user_agent) when is_binary(user_agent), do: user_agent

  def agent(event, _user_agent),
    do: "#{event.os_name}/#{event.os_version} #{event.engine_name}/#{event.engine_version} #{event.locale}"

  @doc "Deletes salts older than two days (maintenance, in the tenant transaction). Returns the number deleted."
  def purge(today) do
    %{num_rows: n} =
      Repo.query!("DELETE FROM pa_daily_salts WHERE day <= $1::date", [Date.add(today, -@keep_days)])

    n
  end

  @doc "Deletes every salt (when an admin switches the hash off)."
  def purge_all do
    %{num_rows: n} = Repo.query!("DELETE FROM pa_daily_salts", [])
    n
  end
end
