defmodule ReviewRelay.Repo.TenantMigrations.NotificationNoise do
  @moduledoc """
  Less notification noise (docs/NOTIFICATIONS_CONCEPT.md):

  * `notification_preferences`: push star threshold for new reviews, muted apps (JSON list) and report toggles; all
    with defaults, so existing rows and the SQLite import keep working.
  * `notification_channel_preferences`: the event types `report` and `source_error` are allowed.
  * `notifications.group_key`: notifications that must exist at most once per user (bundled reports).

  Generated with `mix ash_postgres.generate_migrations`; `down` first removes matrix cells of the new types so the
  old check constraint can be restored.
  """

  use Ecto.Migration

  import Ecto.Query

  def up do
    alter table(:notification_preferences, prefix: prefix()) do
      add :new_review_push_max_rating, :bigint, null: false, default: 2
      add :muted_app_ids_json, :text, null: false, default: "[]"
      add :report_weekly_enabled, :boolean, null: false, default: true
      add :report_brief_enabled, :boolean, null: false, default: true
      add :report_sales_enabled, :boolean, null: false, default: true
    end

    create constraint(:notification_preferences, :notification_preferences_new_review_push_max_rating_check,
             check: """
               new_review_push_max_rating BETWEEN 1 AND 5
             """
           )

    drop_if_exists constraint(:notification_channel_preferences, :notification_channel_preferences_event_type_check_0)

    create constraint(:notification_channel_preferences, :notification_channel_preferences_event_type_check_0,
             check: """
               event_type IN('new_review','assigned','mention','draft_ready','publish_error','approval_required','sla_warning','sla_breach','trend_alert','escalation','sales_alert','report','source_error')
             """
           )

    alter table(:notifications, prefix: prefix()) do
      add :group_key, :text
    end

    create index(:notifications, ["user_id", "group_key"],
             name: "notifications_user_group_idx",
             where: "group_key IS NOT NULL"
           )
  end

  def down do
    from(c in "notification_channel_preferences", where: c.event_type in ["report", "source_error"])
    |> repo().delete_all(prefix: prefix())

    drop_if_exists index(:notifications, ["user_id", "group_key"], name: "notifications_user_group_idx")

    alter table(:notifications, prefix: prefix()) do
      remove :group_key
    end

    drop_if_exists constraint(:notification_channel_preferences, :notification_channel_preferences_event_type_check_0)

    create constraint(:notification_channel_preferences, :notification_channel_preferences_event_type_check_0,
             check: """
               event_type IN('new_review','assigned','mention','draft_ready','publish_error','approval_required','sla_warning','sla_breach','trend_alert','escalation','sales_alert')
             """
           )

    drop_if_exists constraint(:notification_preferences, :notification_preferences_new_review_push_max_rating_check)

    alter table(:notification_preferences, prefix: prefix()) do
      remove :report_sales_enabled
      remove :report_brief_enabled
      remove :report_weekly_enabled
      remove :muted_app_ids_json
      remove :new_review_push_max_rating
    end
  end
end
