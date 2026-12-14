defmodule MetriOwl.Notifications.LocalTime do
  @moduledoc """
  Local date/time parts in an IANA time zone (quiet hours, digest hour). The project has no Elixir time-zone
  database, so the conversion uses PostgreSQL's built-in IANA database (`AT TIME ZONE`). Valid zone names are read
  once from `pg_timezone_names` and cached; an unknown zone falls back to Europe/Vienna like the Node.js version.
  """

  @fallback "Europe/Vienna"
  @cache_key {__MODULE__, :zones}

  @doc "True for a time-zone name PostgreSQL (IANA) knows."
  def valid_zone?(zone) when is_binary(zone) and zone != "", do: MapSet.member?(zones(), zone)
  def valid_zone?(_), do: false

  @doc "`%{date_key: \"YYYY-MM-DD\", hour: 0..23, minute: 0..59}` of `datetime` in `zone`."
  def parts(zone, datetime \\ DateTime.utc_now()) do
    zone = if valid_zone?(zone), do: zone, else: @fallback

    %{rows: [[text]]} =
      MetriOwl.Repo.query!("SELECT to_char(($1::timestamptz) AT TIME ZONE $2, 'YYYY-MM-DD HH24 MI')", [
        datetime,
        zone
      ])

    [date_key, hour, minute] = String.split(text, " ")
    %{date_key: date_key, hour: String.to_integer(hour), minute: String.to_integer(minute)}
  end

  @doc "The next midnight after `datetime` in `zone` (start of the following local day) as a UTC `DateTime`."
  def day_end(zone, datetime \\ DateTime.utc_now()) do
    zone = if valid_zone?(zone), do: zone, else: @fallback

    %{rows: [[value]]} =
      MetriOwl.Repo.query!(
        "SELECT (date_trunc('day', ($1::timestamptz) AT TIME ZONE $2) + interval '1 day') AT TIME ZONE $2",
        [datetime, zone]
      )

    to_utc(value)
  end

  defp to_utc(%DateTime{} = value), do: DateTime.shift_zone!(value, "Etc/UTC")
  defp to_utc(%NaiveDateTime{} = value), do: DateTime.from_naive!(value, "Etc/UTC")

  defp zones do
    case :persistent_term.get(@cache_key, nil) do
      nil ->
        %{rows: rows} = MetriOwl.Repo.query!("SELECT name FROM pg_timezone_names")
        zones = MapSet.new(rows, fn [name] -> name end)
        :persistent_term.put(@cache_key, zones)
        zones

      zones ->
        zones
    end
  end
end
