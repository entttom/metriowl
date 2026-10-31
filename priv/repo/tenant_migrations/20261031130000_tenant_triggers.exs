defmodule ReviewRelay.Repo.TenantMigrations.TenantTriggers do
  @moduledoc """
  Ports the SQLite triggers of the Node.js version (src/lib/db/triggers.ts) to PL/pgSQL.

  Every function is created inside the tenant schema and references tables with that schema, so a trigger can
  never touch another tenant's data regardless of the session search_path.
  """
  use Ecto.Migration

  def up do
    s = ~s("#{prefix()}")

    execute("""
    CREATE OR REPLACE FUNCTION #{s}.rr_reviews_auto_edit_version() RETURNS trigger AS $$
    BEGIN
      NEW.edit_version := OLD.edit_version + 1;
      RETURN NEW;
    END;
    $$ LANGUAGE plpgsql
    """)

    execute("""
    CREATE TRIGGER reviews_auto_edit_version
    BEFORE UPDATE OF status, snoozed_until, assigned_user_id, published_response_body, published_response_state
    ON #{s}.reviews
    FOR EACH ROW WHEN (NEW.edit_version = OLD.edit_version)
    EXECUTE FUNCTION #{s}.rr_reviews_auto_edit_version()
    """)

    execute("""
    CREATE OR REPLACE FUNCTION #{s}.rr_review_drafts_before_insert() RETURNS trigger AS $$
    BEGIN
      IF NEW.status NOT IN ('manual_input', 'consumed') AND NEW.version_number = 1 THEN
        SELECT COALESCE(MAX(version_number), 0) + 1 INTO NEW.version_number
        FROM #{s}.review_drafts
        WHERE review_id = NEW.review_id AND id <> NEW.id AND status NOT IN ('manual_input', 'consumed');
      END IF;
      IF NEW.source = 'unknown' THEN
        NEW.source := CASE
          WHEN NEW.human_instruction = 'manual-input' THEN 'manual_input'
          WHEN NEW.human_instruction = 'manual' THEN 'manual_telegram'
          ELSE 'ai_telegram'
        END;
      END IF;
      RETURN NEW;
    END;
    $$ LANGUAGE plpgsql
    """)

    execute("""
    CREATE TRIGGER review_drafts_auto_version_and_source
    BEFORE INSERT ON #{s}.review_drafts
    FOR EACH ROW EXECUTE FUNCTION #{s}.rr_review_drafts_before_insert()
    """)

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
              NEW.updated_at + make_interval(hours => CASE WHEN r.rating <= 2 THEN a.sla_low_hours ELSE a.sla_normal_hours END)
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

    execute("""
    CREATE TRIGGER incident_github_closed_reopen_reviews
    AFTER UPDATE OF github_state ON #{s}.incidents
    FOR EACH ROW WHEN (NEW.github_state = 'closed' AND COALESCE(OLD.github_state, '') <> 'closed')
    EXECUTE FUNCTION #{s}.rr_incident_github_closed_reopen_reviews()
    """)
  end

  def down do
    s = ~s("#{prefix()}")
    execute("DROP TRIGGER IF EXISTS incident_github_closed_reopen_reviews ON #{s}.incidents")
    execute("DROP TRIGGER IF EXISTS review_drafts_auto_version_and_source ON #{s}.review_drafts")
    execute("DROP TRIGGER IF EXISTS reviews_auto_edit_version ON #{s}.reviews")
    execute("DROP FUNCTION IF EXISTS #{s}.rr_incident_github_closed_reopen_reviews()")
    execute("DROP FUNCTION IF EXISTS #{s}.rr_review_drafts_before_insert()")
    execute("DROP FUNCTION IF EXISTS #{s}.rr_reviews_auto_edit_version()")
  end
end
