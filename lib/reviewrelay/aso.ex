defmodule ReviewRelay.ASO do
  @moduledoc """
  Ash domain `ASO` (ASO-Light: store listing analysis, suggestions, keyword ideas). Resources are listed here; the
  business logic lives in plain context modules below `ReviewRelay.ASO.*`. Contract: `docs/inventory/sales.md`.
  """
  use Ash.Domain, otp_app: :reviewrelay

  resources do
  end
end
