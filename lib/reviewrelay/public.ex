defmodule ReviewRelay.Public do
  @moduledoc "Ash domain `Public`. Resources are listed here; code interfaces live in the resources."
  use Ash.Domain, otp_app: :reviewrelay

  resources do
    resource ReviewRelay.Public.EvidenceShareLink
    resource ReviewRelay.Public.PublicRateLimit
    resource ReviewRelay.Public.ReviewTelemetryCorrelation
    resource ReviewRelay.Public.SupportHandoff
    resource ReviewRelay.Public.SupportHandoffSubmission
    resource ReviewRelay.Public.TelemetryIntegration
    resource ReviewRelay.Public.TelemetrySignal
  end
end
