defmodule ReviewRelay.Sales.Reports do
  @moduledoc """
  Periodic performance reports (`SalesReport`: weekly and monthly, per app and workspace-wide). **Owner:
  intelligence agent (3). Consumers: UI agent (`/sales/reports`), `Sales.ReportDelivery` (announces new reports),
  `Sales.AISummary`.** Stub: nothing is generated, reads are empty.

  ## Generation (`generate_due/2`)

  Called by the worker after each sync. Weekly report: for the last complete Monday-Sunday (Pacific report days),
  generated on Mondays once data through Sunday is imported; monthly: for the last calendar month, from the 5th on.
  Missing source data → no report (never an empty or invented one); re-runs are idempotent (unique
  `[:kind, :period_start, :app_id]`) and may refresh a report only until it was delivered. The body is built from
  `Metrics`/`Combined`/`Insights` with the system actor, then split by protection level:

  * `body` (visible to everyone with access to the app): `t:body/0` – downloads, engagement, reviews, insights.
  * `finance` (**financial actors only**, a field policy on the resource): `t:finance/0`; `nil` for others.

  `summary_text` is rule-generated and evidence-bound; `recommendations` are rule-based, each with a stable `code`.
  `ai_summary` is only filled on request (`Sales.AISummary.explain/2`).

  Shapes: see the types below (`t:report/0`).
  """

  alias ReviewRelay.Actor
  alias ReviewRelay.Sales.{Availability, Kpis, Money, Stub}
  alias ReviewRelay.UserError

  @type kind :: String.t()

  @typedoc "Non-financial KPI map: `Kpis.t/0` without the money keys."
  @type body_kpis :: %{required(Kpis.count_key()) => non_neg_integer() | nil}

  @type review_stats :: %{count: non_neg_integer() | nil, avg_rating: float() | nil, negative: non_neg_integer() | nil}

  @type body :: %{
          kpis: body_kpis(),
          previous: body_kpis() | nil,
          delta: Kpis.delta() | nil,
          top_countries: [%{country: String.t(), downloads: non_neg_integer() | nil, share_of_downloads: float() | nil}],
          reviews: %{current: review_stats(), previous: review_stats() | nil},
          insights: [
            %{id: String.t(), kind: String.t(), severity: String.t(), confidence: String.t(), app_id: String.t() | nil}
          ],
          availability: Availability.t()
        }

  @type finance :: %{
          proceeds: Money.t() | nil,
          revenue: Money.t() | nil,
          refund_proceeds: Money.t() | nil,
          previous: %{proceeds: Money.t() | nil, revenue: Money.t() | nil, refund_proceeds: Money.t() | nil} | nil,
          delta: %{proceeds: %{String.t() => Kpis.change()} | nil}
        }

  @type recommendation :: %{code: String.t(), de: String.t(), en: String.t(), evidence: map()}

  @type report :: %{
          id: String.t(),
          kind: kind(),
          app_id: String.t() | nil,
          app_name: String.t() | nil,
          period_start: Date.t(),
          period_end: Date.t(),
          body: body(),
          finance: finance() | nil,
          summary_text: String.t() | nil,
          recommendations: [recommendation()],
          ai_summary: String.t() | nil,
          ai_model: String.t() | nil,
          delivered_at: DateTime.t() | nil,
          created_at: DateTime.t()
        }

  @typedoc "`kind`, `app_id`, `limit` (default 25, max 100), `offset`."
  @type opts :: [kind: kind(), app_id: String.t(), limit: pos_integer(), offset: non_neg_integer()]

  @doc "Generates the reports that are due at `now` (UTC `DateTime`). Idempotent. Stub: `:ok`."
  @spec generate_due(String.t(), DateTime.t()) :: :ok
  def generate_due(_tenant_id, _now), do: :ok

  @doc "Reports visible to the actor, newest period first; `finance` is always `nil` in the list (use `get/2`). Stub: `[]`."
  @spec list(Actor.t(), opts()) :: [report()]
  def list(_actor, _opts \\ []), do: []

  @doc "One report; `finance` is `nil` unless the actor is financial. `{:error, UserError}` when unknown or inaccessible."
  @spec get(Actor.t(), String.t()) :: {:ok, report()} | {:error, UserError.t()}
  def get(_actor, _id), do: Stub.not_found()
end
