defmodule ReviewRelay.ASO do
  @moduledoc """
  Ash domain `ASO` (ASO-Light: store listing analysis, suggestions, keyword ideas). Resources are listed here; the
  business logic lives in plain context modules below `ReviewRelay.ASO.*`. Contract: `docs/inventory/sales.md`.
  """
  use Ash.Domain, otp_app: :reviewrelay

  resources do
    resource ReviewRelay.ASO.AsoListing
    resource ReviewRelay.ASO.AsoListingSnapshot
    resource ReviewRelay.ASO.AsoAnalysis
    resource ReviewRelay.ASO.AsoSuggestion
    resource ReviewRelay.ASO.AsoKeywordIdea
  end
end
