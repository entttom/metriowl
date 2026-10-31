defmodule ReviewRelay.Settings do
  @moduledoc "Ash domain `Settings`. Resources are listed here; code interfaces live in the resources."
  use Ash.Domain, otp_app: :reviewrelay

  resources do
    resource ReviewRelay.Settings.ExternalBackupSetting
    resource ReviewRelay.Settings.GithubAppConfig
    resource ReviewRelay.Settings.IssueIntegration
    resource ReviewRelay.Settings.IssueLink
    resource ReviewRelay.Settings.OnboardingFlag
    resource ReviewRelay.Settings.ReleaseGate
    resource ReviewRelay.Settings.RestoreDrill
    resource ReviewRelay.Settings.ServiceStatusEvent
    resource ReviewRelay.Settings.ServiceStatusIntegration
    resource ReviewRelay.Settings.SupportIntegration
  end
end
