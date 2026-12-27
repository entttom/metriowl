defmodule MetriOwl.Repo.TenantMigrations.AnonymousAnnouncementCounts do
  @moduledoc """
  Change `add-anonymous-announcements`: sums of the reports of apps without an installation id on
  `support_announcements`. Existing rows start at 0; the receipts of installations are not touched.

  Generated with `mix ash.codegen anonymous_announcement_counts`.
  """

  use Ecto.Migration

  def up do
    alter table(:support_announcements, prefix: prefix()) do
      add :anonymous_shown, :bigint, null: false, default: 0
      add :anonymous_dismissed, :bigint, null: false, default: 0
      add :anonymous_clicked, :bigint, null: false, default: 0
    end
  end

  def down do
    alter table(:support_announcements, prefix: prefix()) do
      remove :anonymous_clicked
      remove :anonymous_dismissed
      remove :anonymous_shown
    end
  end
end
