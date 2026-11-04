defmodule ReviewRelay.ASO.Analyses do
  @moduledoc """
  Runs `ASO.Rules.analyze/2` over the stored listings and keeps the results (`AsoAnalysis`). **Owner: ASO agent (4).
  Consumers: UI agent (tab "Analyse"), `ASO.Localization`.** Stub: nothing is analysed.

  * `run/3` analyses every listing of the app (one analysis per store and locale) plus an overall one
    (`locale: nil`, per store: completeness across locales). Results are stored per `listing_hash`, so an unchanged
    listing is not analysed twice (`force: true` re-runs). Needs app access; audited as `aso.analysis_run`. Returns
    `{:ok, analyses}` (possibly `[]` when the app has no listing yet – the UI then offers sync/manual entry).
  * `latest/2` – the newest analysis per `(store, locale)`, no recomputation.
  * An analysis is **advice**: findings are rule hits (see `ASO.Rules`), the score is the sum of rule penalties.
    No search volumes, no rankings.
  """

  alias ReviewRelay.Actor
  alias ReviewRelay.ASO.Rules

  @type analysis :: %{
          id: String.t(),
          app_id: String.t(),
          store: String.t(),
          locale: String.t() | nil,
          listing_hash: String.t() | nil,
          score: 0..100 | nil,
          findings: [Rules.finding()],
          stats: map(),
          created_at: DateTime.t()
        }

  @type opts :: [store: String.t(), locale: String.t(), force: boolean()]

  @doc "Runs and stores the analyses. Stub: `{:ok, []}`."
  @spec run(Actor.t(), String.t(), opts()) :: {:ok, [analysis()]}
  def run(_actor, _app_id, _opts \\ []), do: {:ok, []}

  @doc "Newest stored analysis per store and locale. Stub: `[]`."
  @spec latest(Actor.t(), String.t()) :: [analysis()]
  def latest(_actor, _app_id), do: []
end
