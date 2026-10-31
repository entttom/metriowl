defmodule Revadra.AI do
  @moduledoc "Ash domain `AI`. Resources are listed here; code interfaces live in the resources."
  use Ash.Domain, otp_app: :revadra

  resources do
    resource Revadra.AI.AIDraftExplanation
    resource Revadra.AI.AIModelPrice
    resource Revadra.AI.AIPrivacySetting
    resource Revadra.AI.AIUsage
    resource Revadra.AI.BrandRule
    resource Revadra.AI.OpenaiSetting
    resource Revadra.AI.ResponseStyleSuggestion
    resource Revadra.AI.ReviewClassificationState
    resource Revadra.AI.ReviewLabel
    resource Revadra.AI.ReviewTranslation
  end
end
