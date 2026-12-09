defmodule MetriOwl.Repo.TenantMigrations.IntelligenceInAppFeedback do
  @moduledoc """
  Support area, interface to intelligence: feedback source kind `in_app` (check constraint of `feedback_sources`) and the
  texts for app users of known issues (`known_issues.public_text`, `resolved_text`, both nullable).

  Generated with `mix ash.codegen intelligence_in_app_feedback`.
  """

  use Ecto.Migration

  def up do
    drop_if_exists constraint(:feedback_sources, :feedback_sources_kind_check_0)

    create constraint(:feedback_sources, :feedback_sources_kind_check_0,
             check: """
               kind IN('support','website','beta','testflight','github_discussions','in_app','other')
             """
           )

    alter table(:known_issues, prefix: prefix()) do
      add :public_text, :text
      add :resolved_text, :text
    end
  end

  def down do
    alter table(:known_issues, prefix: prefix()) do
      remove :resolved_text
      remove :public_text
    end

    drop_if_exists constraint(:feedback_sources, :feedback_sources_kind_check_0)

    create constraint(:feedback_sources, :feedback_sources_kind_check_0,
             check: """
               kind IN('support','website','beta','testflight','github_discussions','other')
             """
           )
  end
end
