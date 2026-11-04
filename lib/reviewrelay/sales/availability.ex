defmodule ReviewRelay.Sales.Availability do
  @moduledoc """
  The *availability* of data behind a result: tells the UI whether to show numbers, an empty state, a stale banner or
  a "connect a source" hint. Owner of the type: intelligence agent (it fills it); everybody else only reads it.

  Every result of `Sales.Metrics`, `Sales.Combined`, `Sales.ReleaseImpact` and `ASO.Conversion` carries one `t:t/0`. Missing data
  is **never** rendered as `0`: when `status` is not `:ok` the UI shows "—" or the note.

  ## Fields

  * `status`
    * `:ok` – the period is fully covered by imported report days
    * `:partial` – some days of the period are missing (`missing_days`) or only some measures exist
      (e.g. sales reports but no analytics reports)
    * `:stale` – the data ends more than 2 report days before "yesterday PT" (`data_through` shows where)
    * `:empty` – a source exists and is current, but the period has no rows (e.g. an app without sales)
    * `:no_source` – no (accessible, enabled) source: nothing was ever imported
  * `last_success_at` – `DateTime` (UTC) of the newest successful sync over all relevant sources, or `nil`
  * `data_through` – last Apple report day (PT, a `Date`) that is covered contiguously, or `nil`
  * `missing_days` – days inside the requested range without data (capped at 62 entries; `nil`-free, ascending)
  * `note` – `nil` or `%{de:, en:}`: a user-facing explanation (e.g. "Analytics reports not requested yet")
  * `source_count` – number of sources the result is based on
  * `stores` – only when more than one store is in scope: the same structure per store (`"apple"`, `"google_play"`),
    so the UI can say which store lags behind. The combined `status` is that of the stores that have data (`:partial`
    when they differ), `data_through` the oldest of their last days and `missing_days` the union of their gaps.
  * `measures` – which measures the period has data for; keys `:sales`, `:analytics` (Apple Analytics reports),
    `:installs` (Google Play install statistics), `:subscriptions`, `:finance` with a boolean each (finance is always `false` for actors without financial access, so it does not leak)
  """

  @type status :: :ok | :empty | :stale | :partial | :no_source
  @type text :: %{de: String.t(), en: String.t()}
  @type t :: %{
          optional(:stores) => %{String.t() => t()},
          status: status(),
          last_success_at: DateTime.t() | nil,
          data_through: Date.t() | nil,
          missing_days: [Date.t()],
          note: text() | nil,
          source_count: non_neg_integer(),
          measures: %{
            sales: boolean(),
            analytics: boolean(),
            installs: boolean(),
            subscriptions: boolean(),
            finance: boolean()
          }
        }

  @statuses [:ok, :empty, :stale, :partial, :no_source]

  @doc "All status values."
  @spec statuses() :: [status()]
  def statuses, do: @statuses

  @doc "Availability for a workspace without any sales source."
  @spec no_source() :: t()
  def no_source do
    %{
      status: :no_source,
      last_success_at: nil,
      data_through: nil,
      missing_days: [],
      note: %{
        de: "Es ist noch keine Verkaufsdatenquelle verbunden.",
        en: "No sales data source is connected yet."
      },
      source_count: 0,
      measures: %{sales: false, analytics: false, installs: false, subscriptions: false, finance: false}
    }
  end

  @doc "True when numbers may be shown (`:ok`, `:partial`, `:stale`): they are real but possibly incomplete."
  @spec has_data?(t() | nil) :: boolean()
  def has_data?(%{status: status}), do: status in [:ok, :partial, :stale]
  def has_data?(_), do: false
end
