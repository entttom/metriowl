defmodule MetriOwl.AI do
  @moduledoc "Ash domain `AI`. Resources are listed here; code interfaces live in the resources."
  use Ash.Domain, otp_app: :metriowl

  resources do
    resource MetriOwl.AI.AIDraftExplanation
    resource MetriOwl.AI.AIModelPrice
    resource MetriOwl.AI.AIPrivacySetting
    resource MetriOwl.AI.AIUsage
    resource MetriOwl.AI.BrandRule
    resource MetriOwl.AI.OpenaiSetting
    resource MetriOwl.AI.ResponseStyleSuggestion
    resource MetriOwl.AI.ReviewClassificationState
    resource MetriOwl.AI.ReviewLabel
    resource MetriOwl.AI.ReviewTranslation
  end
end
