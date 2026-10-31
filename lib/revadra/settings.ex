defmodule Revadra.Settings do
  @moduledoc "Ash domain `Settings`. Resources are listed here; code interfaces live in the resources."
  use Ash.Domain, otp_app: :revadra

  resources do
    resource Revadra.Settings.ExternalBackupSetting
    resource Revadra.Settings.GithubAppConfig
    resource Revadra.Settings.IssueIntegration
    resource Revadra.Settings.IssueLink
    resource Revadra.Settings.OnboardingFlag
    resource Revadra.Settings.ReleaseGate
    resource Revadra.Settings.RestoreDrill
    resource Revadra.Settings.ServiceStatusEvent
    resource Revadra.Settings.ServiceStatusIntegration
    resource Revadra.Settings.SupportIntegration
  end
end
