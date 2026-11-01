defmodule ReviewRelay.Control do
  @moduledoc "Ash domain `Control`. Resources are listed here; code interfaces live in the resources."
  use Ash.Domain, otp_app: :reviewrelay

  resources do
    resource ReviewRelay.Control.AccountSessionEpoch
    resource ReviewRelay.Control.AIServerSetting
    resource ReviewRelay.Control.ControlAuditLog
    resource ReviewRelay.Control.DemoEvent
    resource ReviewRelay.Control.DemoVisit
    resource ReviewRelay.Control.IpThrottle
    resource ReviewRelay.Control.LoginDirectory
    resource ReviewRelay.Control.LoginThrottle
    resource ReviewRelay.Control.MfaTotpReplayGuard
    resource ReviewRelay.Control.RevokedSession
    resource ReviewRelay.Control.RuntimeSetting
    resource ReviewRelay.Control.SecurityStepUpWindow
    resource ReviewRelay.Control.ServerAdmin
    resource ReviewRelay.Control.ServerWebauthnChallenge
    resource ReviewRelay.Control.ServerWebauthnCredential
    resource ReviewRelay.Control.Tenant
    resource ReviewRelay.Control.TenantAIPolicy
  end
end
