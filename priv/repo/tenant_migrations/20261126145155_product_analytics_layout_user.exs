defmodule MetriOwl.Repo.TenantMigrations.ProductAnalyticsLayoutUser do
  @moduledoc """
  Personal dashboard layouts are deleted with their user (`pa_dashboard_layouts.user_id` → `users.id`). Layouts of
  users that no longer exist are removed first.

  Generated with `mix ash_postgres.generate_migrations --name product_analytics_layout_user`.
  """

  use Ecto.Migration

  def up do
    execute("""
    DELETE FROM "#{prefix()}".pa_dashboard_layouts l
    WHERE NOT EXISTS (SELECT 1 FROM "#{prefix()}".users u WHERE u.id = l.user_id)
    """)

    alter table(:pa_dashboard_layouts, prefix: prefix()) do
      modify :user_id,
             references(:users,
               column: :id,
               name: "pa_dashboard_layouts_user_id_fkey",
               type: :text,
               prefix: prefix(),
               on_delete: :delete_all
             )
    end
  end

  def down do
    drop constraint(:pa_dashboard_layouts, "pa_dashboard_layouts_user_id_fkey")

    alter table(:pa_dashboard_layouts, prefix: prefix()) do
      modify :user_id, :text
    end
  end
end
