defmodule ReviewRelay.Sales do
  @moduledoc """
  Ash domain `Sales` (Sales Analytics, Revenue Intelligence). Resources are listed here; the business logic lives in
  plain context modules below `ReviewRelay.Sales.*`. Contract and ownership: `docs/inventory/sales.md`.
  """
  use Ash.Domain, otp_app: :reviewrelay

  resources do
  end
end
