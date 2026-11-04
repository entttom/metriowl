defmodule ReviewRelay.Sales.Stub do
  @moduledoc """
  Tiny helper for the interface stubs of the `sales` and `aso` areas (`docs/inventory/sales.md`).

  Only `not_found/0` is left (all stub bodies were replaced); it is the shared "unknown or inaccessible" error.
  """
  alias ReviewRelay.UserError

  @doc "`{:error, %UserError{}}` for an unknown or inaccessible record (the two are deliberately indistinguishable)."
  @spec not_found() :: {:error, UserError.t()}
  def not_found, do: {:error, UserError.new("Eintrag nicht gefunden", "Record not found")}
end
