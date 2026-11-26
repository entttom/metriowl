defmodule ReviewRelay.Sales.Goals do
  @moduledoc """
  The team's monthly earnings goal (`ReviewRelay.Sales.SalesGoal`) and the forecast to the end of the month
  (`docs/SALES_DASHBOARDS_CONCEPT.md`, section 8).

  * One goal for the team in total (`app_id` `nil`) and optionally one per app. A goal is set for a month and stays
    valid for every later month until it is changed; past months keep the goal they had. Removing a goal stores an
    empty amount from that month on.
  * Goals are amounts in the team's target currency (`ReviewRelay.Sales.Preferences.team_currency/1`) at the time
    they are set. Progress is always measured against the **converted** earnings (whatever the money mode of a view).
  * Only admins set goals (`sales.goal_updated`); only financial actors read them.

  ## Forecast

  `forecast/3` is pure: the earnings of each remaining day of the month are the average earnings of the same weekday
  over the last 28 days. With fewer than 14 days of history there is no forecast (`nil`).
  """

  require Ash.Query

  alias ReviewRelay.{Actor, Audit, Tenancy, UserError}
  alias ReviewRelay.Sales.{Access, Preferences, SalesGoal}

  @window_days 28
  @min_days 14

  @doc "Days of history the forecast looks at, and the minimum it needs."
  def window_days, do: @window_days
  def min_days, do: @min_days

  @doc """
  The goals valid in `month` (`YYYY-MM`): `%{total: goal | nil, apps: %{app_id => goal}}` where a goal is
  `%{amount: Decimal, currency, since: "YYYY-MM"}`. Empty for non-financial actors.
  """
  @spec for_month(Actor.t(), String.t()) :: %{total: map() | nil, apps: %{String.t() => map()}}
  def for_month(%Actor{} = actor, month) when is_binary(month) do
    if Access.financial?(actor) and is_binary(actor.tenant_id) do
      SalesGoal
      |> Ash.Query.filter(month <= ^month)
      |> Ash.read!(Tenancy.opts(actor))
      |> Enum.group_by(& &1.app_id)
      |> Enum.reduce(%{total: nil, apps: %{}}, fn {app_id, rows}, acc ->
        latest = Enum.max_by(rows, & &1.month)

        goal =
          if latest.amount && Decimal.gt?(latest.amount, 0),
            do: %{amount: latest.amount, currency: latest.currency, since: latest.month}

        cond do
          is_nil(goal) -> acc
          is_nil(app_id) -> %{acc | total: goal}
          true -> %{acc | apps: Map.put(acc.apps, app_id, goal)}
        end
      end)
    else
      %{total: nil, apps: %{}}
    end
  end

  @doc """
  Sets the goal of `app_id` (`nil` = the team total) from `month` on. `amount` is a number or text (`"1500"`,
  `"1.500,50"`); blank removes the goal from that month on.
  """
  @spec set(Actor.t(), String.t() | nil, String.t(), term()) :: {:ok, Decimal.t() | nil} | {:error, UserError.t()}
  def set(%Actor{} = actor, app_id, month, amount) do
    with true <- Actor.admin?(actor) || {:error, forbidden()},
         true <- valid_month?(month) || {:error, UserError.new("Ungültiger Monat.", "Invalid month.")},
         {:ok, value} <- parse_amount(amount),
         :ok <- app_allowed(actor, app_id) do
      currency = Preferences.team_currency(actor) || Preferences.fallback()
      existing = SalesGoal |> filter_app(app_id) |> Ash.Query.filter(month == ^month) |> Ash.read!(Tenancy.opts(actor))

      result =
        case existing do
          [row | _] ->
            row
            |> Ash.Changeset.for_update(:update, %{amount: value, currency: currency})
            |> Ash.update(Tenancy.opts(actor))

          [] ->
            SalesGoal
            |> Ash.Changeset.for_create(:create, %{app_id: app_id, month: month, amount: value, currency: currency})
            |> Ash.create(Tenancy.opts(actor))
        end

      case result do
        {:ok, _row} ->
          Audit.log(actor.tenant_id, "sales.goal_updated",
            entity_type: "sales_goal",
            entity_id: app_id || "team",
            actor: actor,
            detail: %{month: month, amount: value && Decimal.to_string(value, :normal), currency: currency}
          )

          {:ok, value}

        {:error, %Ash.Error.Forbidden{}} ->
          {:error, forbidden()}

        {:error, _} ->
          {:error, UserError.new("Das Ziel konnte nicht gespeichert werden.", "The goal could not be saved.")}
      end
    end
  end

  defp filter_app(query, nil), do: Ash.Query.filter(query, is_nil(app_id))
  defp filter_app(query, app_id), do: Ash.Query.filter(query, app_id == ^app_id)

  defp app_allowed(_actor, nil), do: :ok

  defp app_allowed(actor, app_id) when is_binary(app_id) do
    if Actor.can_access_app?(actor, app_id), do: :ok, else: {:error, forbidden()}
  end

  @doc """
  Parses a goal amount: `nil`/blank → `{:ok, nil}`; numbers with `.` or `,` as decimal separator and optional
  thousands separators. Negative or absurd values are refused.

      iex> ReviewRelay.Sales.Goals.parse_amount("1.500,50")
      {:ok, Decimal.new("1500.50")}
      iex> ReviewRelay.Sales.Goals.parse_amount("2000")
      {:ok, Decimal.new("2000")}
      iex> ReviewRelay.Sales.Goals.parse_amount("")
      {:ok, nil}
  """
  @spec parse_amount(term()) :: {:ok, Decimal.t() | nil} | {:error, UserError.t()}
  def parse_amount(value) when value in [nil, ""], do: {:ok, nil}
  def parse_amount(%Decimal{} = value), do: check_amount(value)
  def parse_amount(value) when is_integer(value), do: check_amount(Decimal.new(value))

  def parse_amount(value) when is_binary(value) do
    text = value |> String.trim() |> String.replace(~r/[\s €$£¥]/u, "")

    normalized =
      cond do
        text == "" ->
          ""

        Regex.match?(~r/^\d{1,3}(\.\d{3})+(,\d+)?$/, text) ->
          text |> String.replace(".", "") |> String.replace(",", ".")

        Regex.match?(~r/^\d{1,3}(,\d{3})+(\.\d+)?$/, text) ->
          String.replace(text, ",", "")

        true ->
          String.replace(text, ",", ".")
      end

    case normalized do
      "" ->
        {:ok, nil}

      text ->
        case Decimal.parse(text) do
          {decimal, ""} -> check_amount(decimal)
          _ -> invalid_amount()
        end
    end
  end

  def parse_amount(_), do: invalid_amount()

  defp check_amount(decimal) do
    cond do
      Decimal.eq?(decimal, 0) -> {:ok, nil}
      Decimal.lt?(decimal, 0) or Decimal.gt?(decimal, 1_000_000_000) -> invalid_amount()
      true -> {:ok, Decimal.round(decimal, 2)}
    end
  end

  defp invalid_amount,
    do: {:error, UserError.new("Bitte einen gültigen Betrag eingeben.", "Please enter a valid amount.")}

  defp valid_month?(month), do: is_binary(month) and Regex.match?(~r/^\d{4}-(0[1-9]|1[0-2])$/, month)

  @doc """
  Forecast of the month's total: `achieved` plus, for every day after `last_day` up to the end of its month, the
  average of the same weekday in `daily` (`%{Date => number}`) over the 28 days up to `last_day`. `history_from` is
  the first day with any data. `nil` with fewer than 14 days of history.

      iex> daily = Map.new(0..27, &{Date.add(~D[2026-11-25], -&1), 10.0})
      iex> ReviewRelay.Sales.Goals.forecast(250.0, daily, last_day: ~D[2026-11-25], history_from: ~D[2026-01-01])
      300.0
  """
  @spec forecast(number(), %{Date.t() => number()}, keyword()) :: float() | nil
  def forecast(achieved, daily, opts) do
    last_day = Keyword.fetch!(opts, :last_day)
    history_from = Keyword.get(opts, :history_from)
    window_from = Enum.max([Date.add(last_day, -(@window_days - 1)), history_from || last_day], Date)
    days = Date.diff(last_day, window_from) + 1

    if is_nil(history_from) or days < @min_days do
      nil
    else
      window = Date.range(window_from, last_day)
      counts = Enum.frequencies_by(window, &Date.day_of_week/1)

      sums =
        Enum.reduce(window, %{}, fn day, acc ->
          Map.update(acc, Date.day_of_week(day), Map.get(daily, day, 0) * 1.0, &(&1 + Map.get(daily, day, 0)))
        end)

      avg = fn wd -> Map.get(sums, wd, 0.0) / max(Map.get(counts, wd, 1), 1) end
      month_end = Date.end_of_month(last_day)

      rest =
        if Date.compare(last_day, month_end) == :lt,
          do: Date.add(last_day, 1) |> Date.range(month_end) |> Enum.map(&avg.(Date.day_of_week(&1))) |> Enum.sum(),
          else: 0.0

      Float.round(achieved * 1.0 + rest, 2)
    end
  end

  defp forbidden, do: UserError.new("Für diese Aktion fehlt die Berechtigung.", "You are not allowed to do this.")
end
