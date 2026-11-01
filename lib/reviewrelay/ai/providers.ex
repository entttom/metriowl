defmodule ReviewRelay.AI.Providers do
  @moduledoc """
  AI providers with an OpenAI-compatible API.

    * `openai`, `anthropic`, `openrouter` – fixed base URL and API style (requests via `ExternalHTTP.vendor_request/3`).
    * `custom` – base URL and API style entered by the admin (requests via the SSRF-safe `ExternalHTTP.request/3`).

  API styles: `"responses"` (`POST {base}/responses`) and `"chat_completions"` (`POST {base}/chat/completions`).
  """

  alias ReviewRelay.{ExternalHTTP, UserError}

  @presets [
    %{id: "openai", label: "OpenAI", base_url: "https://api.openai.com/v1", api_style: "responses"},
    %{
      id: "anthropic",
      label: "Anthropic (Claude)",
      base_url: "https://api.anthropic.com/v1",
      api_style: "chat_completions"
    },
    %{id: "openrouter", label: "OpenRouter", base_url: "https://openrouter.ai/api/v1", api_style: "chat_completions"},
    %{id: "custom", label: "Custom (OpenAI-compatible)", base_url: nil, api_style: "chat_completions"}
  ]

  @api_styles ~w(responses chat_completions)

  def presets, do: @presets
  def ids, do: Enum.map(@presets, & &1.id)
  def api_styles, do: @api_styles

  @doc "The preset of a provider id (unknown ids → `openai`)."
  def preset(id), do: Enum.find(@presets, &(&1.id == id)) || hd(@presets)

  @doc "Display name used in error messages (`OpenAI`, `Anthropic`, `OpenRouter` or the host of a custom URL)."
  def short_label("openai", _base_url), do: "OpenAI"
  def short_label("anthropic", _base_url), do: "Anthropic"
  def short_label("openrouter", _base_url), do: "OpenRouter"

  def short_label(_custom, base_url) do
    case URI.parse(base_url || "") do
      %URI{host: host} when is_binary(host) and host != "" -> host
      _ -> "AI provider"
    end
  end

  @doc "True for the fixed vendor hosts of the presets (everything but `custom`)."
  def vendor?(provider), do: provider in ["openai", "anthropic", "openrouter"]

  @doc "True when the provider offers the OpenAI audio transcription endpoint."
  def transcription?(provider), do: provider == "openai"

  @doc """
  Normalizes the provider fields of a settings form (`provider`, `baseUrl`, `apiStyle`). Presets ignore the entered
  URL and style; `custom` needs a public HTTPS URL. Returns `{:ok, %{provider, base_url, api_style}}` or
  `{:error, %UserError{}}`.
  """
  def normalize(provider, base_url, api_style) do
    provider = if provider in ids(), do: provider, else: nil

    case provider do
      nil ->
        {:error, UserError.new("Bitte einen gültigen KI-Anbieter auswählen.", "Please select a valid AI provider.")}

      "custom" ->
        with :ok <- validate_style(api_style),
             {:ok, url} <- validate_custom_url(base_url) do
          {:ok, %{provider: "custom", base_url: url, api_style: api_style}}
        end

      id ->
        preset = preset(id)
        {:ok, %{provider: id, base_url: preset.base_url, api_style: preset.api_style}}
    end
  end

  defp validate_style(style) when style in @api_styles, do: :ok

  defp validate_style(_),
    do: {:error, UserError.new("Bitte eine gültige API-Schnittstelle auswählen.", "Please select a valid API style.")}

  defp validate_custom_url(raw) do
    url = raw |> to_string() |> String.trim() |> String.trim_trailing("/")

    cond do
      url == "" ->
        {:error,
         UserError.new(
           "Bitte die Basis-URL des Anbieters angeben (z. B. https://api.example.com/v1).",
           "Please enter the provider's base URL (e.g. https://api.example.com/v1)."
         )}

      String.length(url) > 500 ->
        {:error, UserError.new("Die Basis-URL ist zu lang.", "The base URL is too long.")}

      true ->
        with {:ok, _uri} <- ExternalHTTP.validate_external_http_url(url, "AI provider URL"),
             :ok <- assert_target(url) do
          {:ok, url}
        end
    end
  end

  defp assert_target(url) do
    case ExternalHTTP.assert_external_http_target(url, "AI provider URL") do
      {:error, _} = error -> error
      _ -> :ok
    end
  end
end
