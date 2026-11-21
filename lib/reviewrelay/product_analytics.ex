defmodule ReviewRelay.ProductAnalytics do
  @moduledoc """
  Ash domain `ProductAnalytics` (area `product_analytics`): usage analytics of the tenant's own iOS, iPadOS, macOS
  and Android apps, received through an Aptabase-compatible ingestion API (`POST /api/v0/event`, `/api/v0/events`).

  Resources are listed here; the business logic lives in plain context modules below `ReviewRelay.ProductAnalytics.*`.
  Contract, data model and metric definitions: `docs/PRODUCT_ANALYTICS.md` and `docs/inventory/product_analytics.md`.

  Interfaces for other areas: `ReviewRelay.ProductAnalytics.Signals` (feature usage for feature requests, per-app
  usage summary for app overviews). Nothing else of this area is called from outside.
  """
  use Ash.Domain, otp_app: :reviewrelay

  resources do
    resource ReviewRelay.ProductAnalytics.AppKey
    resource ReviewRelay.ProductAnalytics.KeyDirectory
    resource ReviewRelay.ProductAnalytics.Setting
    resource ReviewRelay.ProductAnalytics.Event
    resource ReviewRelay.ProductAnalytics.Session
    resource ReviewRelay.ProductAnalytics.Installation
    resource ReviewRelay.ProductAnalytics.Feature
    resource ReviewRelay.ProductAnalytics.DailyRollup
    resource ReviewRelay.ProductAnalytics.DailyEventRollup
    resource ReviewRelay.ProductAnalytics.FeatureDaily
    resource ReviewRelay.ProductAnalytics.RetentionCohort
    resource ReviewRelay.ProductAnalytics.FeatureFlag
  end
end
