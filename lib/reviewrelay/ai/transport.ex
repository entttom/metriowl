defmodule ReviewRelay.AI.Transport do
  @moduledoc """
  HTTP transport to an OpenAI-compatible provider (owner: AI). No budget, no tenant: callers pass a connection
  `%{provider, base_url, api_style, api_key}` (see `ReviewRelay.AI.Access`).

    * `"responses"` – `POST {base}/responses` with `{model, instructions, input, max_output_tokens}`; the text is the
      join of `output[].content[].text` (type `output_text`).
    * `"chat_completions"` – `POST {base}/chat/completions` with a system and a user message and `max_tokens`; the
      text is `choices[0].message.content`.
    * Timeout 120 s and one retry for transport errors, 408/409/429 and 5xx (the SDK limits of the TS version).
    * Preset providers go through `ExternalHTTP.vendor_request/3`, custom URLs through the SSRF-safe
      `ExternalHTTP.request/3`.
    * Demo mode (`ReviewRelay.DemoMode`): refused before the request (and the key header) is built, a second guard
      behind `ReviewRelay.AI.OpenAI`, which answers with the demo AI, and in front of `ExternalHTTP`'s own refusal.
  """

  require Logger

  alias ReviewRelay.AI.Providers
  alias ReviewRelay.{ExternalHTTP, UserError}

  @timeout_ms 120_000
  @max_retries 1
  @transcription_model "gpt-transcribe"

  def timeout_ms, do: @timeout_ms
  def max_retries, do: @max_retries
  def transcription_model, do: @transcription_model

  @doc """
  Runs one completion. `body`: `%{model, instructions, input, max_output_tokens}`. Returns
  `{:ok, %{text, usage, truncated}}` (`text` trimmed, possibly empty; `truncated` is true when the provider stopped at
  the output token limit, so `text` is cut off) or `{:error, %UserError{}}`.
  """
  def complete(conn, %{model: model, instructions: instructions, input: input, max_output_tokens: max} = _body) do
    {path, payload} =
      case conn.api_style do
        "chat_completions" ->
          {"/chat/completions",
           %{
             model: model,
             messages: chat_messages(instructions, input),
             max_tokens: max
           }}

        _responses ->
          {"/responses", %{model: model, instructions: instructions, input: input, max_output_tokens: max}}
      end

    with {:ok, json} <- post(conn, path, json: payload) do
      chat? = conn.api_style == "chat_completions"
      text = if chat?, do: chat_text(json), else: output_text(json)
      truncated = if chat?, do: chat_truncated?(json), else: responses_truncated?(json)
      {:ok, %{text: text, usage: json["usage"] || %{}, truncated: truncated}}
    end
  end

  @doc """
  True when a Responses API result stopped at `max_output_tokens` (`status: "incomplete"`); the partial
  `output_text` must not be used as a complete answer.
  """
  def responses_truncated?(%{"status" => "incomplete", "incomplete_details" => %{"reason" => "max_output_tokens"}}),
    do: true

  def responses_truncated?(_json), do: false

  @doc "True when a chat completion stopped at the token limit (`finish_reason: \"length\"`)."
  def chat_truncated?(%{"choices" => [%{"finish_reason" => "length"} | _]}), do: true
  def chat_truncated?(_json), do: false

  defp chat_messages("", input), do: [%{role: "user", content: input}]

  defp chat_messages(instructions, input),
    do: [%{role: "system", content: instructions}, %{role: "user", content: input}]

  @doc "Audio transcription (`POST {base}/audio/transcriptions`, OpenAI only). Returns `{:ok, json}`."
  def transcribe(conn, audio, opts) do
    file =
      {audio,
       filename: opts[:filename] || "audio.webm", content_type: opts[:content_type] || "application/octet-stream"}

    post(conn, "/audio/transcriptions", form_multipart: [model: @transcription_model, file: file])
  end

  defp post(conn, path, body_opts) do
    if ReviewRelay.DemoMode.outbound_allowed?(),
      do: provider_post(conn, path, body_opts),
      else: {:error, ReviewRelay.DemoMode.outbound_error()}
  end

  defp provider_post(conn, path, body_opts) do
    label = Providers.short_label(conn.provider, conn.base_url)
    url = String.trim_trailing(conn.base_url, "/") <> path
    opts = [headers: [{"authorization", "Bearer " <> conn.api_key}], timeout: @timeout_ms, label: label] ++ body_opts

    request =
      if Providers.vendor?(conn.provider),
        do: fn -> ExternalHTTP.vendor_request(:post, url, opts) end,
        else: fn -> ExternalHTTP.request(:post, url, opts) end

    with {:ok, response} <- with_retry(request, @max_retries) do
      decode(response, label)
    end
  end

  defp with_retry(request, retries_left) do
    case request.() do
      {:ok, %{status: status} = response} when status in [408, 409, 429] or status >= 500 ->
        if retries_left > 0 do
          backoff()
          with_retry(request, retries_left - 1)
        else
          {:ok, response}
        end

      {:error, _} = error ->
        if retries_left > 0 do
          backoff()
          with_retry(request, retries_left - 1)
        else
          error
        end

      ok ->
        ok
    end
  end

  defp backoff, do: Process.sleep(Application.get_env(:reviewrelay, :openai_retry_backoff_ms, 500))

  defp decode(%{status: status} = response, label) when status in 200..299 do
    case ExternalHTTP.json(response, label) do
      {:ok, %{} = json} ->
        {:ok, json}

      {:ok, _} ->
        {:error, UserError.new("#{label} lieferte eine ungültige Antwort.", "#{label} returned an invalid response.")}

      error ->
        error
    end
  end

  defp decode(%{status: status} = response, label) do
    detail = ExternalHTTP.upstream_error_detail(response)
    Logger.warning("[ai] #{label} request failed with HTTP #{status}: #{detail}")
    {:error, status_error(status, String.downcase(detail), label)}
  end

  @doc false
  # Mirrors friendlyError(…, "openai") of src/lib/http-feedback.ts (`label` replaces "OpenAI" for other providers).
  def status_error(status, detail, label \\ "OpenAI") do
    cond do
      status == 401 or String.contains?(detail, ["incorrect api key", "invalid api key", "authentication"]) ->
        UserError.new(
          "#{label} hat den API-Key abgelehnt. Bitte den API-Key prüfen und gegebenenfalls neu hinterlegen.",
          "#{label} rejected the API key. Please check the API key and save it again if needed."
        )

      status == 403 ->
        UserError.new(
          "Der #{label}-API-Key darf diese Anfrage nicht ausführen. Bitte Projekt-/Modellberechtigungen des API-Keys prüfen.",
          "The #{label} API key is not allowed to perform this request. Please check the API key's project/model permissions."
        )

      status == 429 or String.contains?(detail, ["rate limit", "quota", "insufficient_quota"]) ->
        UserError.new(
          "#{label} kann die Anfrage derzeit wegen eines Limits nicht ausführen. Bitte API-Limit, Guthaben/Billing oder Rate-Limit des verwendeten Projekts prüfen.",
          "#{label} cannot run the request right now because of a limit. Please check the API limit, credit/billing or rate limit of the project in use."
        )

      status == 404 or String.contains?(detail, ["model", "does not exist", "unsupported"]) ->
        UserError.new(
          "Das konfigurierte #{label}-Modell ist nicht verfügbar. Bitte den Modellnamen prüfen bzw. ein für den API-Key freigeschaltetes Modell auswählen.",
          "The configured #{label} model is not available. Please check the model name or select a model enabled for this API key."
        )

      true ->
        UserError.new(
          "#{label} konnte die Anfrage nicht verarbeiten. Bitte API-Key, Modell und Netzwerkverbindung prüfen.",
          "#{label} could not process the request. Please check the API key, model and network connection."
        )
    end
  end

  @doc "Joins `output[].content[].text` of type `output_text` (the SDK's `output_text`) and trims it."
  def output_text(%{"output_text" => text}) when is_binary(text), do: String.trim(text)

  def output_text(%{"output" => output}) when is_list(output) do
    output
    |> Enum.flat_map(fn
      %{"content" => content} when is_list(content) -> content
      _ -> []
    end)
    |> Enum.filter(&match?(%{"type" => "output_text", "text" => text} when is_binary(text), &1))
    |> Enum.map_join("", & &1["text"])
    |> String.trim()
  end

  def output_text(_), do: ""

  @doc "Text of `choices[0].message.content` (a string or a list of text parts), trimmed."
  def chat_text(%{"choices" => [%{"message" => %{"content" => content}} | _]}), do: content_text(content)
  def chat_text(_), do: ""

  defp content_text(content) when is_binary(content), do: String.trim(content)

  defp content_text(parts) when is_list(parts) do
    parts
    |> Enum.filter(&match?(%{"text" => text} when is_binary(text), &1))
    |> Enum.map_join("", & &1["text"])
    |> String.trim()
  end

  defp content_text(_), do: ""
end
