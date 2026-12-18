defmodule MetriOwl.Reviews do
  @moduledoc "Ash domain `Reviews`. Resources are listed here; code interfaces live in the resources."
  use Ash.Domain, otp_app: :metriowl

  resources do
    resource MetriOwl.Reviews.App
    resource MetriOwl.Reviews.AppRepository
    resource MetriOwl.Reviews.AppStoreConnection
    resource MetriOwl.Reviews.GooglePlayConnection
    resource MetriOwl.Reviews.InboxAction
    resource MetriOwl.Reviews.QualityGateResult
    resource MetriOwl.Reviews.ReleaseNote
    resource MetriOwl.Reviews.ResponseTemplate
    resource MetriOwl.Reviews.Review
    resource MetriOwl.Reviews.ReviewDelivery
    resource MetriOwl.Reviews.ReviewDetailRequest
    resource MetriOwl.Reviews.ReviewDraft
    resource MetriOwl.Reviews.ReviewExternalTicket
    resource MetriOwl.Reviews.ReviewLabelAssignment
    resource MetriOwl.Reviews.ReviewNote
    resource MetriOwl.Reviews.ReviewPublishAttempt
    resource MetriOwl.Reviews.ReviewRevision
    resource MetriOwl.Reviews.SavedReviewView
  end
end
