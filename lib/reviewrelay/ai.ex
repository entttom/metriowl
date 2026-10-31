defmodule ReviewRelay.AI do
  @moduledoc "Ash domain `AI`. Resources are listed here; code interfaces live in the resources."
  use Ash.Domain, otp_app: :reviewrelay

  resources do
    resource ReviewRelay.AI.AIDraftExplanation
    resource ReviewRelay.AI.AIModelPrice
    resource ReviewRelay.AI.AIPrivacySetting
    resource ReviewRelay.AI.AIUsage
    resource ReviewRelay.AI.BrandRule
    resource ReviewRelay.AI.OpenaiSetting
    resource ReviewRelay.AI.ResponseStyleSuggestion
    resource ReviewRelay.AI.ReviewClassificationState
    resource ReviewRelay.AI.ReviewLabel
    resource ReviewRelay.AI.ReviewTranslation
  end
end
