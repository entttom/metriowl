defmodule ReviewRelay.Sales.Types.Amount do
  @moduledoc """
  Decimal column `numeric(18,4)` for money, percentages and averages of the sales and ASO tables.

  Values are rounded (half up) to four decimal places when they are cast, so an importer never fails on an
  unexpectedly long number from a report; the database column keeps exactly four places. Money is always stored
  together with its currency code and is never converted between currencies.
  """
  use Ash.Type.NewType, subtype_of: :decimal, constraints: [precision: 18, scale: 4]

  @scale 4

  @impl true
  def cast_input(nil, _constraints), do: {:ok, nil}

  def cast_input(value, _constraints) do
    with {:ok, %Decimal{coef: coef} = decimal} when is_integer(coef) <- Ash.Type.Decimal.cast_input(value, []) do
      {:ok, Decimal.round(decimal, @scale)}
    end
  end
end
