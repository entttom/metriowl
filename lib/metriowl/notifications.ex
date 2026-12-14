defmodule MetriOwl.Notifications do
  @moduledoc "Ash domain `Notifications`. Resources are listed here; code interfaces live in the resources."
  use Ash.Domain, otp_app: :metriowl

  resources do
    resource MetriOwl.Notifications.ApprovalPolicy
    resource MetriOwl.Notifications.CollaborationAction
    resource MetriOwl.Notifications.CollaborationChannel
    resource MetriOwl.Notifications.CollaborationUserLink
    resource MetriOwl.Notifications.Notification
    resource MetriOwl.Notifications.NotificationChannelPreference
    resource MetriOwl.Notifications.NotificationPreference
    resource MetriOwl.Notifications.PushSubscription
    resource MetriOwl.Notifications.DevicePushKey
    resource MetriOwl.Notifications.ReviewEscalation
    resource MetriOwl.Notifications.SmtpSetting
    resource MetriOwl.Notifications.TelegramBot
    resource MetriOwl.Notifications.TelegramTarget
    resource MetriOwl.Notifications.TrendAlertState
    resource MetriOwl.Notifications.WebPushSetting
    resource MetriOwl.Notifications.WebhookDelivery
    resource MetriOwl.Notifications.WebhookEndpoint
  end
end
