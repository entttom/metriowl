defmodule MetriOwl.ProductAnalytics do
  @moduledoc """
  Ash domain `ProductAnalytics` (area `product_analytics`): usage analytics of the tenant's own iOS, iPadOS, macOS,
  Android, desktop and web apps, received through an Aptabase-compatible ingestion API (`POST /api/v0/event`, `/api/v0/events`).

  Resources are listed here; the business logic lives in plain context modules below `MetriOwl.ProductAnalytics.*`.
  Contract, data model and metric definitions: `docs/PRODUCT_ANALYTICS.md` and `docs/inventory/product_analytics.md`.

  Interfaces for other areas: `MetriOwl.ProductAnalytics.Signals` (feature usage for feature requests, per-app
  usage summary for app overviews). Nothing else of this area is called from outside.
  """
  use Ash.Domain, otp_app: :metriowl

  resources do
    resource MetriOwl.ProductAnalytics.AppKey
    resource MetriOwl.ProductAnalytics.KeyDirectory
    resource MetriOwl.ProductAnalytics.Setting
    resource MetriOwl.ProductAnalytics.Event
    resource MetriOwl.ProductAnalytics.Session
    resource MetriOwl.ProductAnalytics.Installation
    resource MetriOwl.ProductAnalytics.Feature
    resource MetriOwl.ProductAnalytics.DailyRollup
    resource MetriOwl.ProductAnalytics.DailyEventRollup
    resource MetriOwl.ProductAnalytics.FeatureDaily
    resource MetriOwl.ProductAnalytics.RetentionCohort
    resource MetriOwl.ProductAnalytics.FeatureFlag
    resource MetriOwl.ProductAnalytics.Error
    resource MetriOwl.ProductAnalytics.DailySalt
    resource MetriOwl.ProductAnalytics.RejectionDaily
    resource MetriOwl.ProductAnalytics.DashboardLayoutRecord
  end
end
