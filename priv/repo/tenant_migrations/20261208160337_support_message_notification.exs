defmodule MetriOwl.Repo.TenantMigrations.SupportMessageNotification do
  @moduledoc """
  Support area, interface to notifications: notification type `support_message` (check constraint of
  `notification_channel_preferences`).

  Generated with `mix ash.codegen support_message_notification`.
  """

  use Ecto.Migration

  def up do
    drop_if_exists constraint(:notification_channel_preferences, :notification_channel_preferences_event_type_check_0)

    create constraint(:notification_channel_preferences, :notification_channel_preferences_event_type_check_0,
             check: """
               event_type IN('new_review','assigned','mention','draft_ready','publish_error','approval_required','sla_warning','sla_breach','trend_alert','escalation','sales_alert','report','source_error','support_message')
             """
           )
  end

  def down do
    drop_if_exists constraint(:notification_channel_preferences, :notification_channel_preferences_event_type_check_0)

    create constraint(:notification_channel_preferences, :notification_channel_preferences_event_type_check_0,
             check: """
               event_type IN('new_review','assigned','mention','draft_ready','publish_error','approval_required','sla_warning','sla_breach','trend_alert','escalation','sales_alert','report','source_error')
             """
           )
  end
end
