defmodule MetriOwl.Insights do
  @moduledoc "Ash domain `Insights`. Resources are listed here; code interfaces live in the resources."
  use Ash.Domain, otp_app: :metriowl

  resources do
    resource MetriOwl.Insights.AppHealthScore
    resource MetriOwl.Insights.BoardPack
    resource MetriOwl.Insights.CrossAppSignal
    resource MetriOwl.Insights.DraftIntelligence
    resource MetriOwl.Insights.DraftQualityScore
    resource MetriOwl.Insights.ExecutiveBrief
    resource MetriOwl.Insights.FeatureAdoptionSnapshot
    resource MetriOwl.Insights.IncidentIntelligence
    resource MetriOwl.Insights.InsightReport
    resource MetriOwl.Insights.InvestigationBrief
    resource MetriOwl.Insights.KnowledgeEdge
    resource MetriOwl.Insights.KnowledgeFact
    resource MetriOwl.Insights.KnowledgeNode
    resource MetriOwl.Insights.PhraseTrend
    resource MetriOwl.Insights.ReleaseEvidence
    resource MetriOwl.Insights.ReleaseRiskScore
    resource MetriOwl.Insights.ResponseAudit
    resource MetriOwl.Insights.ReviewInsight
    resource MetriOwl.Insights.ReviewV7Insight
    resource MetriOwl.Insights.SimulationRun
  end
end
