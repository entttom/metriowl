defmodule Revadra.Reviews do
  @moduledoc "Ash domain `Reviews`. Resources are listed here; code interfaces live in the resources."
  use Ash.Domain, otp_app: :revadra

  resources do
    resource Revadra.Reviews.App
    resource Revadra.Reviews.AppStoreConnection
    resource Revadra.Reviews.GooglePlayConnection
    resource Revadra.Reviews.InboxAction
    resource Revadra.Reviews.QualityGateResult
    resource Revadra.Reviews.ReleaseNote
    resource Revadra.Reviews.ResponseTemplate
    resource Revadra.Reviews.Review
    resource Revadra.Reviews.ReviewDelivery
    resource Revadra.Reviews.ReviewDetailRequest
    resource Revadra.Reviews.ReviewDraft
    resource Revadra.Reviews.ReviewExternalTicket
    resource Revadra.Reviews.ReviewLabelAssignment
    resource Revadra.Reviews.ReviewNote
    resource Revadra.Reviews.ReviewPublishAttempt
    resource Revadra.Reviews.ReviewRevision
    resource Revadra.Reviews.SavedReviewView
  end
end
