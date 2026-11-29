defmodule MetriOwl.Accounts do
  @moduledoc "Ash domain `Accounts`. Resources are listed here; code interfaces live in the resources."
  use Ash.Domain, otp_app: :metriowl

  resources do
    resource MetriOwl.Accounts.ApiToken
    resource MetriOwl.Auth.ApiPermission
    resource MetriOwl.Accounts.AuditLog
    resource MetriOwl.Accounts.OidcIdentity
    resource MetriOwl.Accounts.OidcSetting
    resource MetriOwl.Accounts.OidcState
    resource MetriOwl.Accounts.User
    resource MetriOwl.Accounts.UserAppAccess
    resource MetriOwl.Accounts.WebauthnChallenge
    resource MetriOwl.Accounts.WebauthnCredential
  end
end
