defmodule ReviewRelay.AI.OpenAI do
  @moduledoc """
  AI client with budget and privacy (owner: AI, port of the transport part of `src/lib/openai.ts`). The name stays
  for compatibility; the provider is whatever `ReviewRelay.AI.Access` resolves for the tenant (own OpenAI-compatible
  provider or the server access), the HTTP part lives in `ReviewRelay.AI.Transport`.

  * Every call runs under a budget reservation (`ReviewRelay.AI.Usage.run_budgeted/3`) and records the real tokens.
  * Callers redact user text with `ReviewRelay.AI.Privacy` before building `input`.
  * Debug helpers: `test_connection/2` and `transcribe/3` (`POST /v1/audio/transcriptions`, OpenAI only, refused
    while a cost limit is active).
  * Demo mode (`ReviewRelay.DemoMode`): every call is answered by `ReviewRelay.AI.DemoResponder` before any access is
    resolved: no key, no budget reservation, no request, no cost. Transcription is refused.
  """

  alias ReviewRelay.AI.{Access, Budget, DemoResponder, Models, Providers, Transport, Usage}
  alias ReviewRelay.{DemoMode, UserError}

  @max_audio_bytes 25 * 1024 * 1024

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
  def request_limits, do: %{timeout: Transport.timeout_ms(), max_retries: Transport.max_retries()}

  @doc "The settings row (`openai_settings`, id 1) or `nil`."
  def settings(tenant_id), do: Access.settings(tenant_id)

  @doc "Whether the tenant has AI access (own provider, the server access, or the demo AI in demo mode)."
  def configured?(tenant_id), do: DemoMode.enabled?() or Access.mode(tenant_id) != :none

  @doc "Default model of the tenant (the server model on the server access, `openai_settings.model` or the default)."
  def default_model(tenant_id) do
    if DemoMode.enabled?(), do: DemoResponder.model(), else: resolved_model(tenant_id)
  end

  defp resolved_model(tenant_id) do
    case Access.resolve(tenant_id) do
      {:ok, %Access{model: model}} when is_binary(model) and model != "" -> model
      _ -> Models.default_model()
    end
  end

  @doc """
  Runs a budgeted completion with the tenant's access. `params`: `instructions`, `input`, `max_output_tokens`,
  `model` (defaults to the tenant model; ignored on the server access). `opts`: `user_id`, `app_id`, `review_id`.
  Returns `{:ok, %{text, model, usage, truncated}}` (`text` trimmed, possibly empty; `truncated` true when the provider
  stopped at `max_output_tokens`, see `complete/1`) or `{:error, %ReviewRelay.UserError{}}`.
  """
  def respond(tenant_id, operation, params, opts \\ [])

  def respond(tenant_id, operation, params, opts) do
    if DemoMode.enabled?(),
      do: DemoResponder.respond(operation, params),
      else: provider_respond(tenant_id, operation, Map.new(params), opts)
  end

  defp provider_respond(tenant_id, operation, params, opts) do
    with {:ok, access} <- Access.resolve(tenant_id) do
      model = Access.model_for(access, operation, params[:model])
      instructions = params[:instructions] || ""
      input = params[:input] || ""
      max_output_tokens = params[:max_output_tokens] || 1200

      budget_input = %{
        operation: to_string(operation),
        model: model,
        source: access.source,
        input_text: "#{instructions}\n\n#{input}",
        max_output_tokens: max_output_tokens,
        user_id: opts[:user_id],
        app_id: opts[:app_id],
        review_id: opts[:review_id]
      }

      body = %{model: model, instructions: instructions, input: input, max_output_tokens: max_output_tokens}

      Usage.run_budgeted(tenant_id, budget_input, fn ->
        with {:ok, %{text: text, usage: usage} = result} <- Transport.complete(access, body) do
          {:ok, %{text: text, model: model, usage: usage, truncated: Map.get(result, :truncated, false)}}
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

    with {:ok, access} <- test_access(tenant_id),
         {:ok, %{text: text, model: model}} <-
           respond(
             tenant_id,
             "connection_test",
             %{
               model: access.model,
               instructions: blank_to_nil(access.settings && access.settings.system_prompt) || @default_system_prompt,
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

  defp test_access(tenant_id) do
    if DemoMode.enabled?(),
      do: {:ok, %Access{source: :demo, model: DemoResponder.model(), settings: Access.settings(tenant_id)}},
      else: Access.resolve(tenant_id)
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
      DemoMode.enabled?() ->
        {:error, DemoMode.outbound_error()}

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
        with {:ok, access} <- Access.resolve(tenant_id),
             :ok <- transcription_supported(access),
             {:ok, json} <- Transport.transcribe(access, audio, opts),
             text = String.trim(to_string(json["text"] || "")),
             :ok <-
               non_empty(
                 text,
                 "OpenAI hat eine leere Transkription geliefert.",
                 "OpenAI returned an empty transcription."
               ) do
          {:ok, %{text: text, model: Transport.transcription_model()}}
        end
    end
  end

  defp transcription_supported(%Access{provider: provider}) do
    if Providers.transcription?(provider),
      do: :ok,
      else:
        {:error,
         UserError.new(
           "Audio-Transkription ist nur mit OpenAI als Anbieter verfügbar.",
           "Audio transcription is only available with OpenAI as the provider."
         )}
  end

  @doc false
  # Mirrors friendlyError(…, "openai") of src/lib/http-feedback.ts.
  def status_error(status, detail), do: Transport.status_error(status, detail)

  @doc "Joins `output[].content[].text` of type `output_text` (the SDK's `output_text`) and trims it."
  def output_text(json), do: Transport.output_text(json)

  @doc """
  `:ok` unless a `respond/4` result was cut off at the output token limit. Callers that store or show the text as a
  complete answer (drafts, translations) refuse truncated text instead of using half a sentence.
  """
  def complete(%{truncated: true}),
    do:
      {:error,
       UserError.new(
         "Die KI-Antwort wurde am Ausgabelimit abgeschnitten und deshalb verworfen. Bitte erneut versuchen oder ein Modell mit weniger Denkaufwand wählen.",
         "The AI response was cut off at the output limit and was discarded. Please try again or choose a model with less reasoning effort."
       )}

  def complete(_result), do: :ok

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
