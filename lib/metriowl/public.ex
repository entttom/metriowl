defmodule MetriOwl.Public do
  @moduledoc "Ash domain `Public`. Resources are listed here; code interfaces live in the resources."
  use Ash.Domain, otp_app: :metriowl

  resources do
    resource MetriOwl.Public.EvidenceShareLink
    resource MetriOwl.Public.IdempotencyKey
    resource MetriOwl.Public.PublicRateLimit
    resource MetriOwl.Public.ReviewTelemetryCorrelation
    resource MetriOwl.Public.SupportHandoff
    resource MetriOwl.Public.SupportHandoffSubmission
    resource MetriOwl.Public.TelemetryIntegration
    resource MetriOwl.Public.TelemetrySignal
  end
end
