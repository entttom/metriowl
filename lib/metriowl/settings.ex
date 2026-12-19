defmodule MetriOwl.Settings do
  @moduledoc "Ash domain `Settings`. Resources are listed here; code interfaces live in the resources."
  use Ash.Domain, otp_app: :metriowl

  resources do
    resource MetriOwl.Settings.ExternalBackupSetting
    resource MetriOwl.Settings.GithubAppConfig
    resource MetriOwl.Settings.GithubUserConnection
    resource MetriOwl.Settings.IssueIntegration
    resource MetriOwl.Settings.IssueLink
    resource MetriOwl.Settings.OnboardingFlag
    resource MetriOwl.Settings.ReleaseGate
    resource MetriOwl.Settings.RestoreDrill
    resource MetriOwl.Settings.ServiceStatusEvent
    resource MetriOwl.Settings.ServiceStatusIntegration
    resource MetriOwl.Settings.SupportIntegration
  end
end
