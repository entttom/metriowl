defmodule MetriOwl.Intelligence do
  @moduledoc "Ash domain `Intelligence`. Resources are listed here; code interfaces live in the resources."
  use Ash.Domain, otp_app: :metriowl

  resources do
    resource MetriOwl.Intelligence.AbuseSignal
    resource MetriOwl.Intelligence.AppMetadataExpectation
    resource MetriOwl.Intelligence.CompetitorApp
    resource MetriOwl.Intelligence.CompetitorReview
    resource MetriOwl.Intelligence.EvidencePack
    resource MetriOwl.Intelligence.FeatureRequest
    resource MetriOwl.Intelligence.FeatureRequestReview
    resource MetriOwl.Intelligence.FeatureRoadmapLink
    resource MetriOwl.Intelligence.FeedbackItem
    resource MetriOwl.Intelligence.FeedbackLink
    resource MetriOwl.Intelligence.FeedbackSource
    resource MetriOwl.Intelligence.FollowupCampaign
    resource MetriOwl.Intelligence.FollowupCampaignReview
    resource MetriOwl.Intelligence.Incident
    resource MetriOwl.Intelligence.IncidentReview
    resource MetriOwl.Intelligence.KnownIssue
    resource MetriOwl.Intelligence.KnownIssueAppLink
    resource MetriOwl.Intelligence.KnownIssueReview
    resource MetriOwl.Intelligence.OutageMode
    resource MetriOwl.Intelligence.PolicyGuardrail
    resource MetriOwl.Intelligence.ProductDecision
    resource MetriOwl.Intelligence.ReleaseWatchlist
    resource MetriOwl.Intelligence.ReviewTriageState
    resource MetriOwl.Intelligence.TriageRule
    resource MetriOwl.Intelligence.TriageRuleApplication
  end
end
