defmodule ReviewRelay.Insights do
  @moduledoc "Ash domain `Insights`. Resources are listed here; code interfaces live in the resources."
  use Ash.Domain, otp_app: :reviewrelay

  resources do
    resource ReviewRelay.Insights.AppHealthScore
    resource ReviewRelay.Insights.BoardPack
    resource ReviewRelay.Insights.CrossAppSignal
    resource ReviewRelay.Insights.DraftIntelligence
    resource ReviewRelay.Insights.DraftQualityScore
    resource ReviewRelay.Insights.ExecutiveBrief
    resource ReviewRelay.Insights.FeatureAdoptionSnapshot
    resource ReviewRelay.Insights.IncidentIntelligence
    resource ReviewRelay.Insights.InsightReport
    resource ReviewRelay.Insights.InvestigationBrief
    resource ReviewRelay.Insights.KnowledgeEdge
    resource ReviewRelay.Insights.KnowledgeFact
    resource ReviewRelay.Insights.KnowledgeNode
    resource ReviewRelay.Insights.PhraseTrend
    resource ReviewRelay.Insights.ReleaseEvidence
    resource ReviewRelay.Insights.ReleaseRiskScore
    resource ReviewRelay.Insights.ResponseAudit
    resource ReviewRelay.Insights.ReviewInsight
    resource ReviewRelay.Insights.ReviewV7Insight
    resource ReviewRelay.Insights.SimulationRun
  end
end
