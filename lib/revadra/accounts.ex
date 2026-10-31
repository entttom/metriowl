defmodule Revadra.Accounts do
  @moduledoc "Ash domain `Accounts`. Resources are listed here; code interfaces live in the resources."
  use Ash.Domain, otp_app: :revadra

  resources do
    resource Revadra.Accounts.ApiToken
    resource Revadra.Accounts.AuditLog
    resource Revadra.Accounts.OidcIdentity
    resource Revadra.Accounts.OidcSetting
    resource Revadra.Accounts.OidcState
    resource Revadra.Accounts.User
    resource Revadra.Accounts.UserAppAccess
    resource Revadra.Accounts.WebauthnChallenge
    resource Revadra.Accounts.WebauthnCredential
  end
end
