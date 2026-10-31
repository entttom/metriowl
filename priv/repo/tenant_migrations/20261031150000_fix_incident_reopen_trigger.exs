defmodule ReviewRelay.Repo.TenantMigrations.FixIncidentReopenTrigger do
  @moduledoc "make_interval(hours => …) needs an integer; the SLA hour columns are bigint."
  use Ecto.Migration

  def up do
    s = ~s("#{prefix()}")

    execute("""
    CREATE OR REPLACE FUNCTION #{s}.rr_incident_github_closed_reopen_reviews() RETURNS trigger AS $$
    BEGIN
      UPDATE #{s}.reviews AS r
      SET status = 'new',
          snoozed_until = NULL,
          edit_version = r.edit_version + 1,
          notification_generated_at = NEW.updated_at,
          sla_due_at = (
            SELECT CASE WHEN a.sla_enabled THEN
              NEW.updated_at + make_interval(hours => (CASE WHEN r.rating <= 2 THEN a.sla_low_hours ELSE a.sla_normal_hours END)::int)
            END
            FROM #{s}.apps a WHERE a.id = r.app_id
          ),
          sla_warned_at = NULL,
          sla_breached_at = NULL,
          error = NULL,
          updated_at = NEW.updated_at
      WHERE r.id IN (SELECT review_id FROM #{s}.incident_reviews WHERE incident_id = NEW.id)
        AND r.status <> 'ignored';
      RETURN NEW;
    END;
    $$ LANGUAGE plpgsql
    """)
  end

  def down, do: :ok
end
