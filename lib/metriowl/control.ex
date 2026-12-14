defmodule MetriOwl.Control do
  @moduledoc "Ash domain `Control`. Resources are listed here; code interfaces live in the resources."
  use Ash.Domain, otp_app: :metriowl

  resources do
    resource MetriOwl.Control.AccountSessionEpoch
    resource MetriOwl.Control.AIServerSetting
    resource MetriOwl.Control.ControlAuditLog
    resource MetriOwl.Control.DemoEvent
    resource MetriOwl.Control.DemoVisit
    resource MetriOwl.Control.IpThrottle
    resource MetriOwl.Control.LoginDirectory
    resource MetriOwl.Control.LoginThrottle
    resource MetriOwl.Control.MfaTotpReplayGuard
    resource MetriOwl.Control.RevokedSession
    resource MetriOwl.Control.RuntimeSetting
    resource MetriOwl.Control.SecurityStepUpWindow
    resource MetriOwl.Control.ServerAdmin
    resource MetriOwl.Control.ServerWebauthnChallenge
    resource MetriOwl.Control.ServerWebauthnCredential
    resource MetriOwl.Control.Tenant
    resource MetriOwl.Control.TenantAIPolicy

    # OAuth server of the MCP endpoint (area auth, `MetriOwl.Auth.OAuth`).
    resource MetriOwl.Auth.OAuth.Client
    resource MetriOwl.Auth.OAuth.Request
    resource MetriOwl.Auth.OAuth.Grant
    resource MetriOwl.Auth.OAuth.Code
    resource MetriOwl.Auth.OAuth.AccessToken
    resource MetriOwl.Auth.OAuth.RefreshToken
    resource MetriOwl.Auth.OAuth.TenantSetting
    resource MetriOwl.Auth.OAuth.Device
  end
end
