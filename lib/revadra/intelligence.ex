defmodule Revadra.Intelligence do
  @moduledoc "Ash domain `Intelligence`. Resources are listed here; code interfaces live in the resources."
  use Ash.Domain, otp_app: :revadra

  resources do
    resource Revadra.Intelligence.AbuseSignal
    resource Revadra.Intelligence.AppMetadataExpectation
    resource Revadra.Intelligence.CompetitorApp
    resource Revadra.Intelligence.CompetitorReview
    resource Revadra.Intelligence.EvidencePack
    resource Revadra.Intelligence.FeatureRequest
    resource Revadra.Intelligence.FeatureRequestReview
    resource Revadra.Intelligence.FeatureRoadmapLink
    resource Revadra.Intelligence.FeedbackItem
    resource Revadra.Intelligence.FeedbackLink
    resource Revadra.Intelligence.FeedbackSource
    resource Revadra.Intelligence.FollowupCampaign
    resource Revadra.Intelligence.FollowupCampaignReview
    resource Revadra.Intelligence.Incident
    resource Revadra.Intelligence.IncidentReview
    resource Revadra.Intelligence.KnownIssue
    resource Revadra.Intelligence.KnownIssueAppLink
    resource Revadra.Intelligence.KnownIssueReview
    resource Revadra.Intelligence.OutageMode
    resource Revadra.Intelligence.PolicyGuardrail
    resource Revadra.Intelligence.ProductDecision
    resource Revadra.Intelligence.ReleaseWatchlist
    resource Revadra.Intelligence.ReviewTriageState
    resource Revadra.Intelligence.TriageRule
    resource Revadra.Intelligence.TriageRuleApplication
  end
end
