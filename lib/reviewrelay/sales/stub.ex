defmodule ReviewRelay.Sales.Stub do
  @moduledoc """
  Tiny helper for the interface stubs of the `sales` and `aso` areas (`docs/inventory/sales.md`).

  Mutating functions that are not implemented yet return `not_available/0` instead of pretending to succeed. Read
  functions never use it: they return well-formed empty results. An owner who replaces a stub body removes the call;
  once nothing references this module any more, the file can be deleted.
  """
  alias ReviewRelay.UserError

  @doc "`{:error, %UserError{}}` with the standard \"not available yet\" text (German and English)."
  @spec not_available() :: {:error, UserError.t()}
  def not_available, do: {:error, UserError.new("noch nicht verfügbar", "not available yet")}

  @doc "`{:error, %UserError{}}` for an unknown or inaccessible record (the two are deliberately indistinguishable)."
  @spec not_found() :: {:error, UserError.t()}
  def not_found, do: {:error, UserError.new("Eintrag nicht gefunden", "Record not found")}
end
