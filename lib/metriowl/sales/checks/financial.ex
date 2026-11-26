defmodule MetriOwl.Sales.Checks.Financial do
  @moduledoc """
  Actor may see financial data (proceeds, prices, payouts): `MetriOwl.Actor.financial?/1` – the system actor,
  tenant admins and users with an explicit `sales_financial_access` grant. API tokens never qualify.

  Used for whole-resource policies (`SalesFinanceLine`) and for `field_policies` of the money fields. It does not
  check the tenant itself; combine it with `MetriOwl.Policies.Checks.TenantMember` (row policies always do), so
  it also works inside field policies, whose context has no query tenant.

      forbid_unless MetriOwl.Sales.Checks.Financial
  """
  use Ash.Policy.SimpleCheck

  @impl true
  def describe(_), do: "actor may see financial data"

  @impl true
  def match?(actor, _context, _opts), do: MetriOwl.Actor.financial?(actor)
end
