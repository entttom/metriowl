defmodule Revadra.Public do
  @moduledoc "Ash domain `Public`. Resources are listed here; code interfaces live in the resources."
  use Ash.Domain, otp_app: :revadra

  resources do
    resource Revadra.Public.EvidenceShareLink
    resource Revadra.Public.PublicRateLimit
    resource Revadra.Public.ReviewTelemetryCorrelation
    resource Revadra.Public.SupportHandoff
    resource Revadra.Public.SupportHandoffSubmission
    resource Revadra.Public.TelemetryIntegration
    resource Revadra.Public.TelemetrySignal
  end
end
