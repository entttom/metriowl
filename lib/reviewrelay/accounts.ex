defmodule ReviewRelay.Accounts do
  @moduledoc "Ash domain `Accounts`. Resources are listed here; code interfaces live in the resources."
  use Ash.Domain, otp_app: :reviewrelay

  resources do
    resource ReviewRelay.Accounts.ApiToken
    resource ReviewRelay.Accounts.AuditLog
    resource ReviewRelay.Accounts.OidcIdentity
    resource ReviewRelay.Accounts.OidcSetting
    resource ReviewRelay.Accounts.OidcState
    resource ReviewRelay.Accounts.User
    resource ReviewRelay.Accounts.UserAppAccess
    resource ReviewRelay.Accounts.WebauthnChallenge
    resource ReviewRelay.Accounts.WebauthnCredential
  end
end
