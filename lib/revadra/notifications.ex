defmodule Revadra.Notifications do
  @moduledoc "Ash domain `Notifications`. Resources are listed here; code interfaces live in the resources."
  use Ash.Domain, otp_app: :revadra

  resources do
    resource Revadra.Notifications.ApprovalPolicy
    resource Revadra.Notifications.CollaborationAction
    resource Revadra.Notifications.CollaborationChannel
    resource Revadra.Notifications.CollaborationUserLink
    resource Revadra.Notifications.Notification
    resource Revadra.Notifications.NotificationChannelPreference
    resource Revadra.Notifications.NotificationPreference
    resource Revadra.Notifications.PushSubscription
    resource Revadra.Notifications.ReviewEscalation
    resource Revadra.Notifications.SmtpSetting
    resource Revadra.Notifications.TelegramBot
    resource Revadra.Notifications.TelegramTarget
    resource Revadra.Notifications.TrendAlertState
    resource Revadra.Notifications.WebPushSetting
    resource Revadra.Notifications.WebhookDelivery
    resource Revadra.Notifications.WebhookEndpoint
  end
end
