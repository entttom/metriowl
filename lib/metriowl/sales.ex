defmodule MetriOwl.Sales do
  @moduledoc """
  Ash domain `Sales` (Sales Analytics, Revenue Intelligence). Resources are listed here; the business logic lives in
  plain context modules below `MetriOwl.Sales.*`. Contract and ownership: `docs/inventory/sales.md`.
  """
  use Ash.Domain, otp_app: :metriowl

  resources do
    resource MetriOwl.Sales.SalesSource
    resource MetriOwl.Sales.SalesImport
    resource MetriOwl.Sales.SalesProduct
    resource MetriOwl.Sales.SalesFact
    resource MetriOwl.Sales.SalesDaily
    resource MetriOwl.Sales.SalesEngagement
    resource MetriOwl.Sales.SalesFinanceLine
    resource MetriOwl.Sales.SalesSubscriptionEvent
    resource MetriOwl.Sales.SalesSubscriptionState
    resource MetriOwl.Sales.SalesInsight
    resource MetriOwl.Sales.SalesAlertRule
    resource MetriOwl.Sales.SalesReport
    resource MetriOwl.Sales.SalesFinancialAccess
    resource MetriOwl.Sales.SalesDashboard
    resource MetriOwl.Sales.SalesPreference
    resource MetriOwl.Sales.SalesGoal
    resource MetriOwl.Sales.ExchangeRate
  end
end
