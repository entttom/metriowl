defmodule ReviewRelay.Sales.ReportDelivery do
  @moduledoc """
  Announces generated sales reports. **Owner: notifications agent (6).** Called after `Sales.Reports.generate_due/2`
  (worker pass). Stub: delivers nothing.

  `deliver_due/1` finds `SalesReport`s without `delivered_at`, creates `sales_alert`-type notifications (report
  available, link to `/sales/reports/:id`) for recipients with access to the app – the text never contains money; the
  financial part of a report is only visible after opening it as a financial actor – and sets `delivered_at`
  (idempotent, safe to retry). The daily e-mail digest reuses the existing digest; demo mode sends no e-mail.
  Always `:ok`; failures are logged without payload.
  """

  @doc "Delivers all undelivered reports of the tenant. Stub: `:ok`."
  @spec deliver_due(String.t()) :: :ok
  def deliver_due(_tenant_id), do: :ok
end
