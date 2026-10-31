defmodule ReviewRelay.Intelligence do
  @moduledoc "Ash domain `Intelligence`. Resources are listed here; code interfaces live in the resources."
  use Ash.Domain, otp_app: :reviewrelay

  resources do
    resource ReviewRelay.Intelligence.AbuseSignal
    resource ReviewRelay.Intelligence.AppMetadataExpectation
    resource ReviewRelay.Intelligence.CompetitorApp
    resource ReviewRelay.Intelligence.CompetitorReview
    resource ReviewRelay.Intelligence.EvidencePack
    resource ReviewRelay.Intelligence.FeatureRequest
    resource ReviewRelay.Intelligence.FeatureRequestReview
    resource ReviewRelay.Intelligence.FeatureRoadmapLink
    resource ReviewRelay.Intelligence.FeedbackItem
    resource ReviewRelay.Intelligence.FeedbackLink
    resource ReviewRelay.Intelligence.FeedbackSource
    resource ReviewRelay.Intelligence.FollowupCampaign
    resource ReviewRelay.Intelligence.FollowupCampaignReview
    resource ReviewRelay.Intelligence.Incident
    resource ReviewRelay.Intelligence.IncidentReview
    resource ReviewRelay.Intelligence.KnownIssue
    resource ReviewRelay.Intelligence.KnownIssueAppLink
    resource ReviewRelay.Intelligence.KnownIssueReview
    resource ReviewRelay.Intelligence.OutageMode
    resource ReviewRelay.Intelligence.PolicyGuardrail
    resource ReviewRelay.Intelligence.ProductDecision
    resource ReviewRelay.Intelligence.ReleaseWatchlist
    resource ReviewRelay.Intelligence.ReviewTriageState
    resource ReviewRelay.Intelligence.TriageRule
    resource ReviewRelay.Intelligence.TriageRuleApplication
  end
end
