defmodule Revadra.Insights do
  @moduledoc "Ash domain `Insights`. Resources are listed here; code interfaces live in the resources."
  use Ash.Domain, otp_app: :revadra

  resources do
    resource Revadra.Insights.AppHealthScore
    resource Revadra.Insights.BoardPack
    resource Revadra.Insights.CrossAppSignal
    resource Revadra.Insights.DraftIntelligence
    resource Revadra.Insights.DraftQualityScore
    resource Revadra.Insights.ExecutiveBrief
    resource Revadra.Insights.FeatureAdoptionSnapshot
    resource Revadra.Insights.IncidentIntelligence
    resource Revadra.Insights.InsightReport
    resource Revadra.Insights.InvestigationBrief
    resource Revadra.Insights.KnowledgeEdge
    resource Revadra.Insights.KnowledgeFact
    resource Revadra.Insights.KnowledgeNode
    resource Revadra.Insights.PhraseTrend
    resource Revadra.Insights.ReleaseEvidence
    resource Revadra.Insights.ReleaseRiskScore
    resource Revadra.Insights.ResponseAudit
    resource Revadra.Insights.ReviewInsight
    resource Revadra.Insights.ReviewV7Insight
    resource Revadra.Insights.SimulationRun
  end
end
