defmodule Revadra.Control do
  @moduledoc "Ash domain `Control`. Resources are listed here; code interfaces live in the resources."
  use Ash.Domain, otp_app: :revadra

  resources do
    resource Revadra.Control.AccountSessionEpoch
    resource Revadra.Control.ControlAuditLog
    resource Revadra.Control.IpThrottle
    resource Revadra.Control.LoginDirectory
    resource Revadra.Control.LoginThrottle
    resource Revadra.Control.MfaTotpReplayGuard
    resource Revadra.Control.RevokedSession
    resource Revadra.Control.RuntimeSetting
    resource Revadra.Control.SecurityStepUpWindow
    resource Revadra.Control.ServerAdmin
    resource Revadra.Control.ServerWebauthnChallenge
    resource Revadra.Control.ServerWebauthnCredential
    resource Revadra.Control.Tenant
  end
end
