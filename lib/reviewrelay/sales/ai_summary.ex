defmodule ReviewRelay.Sales.AISummary do
  @moduledoc """
  On-request, evidence-bound AI explanation of an insight or report. **Owner: intelligence agent (3). Consumer: UI
  agent ("Erklären"/"Explain" button), nothing calls it automatically.** Stub: not available yet.

  ## Contract for the implementation

  * `explain/2` loads the target with the actor's rights (so a non-financial actor can neither request nor receive an
    explanation containing money) and builds the prompt **only** from the stored `evidence`, `caveats`, the figures and
    release/review facts of that record – no free text from users, nothing the actor could not see.
  * Calls `ReviewRelay.AI.OpenAI.respond(tenant_id, "sales_insight", params, user_id:, app_id:)` after
    `OpenAI.configured?/1`; demo mode goes through `DemoResponder` (add a `"sales_insight"` clause there). Text sent to
    the model passes `AI.Privacy.redact_text/2`.
  * The prompt forbids causal claims ("coincides with", "in the same period"), requires mentioning low confidence and
    caveats, forbids invented numbers/competitors/revenue forecasts and asks for a short answer in the user's locale.
  * The answer is stored in `ai_summary`/`ai_model` of the record (first-write wins unless `force: true` in `opts`),
    returned as plain text and audited (`sales.ai_summary_created`); failures return `UserError` – never raw upstream
    text.
  """

  alias ReviewRelay.Actor
  alias ReviewRelay.Sales.{Insights, Reports, Stub}
  alias ReviewRelay.UserError

  @type target :: Insights.insight() | Reports.report() | {:insight, String.t()} | {:report, String.t()}

  @doc ~S(Explains an insight or report in plain language. Options: `locale: "de" | "en"`, `force: boolean`.)
  @spec explain(Actor.t(), target(), keyword()) :: {:ok, String.t()} | {:error, UserError.t()}
  def explain(_actor, _target, _opts \\ []), do: Stub.not_available()
end
