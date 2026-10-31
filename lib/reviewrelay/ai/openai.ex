defmodule ReviewRelay.AI.OpenAI do
  @moduledoc """
  OpenAI Responses API client with budget and privacy (owner: AI, port of the transport part of `src/lib/openai.ts`).

  * Only `POST https://api.openai.com/v1/responses` with `{model, instructions, input, max_output_tokens}`; the
    text is the join of `output[].content[].text` (type `output_text`), trimmed.
  * Every call runs under a budget reservation (`ReviewRelay.AI.Usage.run_budgeted/3`) and records the real tokens.
  * Timeout 120 s and one retry for transport errors, 408/409/429 and 5xx (the SDK limits of the TS version).
  * Callers redact user text with `ReviewRelay.AI.Privacy` before building `input`.
  * Debug helpers: `test_connection/2` and `transcribe/3` (`POST /v1/audio/transcriptions`, refused while a cost
    limit is active).
  """

  require Logger

  alias ReviewRelay.AI.{Budget, Models, OpenaiSetting, Usage}
  alias ReviewRelay.{ExternalHTTP, Tenancy, UserError}

  @responses_url "https://api.openai.com/v1/responses"
  @transcriptions_url "https://api.openai.com/v1/audio/transcriptions"
  @timeout_ms 120_000
  @max_retries 1
  @max_audio_bytes 25 * 1024 * 1024
  @transcription_model "gpt-transcribe"

  @default_system_prompt """
  You write concise public developer responses to mobile app store reviews.
  Write in the language of the review unless the human instruction explicitly asks for another language.
  Be friendly, professional and specific.
  Never invent product behavior, bug fixes, release dates, refunds, account facts or roadmap commitments.
  Use only factual context explicitly supplied by ReviewRelay, the human instruction and the structured app knowledge.
  Respect forbidden claims and never contradict known app facts.
  Respect explicit brand voice and terminology rules. Brand fact rules are authoritative facts; preferred and forbidden terminology must be followed exactly.
  Do not mention that AI was used.
  Return only the final public response text, with no quotation marks or commentary.\
  """

  @doc "Default global system prompt for drafts."
  def default_system_prompt, do: @default_system_prompt

  @doc "Request limits (SDK defaults would be 10 min × 3 attempts and outlive the 15-min budget reservation)."
  def request_limits, do: %{timeout: @timeout_ms, max_retries: @max_retries}

  @doc "The settings row (`openai_settings`, id 1) or `nil`."
  def settings(tenant_id) do
    case Ash.get(OpenaiSetting, 1, Tenancy.system_opts(tenant_id, not_found_error?: false)) do
      {:ok, %OpenaiSetting{} = settings} -> settings
      _ -> nil
    end
  end

  @doc "Whether OpenAI is configured for the tenant."
  def configured?(tenant_id), do: settings(tenant_id) != nil

  @doc "Default model of the tenant (`openai_settings.model` or the suggested default)."
  def default_model(tenant_id) do
    case settings(tenant_id) do
      %OpenaiSetting{model: model} when is_binary(model) and model != "" -> model
      _ -> Models.default_model()
    end
  end

  @doc """
  Runs a budgeted Responses API call. `params`: `instructions`, `input`, `max_output_tokens`, `model` (defaults to
  the tenant model). `opts`: `user_id`, `app_id`, `review_id`. Returns `{:ok, %{text, model, usage}}` (`text`
  trimmed, possibly empty) or `{:error, %ReviewRelay.UserError{}}`.
  """
  def respond(tenant_id, operation, params, opts \\ []) do
    params = Map.new(params)

    with {:ok, settings, api_key} <- context(tenant_id) do
      model = blank_to_nil(params[:model]) || settings.model
      instructions = params[:instructions] || ""
      input = params[:input] || ""
      max_output_tokens = params[:max_output_tokens] || 1200

      budget_input = %{
        operation: to_string(operation),
        model: model,
        input_text: "#{instructions}\n\n#{input}",
        max_output_tokens: max_output_tokens,
        user_id: opts[:user_id],
        app_id: opts[:app_id],
        review_id: opts[:review_id]
      }

      body = %{model: model, instructions: instructions, input: input, max_output_tokens: max_output_tokens}

      Usage.run_budgeted(tenant_id, budget_input, fn ->
        with {:ok, json} <- post_json(api_key, body) do
          {:ok, %{text: output_text(json), model: model, usage: json["usage"] || %{}}}
        end
      end)
    end
  end

  @doc """
  Connection test of the debug page (`testOpenAIConnection`): a fixed sample review with the tenant prompt.
  Option `:actor` writes the audit event `debug.openai_test_completed`. Returns `{:ok, %{model, text}}`.
  """
  def test_connection(tenant_id, opts \\ []) do
    input =
      Enum.join(
        [
          "App: ReviewRelay Demo",
          "Rating: 2/5",
          "Territory: AT",
          "Review title: Benachrichtigungen kommen zu spät",
          "Review body: Die App ist grundsätzlich gut, aber neue Bewertungen werden manchmal erst verspätet angezeigt.",
          "Human instruction: Thank the reviewer and acknowledge the problem. Do not claim that a fix already exists and do not promise a release date."
        ],
        "\n\n"
      )

    with {:ok, settings, _key} <- context(tenant_id),
         {:ok, %{text: text, model: model}} <-
           respond(
             tenant_id,
             "connection_test",
             %{
               model: settings.model,
               instructions: blank_to_nil(settings.system_prompt) || @default_system_prompt,
               input: input,
               max_output_tokens: 500
             },
             user_id: opts[:actor] && opts[:actor].user_id
           ),
         :ok <- non_empty(text, "OpenAI hat eine leere Antwort geliefert.", "OpenAI returned an empty response.") do
      if actor = opts[:actor] do
        ReviewRelay.Audit.log(tenant_id, "debug.openai_test_completed",
          entity_type: "openai",
          detail: Jason.encode!(%{model: model}),
          actor: actor
        )
      end

      {:ok, %{model: model, text: text}}
    end
  end

  @doc """
  Debug-page action `openai_test` (`/api/debug/openai`): runs `test_connection/2` as the admin and returns the flash
  of the TS route, `{:ok, %ReviewRelay.AI.Feedback{}}` (success + model/response detail) or `{:error, %UserError{}}`.
  """
  def test_connection_feedback(tenant_id, %ReviewRelay.Actor{} = actor) do
    with {:ok, %{model: model, text: text}} <- test_connection(tenant_id, actor: actor) do
      short = String.slice(text, 0, 240)

      {:ok,
       ReviewRelay.AI.Feedback.with_detail(
         "OpenAI-Test erfolgreich.",
         "OpenAI test successful.",
         "Modell: #{model} · Antwort: #{short}",
         "Model: #{model} · Response: #{short}"
       )}
    end
  end

  @doc """
  Debug transcription (`transcribeDebugAudio`): `audio` is the uploaded binary; options `:filename`,
  `:content_type`. Refused while a monthly cost limit is active (audio is billed differently and must not bypass
  the hard limit). Returns `{:ok, %{text, model}}`.
  """
  def transcribe(tenant_id, audio, opts \\ []) do
    cond do
      not is_binary(audio) or byte_size(audio) == 0 ->
        {:error, UserError.new("Es wurde keine Audiodatei hochgeladen.", "No audio file was uploaded.")}

      byte_size(audio) > @max_audio_bytes ->
        {:error,
         UserError.new(
           "Die Audiodatei überschreitet das Debug-Upload-Limit von 25 MB.",
           "Audio file exceeds the 25 MB debug upload limit."
         )}

      Budget.config(tenant_id).limit != nil ->
        {:error,
         UserError.new(
           "Die Debug-Transkription ist bei aktivem OpenAI-Kostenlimit deaktiviert. Audio-Transkription wird anders abgerechnet als die tokenbasierten Textmodelle und darf das harte Monatslimit deshalb nicht umgehen.",
           "Debug transcription is disabled while an OpenAI cost limit is active. Audio transcription is billed differently from the token-based text models and must not bypass the hard monthly limit."
         )}

      true ->
        with {:ok, _settings, api_key} <- context(tenant_id),
             {:ok, json} <- post_audio(api_key, audio, opts),
             text = String.trim(to_string(json["text"] || "")),
             :ok <-
               non_empty(
                 text,
                 "OpenAI hat eine leere Transkription geliefert.",
                 "OpenAI returned an empty transcription."
               ) do
          {:ok, %{text: text, model: @transcription_model}}
        end
    end
  end

  # -- transport ---------------------------------------------------------------------------------------------------

  defp context(tenant_id) do
    case settings(tenant_id) do
      nil ->
        {:error, not_configured()}

      %OpenaiSetting{api_key_encrypted: encrypted} = settings ->
        case ReviewRelay.Crypto.decrypt_secret_or_nil(tenant_id, encrypted) do
          nil ->
            {:error,
             UserError.new(
               "Der gespeicherte OpenAI-API-Key kann nicht entschlüsselt werden. Bitte den Key neu hinterlegen.",
               "The stored OpenAI API key cannot be decrypted. Please save the key again."
             )}

          key ->
            {:ok, settings, key}
        end
    end
  end

  defp not_configured, do: UserError.new("OpenAI ist nicht eingerichtet.", "OpenAI is not configured.")

  defp post_json(api_key, body) do
    request = fn ->
      ExternalHTTP.vendor_request(:post, @responses_url,
        headers: [{"authorization", "Bearer " <> api_key}],
        json: body,
        timeout: @timeout_ms,
        label: "OpenAI"
      )
    end

    with {:ok, response} <- with_retry(request, @max_retries) do
      decode(response)
    end
  end

  defp post_audio(api_key, audio, opts) do
    file =
      {audio,
       filename: opts[:filename] || "audio.webm", content_type: opts[:content_type] || "application/octet-stream"}

    request = fn ->
      ExternalHTTP.vendor_request(:post, @transcriptions_url,
        headers: [{"authorization", "Bearer " <> api_key}],
        form_multipart: [model: @transcription_model, file: file],
        timeout: @timeout_ms,
        label: "OpenAI"
      )
    end

    with {:ok, response} <- with_retry(request, @max_retries) do
      decode(response)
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

  defp decode(%{status: status} = response) when status in 200..299 do
    case ExternalHTTP.json(response, "OpenAI") do
      {:ok, %{} = json} ->
        {:ok, json}

      {:ok, _} ->
        {:error, UserError.new("OpenAI lieferte eine ungültige Antwort.", "OpenAI returned an invalid response.")}

      error ->
        error
    end
  end

  defp decode(%{status: status} = response) do
    detail = ExternalHTTP.upstream_error_detail(response)
    Logger.warning("[openai] request failed with HTTP #{status}: #{detail}")
    {:error, status_error(status, String.downcase(detail))}
  end

  @doc false
  # Mirrors friendlyError(…, "openai") of src/lib/http-feedback.ts.
  def status_error(status, detail) do
    cond do
      status == 401 or String.contains?(detail, ["incorrect api key", "invalid api key", "authentication"]) ->
        UserError.new(
          "OpenAI hat den API-Key abgelehnt. Bitte den API-Key prüfen und gegebenenfalls neu hinterlegen.",
          "OpenAI rejected the API key. Please check the API key and save it again if needed."
        )

      status == 403 ->
        UserError.new(
          "Der OpenAI-API-Key darf diese Anfrage nicht ausführen. Bitte Projekt-/Modellberechtigungen des API-Keys prüfen.",
          "The OpenAI API key is not allowed to perform this request. Please check the API key's project/model permissions."
        )

      status == 429 or String.contains?(detail, ["rate limit", "quota", "insufficient_quota"]) ->
        UserError.new(
          "OpenAI kann die Anfrage derzeit wegen eines Limits nicht ausführen. Bitte API-Limit, Guthaben/Billing oder Rate-Limit des verwendeten Projekts prüfen.",
          "OpenAI cannot run the request right now because of a limit. Please check the API limit, credit/billing or rate limit of the project in use."
        )

      status == 404 or String.contains?(detail, ["model", "does not exist", "unsupported"]) ->
        UserError.new(
          "Das konfigurierte OpenAI-Modell ist nicht verfügbar. Bitte den Modellnamen prüfen bzw. ein für den API-Key freigeschaltetes Modell auswählen.",
          "The configured OpenAI model is not available. Please check the model name or select a model enabled for this API key."
        )

      true ->
        UserError.new(
          "OpenAI konnte die Anfrage nicht verarbeiten. Bitte API-Key, Modell und Netzwerkverbindung prüfen.",
          "OpenAI could not process the request. Please check the API key, model and network connection."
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

  @doc false
  def non_empty("", de, en), do: {:error, UserError.new(de, en)}
  def non_empty(nil, de, en), do: {:error, UserError.new(de, en)}
  def non_empty(_text, _de, _en), do: :ok

  defp blank_to_nil(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp blank_to_nil(_), do: nil
end
