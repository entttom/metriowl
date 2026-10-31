defmodule ReviewRelay.AI.Models do
  @moduledoc "OpenAI model suggestions and prices (`src/lib/openai-models.ts`)."

  @price_date "2026-08-26"
  @default_model "gpt-5.6-luna"

  @suggestions [
    %{id: "gpt-5.6-luna", label: "GPT-5.6 Luna", input_per_million_usd: 0.20, output_per_million_usd: 1.20},
    %{id: "gpt-5.6-terra", label: "GPT-5.6 Terra", input_per_million_usd: 2.00, output_per_million_usd: 12.00},
    %{id: "gpt-5.6-sol", label: "GPT-5.6 Sol", input_per_million_usd: 4.00, output_per_million_usd: 20.00},
    %{id: "gpt-5.5", label: "GPT-5.5", input_per_million_usd: 5.00, output_per_million_usd: 30.00},
    %{id: "gpt-5.4", label: "GPT-5.4", input_per_million_usd: 2.50, output_per_million_usd: 15.00},
    %{id: "gpt-5.4-mini", label: "GPT-5.4 mini", input_per_million_usd: 0.75, output_per_million_usd: 4.50},
    %{id: "gpt-5.4-nano", label: "GPT-5.4 nano", input_per_million_usd: 0.20, output_per_million_usd: 1.25}
  ]

  def price_date, do: @price_date
  def default_model, do: @default_model
  def suggestions, do: @suggestions
end
