defmodule ReviewRelay.Sales do
  @moduledoc """
  Ash domain `Sales` (Sales Analytics, Revenue Intelligence). Resources are listed here; the business logic lives in
  plain context modules below `ReviewRelay.Sales.*`. Contract and ownership: `docs/inventory/sales.md`.
  """
  use Ash.Domain, otp_app: :reviewrelay

  resources do
    resource ReviewRelay.Sales.SalesSource
    resource ReviewRelay.Sales.SalesImport
    resource ReviewRelay.Sales.SalesProduct
    resource ReviewRelay.Sales.SalesFact
    resource ReviewRelay.Sales.SalesDaily
    resource ReviewRelay.Sales.SalesEngagement
    resource ReviewRelay.Sales.SalesFinanceLine
    resource ReviewRelay.Sales.SalesSubscriptionEvent
    resource ReviewRelay.Sales.SalesSubscriptionState
    resource ReviewRelay.Sales.SalesInsight
    resource ReviewRelay.Sales.SalesAlertRule
    resource ReviewRelay.Sales.SalesReport
    resource ReviewRelay.Sales.SalesFinancialAccess
    resource ReviewRelay.Sales.SalesDashboard
    resource ReviewRelay.Sales.SalesPreference
    resource ReviewRelay.Sales.SalesGoal
    resource ReviewRelay.Sales.ExchangeRate
  end
end
