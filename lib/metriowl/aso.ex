defmodule MetriOwl.ASO do
  @moduledoc """
  Ash domain `ASO` (ASO-Light: store listing analysis, suggestions, keyword ideas). Resources are listed here; the
  business logic lives in plain context modules below `MetriOwl.ASO.*`. Contract: `docs/inventory/sales.md`.
  """
  use Ash.Domain, otp_app: :metriowl

  resources do
    resource MetriOwl.ASO.AsoListing
    resource MetriOwl.ASO.AsoListingSnapshot
    resource MetriOwl.ASO.AsoAnalysis
    resource MetriOwl.ASO.AsoSuggestion
    resource MetriOwl.ASO.AsoKeywordIdea
  end
end
