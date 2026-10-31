defmodule ReviewRelay.AI.Processing do
  @moduledoc """
  AI steps of the processing pass (owner: AI; `processTenantWork` of `src/worker.ts` and the draft-explanation
  part of `src/lib/extension-automation.ts`).

  Every 60 s: review enrichment (8), automatic classification (10), draft backtranslations (5), draft explanation
  backfill (100). Every 10 min (`clocks[:style_learning]`): style learning (40). One failing step never stops the
  others. Steps that call OpenAI are skipped while OpenAI is not configured (the TS version tried and failed every
  minute and marked auto classifications as permanently failed).
  """

  require Logger

  alias ReviewRelay.AI.{Classification, DraftExplanations, Enrichment, OpenAI, StyleLearning}

  @empty %{completed: 0, failed: 0}

  @doc "Runs the AI steps for one tenant. Returns `{:ok, %{enrichment, classifications, backtranslations, draft_explanations, style_learning}}`."
  def run_tenant(tenant_id, clocks \\ %{}) do
    configured = OpenAI.configured?(tenant_id)

    enrichment =
      if configured,
        do: step("review enrichment", @empty, fn -> Enrichment.process_review_enrichment(tenant_id, 8) end),
        else: @empty

    classifications =
      if configured,
        do: step("auto classification", @empty, fn -> Classification.process_automatic(tenant_id, 10) end),
        else: @empty

    backtranslations =
      if configured,
        do: step("draft backtranslations", @empty, fn -> Enrichment.process_draft_backtranslations(tenant_id, 5) end),
        else: @empty

    explanations =
      step("draft explanations", %{created: 0, checked: 0}, fn -> DraftExplanations.backfill(tenant_id, 100) end)

    style =
      if clocks[:style_learning],
        do: step("style learning", %{processed: 0, suggestions: 0}, fn -> StyleLearning.process(tenant_id, 40) end),
        else: %{processed: 0, suggestions: 0}

    {:ok,
     %{
       enrichment: enrichment,
       classifications: classifications,
       backtranslations: backtranslations,
       draft_explanations: explanations,
       style_learning: style
     }}
  end

  defp step(name, fallback, fun) do
    fun.()
  rescue
    error ->
      Logger.error("[worker] #{name} failed: #{Exception.message(error)}")
      fallback
  end
end
