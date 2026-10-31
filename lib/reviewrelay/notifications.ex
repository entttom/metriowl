defmodule ReviewRelay.Notifications do
  @moduledoc "Ash domain `Notifications`. Resources are listed here; code interfaces live in the resources."
  use Ash.Domain, otp_app: :reviewrelay

  resources do
    resource ReviewRelay.Notifications.ApprovalPolicy
    resource ReviewRelay.Notifications.CollaborationAction
    resource ReviewRelay.Notifications.CollaborationChannel
    resource ReviewRelay.Notifications.CollaborationUserLink
    resource ReviewRelay.Notifications.Notification
    resource ReviewRelay.Notifications.NotificationChannelPreference
    resource ReviewRelay.Notifications.NotificationPreference
    resource ReviewRelay.Notifications.PushSubscription
    resource ReviewRelay.Notifications.ReviewEscalation
    resource ReviewRelay.Notifications.SmtpSetting
    resource ReviewRelay.Notifications.TelegramBot
    resource ReviewRelay.Notifications.TelegramTarget
    resource ReviewRelay.Notifications.TrendAlertState
    resource ReviewRelay.Notifications.WebPushSetting
    resource ReviewRelay.Notifications.WebhookDelivery
    resource ReviewRelay.Notifications.WebhookEndpoint
  end
end
