defmodule ReviewRelay.Reviews do
  @moduledoc "Ash domain `Reviews`. Resources are listed here; code interfaces live in the resources."
  use Ash.Domain, otp_app: :reviewrelay

  resources do
    resource ReviewRelay.Reviews.App
    resource ReviewRelay.Reviews.AppStoreConnection
    resource ReviewRelay.Reviews.GooglePlayConnection
    resource ReviewRelay.Reviews.InboxAction
    resource ReviewRelay.Reviews.QualityGateResult
    resource ReviewRelay.Reviews.ReleaseNote
    resource ReviewRelay.Reviews.ResponseTemplate
    resource ReviewRelay.Reviews.Review
    resource ReviewRelay.Reviews.ReviewDelivery
    resource ReviewRelay.Reviews.ReviewDetailRequest
    resource ReviewRelay.Reviews.ReviewDraft
    resource ReviewRelay.Reviews.ReviewExternalTicket
    resource ReviewRelay.Reviews.ReviewLabelAssignment
    resource ReviewRelay.Reviews.ReviewNote
    resource ReviewRelay.Reviews.ReviewPublishAttempt
    resource ReviewRelay.Reviews.ReviewRevision
    resource ReviewRelay.Reviews.SavedReviewView
  end
end
