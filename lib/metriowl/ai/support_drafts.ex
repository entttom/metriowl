defmodule MetriOwl.AI.SupportDrafts do
  @moduledoc """
  AI help for the replies of the support inbox (interface of the `ai` area for `MetriOwl.Support.ReplyHelpers`):
  a reply draft for an in-app conversation and the translation of a message. Both follow the workspace's AI
  settings like every other AI call: the provider and model of the tenant (`MetriOwl.AI.Access`), the budget
  reservation (`MetriOwl.AI.Usage`), the privacy settings (`MetriOwl.AI.Privacy` redacts every user text before it
  leaves the server) and the demo AI in demo mode.

  * `available/1` says whether AI can be used right now (`:ok`, `{:unavailable, :not_configured}` or
    `{:unavailable, :budget_exhausted}`), so the page can disable the button and explain why.
  * `draft_reply/4` – a reply to the latest message of the user, in the language of the user, from the conversation so
    far. The draft is only text; the team member reads, edits and sends it.
  * `translate/4` – a faithful translation of one text into German or English.

  Operations in the usage statistics: `support_draft` and `translation`.
  """

  alias MetriOwl.AI.{BrandRules, OpenAI, Privacy, VocContext}
  alias MetriOwl.Reviews.App
  alias MetriOwl.{Tenancy, UserError}

  @max_history 20
  @max_message 2000

  @instructions """
  You write the replies of the support team of a mobile app to messages that users send from inside the app.
  Answer in the language of the user's latest message unless the human instruction asks for another language.
  Be friendly, concise and specific. Address the user's actual question.
  Never invent product behavior, bug fixes, release dates, refunds, account facts or roadmap commitments.
  Use only factual context explicitly supplied below. Respect forbidden claims and brand voice rules.
  Do not mention that AI was used. Return only the reply text, with no quotation marks or commentary.\
  """

  @doc "Whether the workspace can run AI calls right now."
  @spec available(String.t()) :: :ok | {:unavailable, :not_configured | :budget_exhausted}
  def available(tenant_id) do
    cond do
      not OpenAI.configured?(tenant_id) -> {:unavailable, :not_configured}
      MetriOwl.DemoMode.enabled?() -> :ok
      MetriOwl.AI.Budget.status(tenant_id).exceeded -> {:unavailable, :budget_exhausted}
      true -> :ok
    end
  end

  @doc """
  A reply draft. `messages`: `[%{author: "user" | "team" | "system", body: text}]` oldest first (internal notes must
  not be passed in). Options: `:instruction` (human hint), `:user_id`, `:app_version`. Returns `{:ok, %{body, model}}`
  or `{:error, %MetriOwl.UserError{}}`.
  """
  @spec draft_reply(String.t(), String.t(), [map()], keyword()) :: {:ok, map()} | {:error, UserError.t()}
  def draft_reply(tenant_id, app_id, messages, opts \\ []) do
    with {:ok, app} <- app(tenant_id, app_id),
         {:ok, latest} <- latest_user_message(messages) do
      redact = &Privacy.redact_text(tenant_id, &1)
      instruction = present(opts[:instruction])

      input =
        [
          "App: #{app.name}",
          present(app.bundle_id) && "Bundle ID: #{app.bundle_id}",
          present(opts[:app_version]) && "App version of the user: #{opts[:app_version]}",
          app_context(app),
          BrandRules.context(tenant_id, app.id),
          VocContext.known_issue_register(tenant_id, app.id, opts[:app_version]),
          "Conversation so far (oldest first):\n" <> transcript(messages, redact),
          "Latest user message: #{redact.(String.slice(latest, 0, @max_message))}",
          instruction && "Human instruction:\n#{redact.(instruction)}"
        ]
        |> Enum.filter(&(is_binary(&1) and &1 != ""))
        |> Enum.join("\n\n")

      with {:ok, %{text: text, model: model} = result} <-
             OpenAI.respond(
               tenant_id,
               "support_draft",
               %{model: nil, instructions: @instructions, input: input, max_output_tokens: 800},
               app_id: app.id,
               user_id: opts[:user_id]
             ),
           :ok <- OpenAI.complete(result),
           :ok <-
             OpenAI.non_empty(text, "Die KI hat einen leeren Entwurf geliefert.", "The AI returned an empty draft.") do
        {:ok, %{body: text, model: model}}
      end
    end
  end

  @doc """
  Translation of `text` into `target` (`"de"`, `"en"` or the English language name). Options: `:app_id`, `:user_id`.
  Returns `{:ok, %{body, language}}` or `{:error, %MetriOwl.UserError{}}`.
  """
  @spec translate(String.t(), String.t(), String.t(), keyword()) :: {:ok, map()} | {:error, UserError.t()}
  def translate(tenant_id, text, target, opts \\ []) do
    language = if target in ["en", "English"], do: "English", else: "German"
    source = text |> to_string() |> String.trim() |> String.slice(0, @max_message * 2)

    cond do
      source == "" ->
        {:error, UserError.new("Es gibt nichts zu übersetzen.", "There is nothing to translate.")}

      not OpenAI.configured?(tenant_id) ->
        {:error, UserError.new("OpenAI ist nicht eingerichtet.", "OpenAI is not configured.")}

      true ->
        instructions =
          "Translate the message of an app user faithfully into #{language}. Preserve the meaning and tone. Do not answer it and do not add commentary. Return only the translation."

        with {:ok, %{text: out} = result} <-
               OpenAI.respond(
                 tenant_id,
                 "translation",
                 %{
                   model: nil,
                   instructions: instructions,
                   input: Privacy.redact_text(tenant_id, source),
                   max_output_tokens: 1400
                 },
                 app_id: opts[:app_id],
                 user_id: opts[:user_id]
               ),
             :ok <- OpenAI.complete(result),
             :ok <-
               OpenAI.non_empty(
                 out,
                 "Die KI hat eine leere Übersetzung geliefert.",
                 "The AI returned an empty translation."
               ) do
          {:ok, %{body: out, language: if(language == "English", do: "en", else: "de")}}
        end
    end
  end

  # ------------------------------------------------------------------------------------------------ helpers

  defp app(tenant_id, app_id) do
    if OpenAI.configured?(tenant_id) do
      case Ash.get(App, app_id, Tenancy.system_opts(tenant_id, not_found_error?: false)) do
        {:ok, %App{} = app} -> {:ok, app}
        _ -> {:error, UserError.new("App nicht gefunden.", "App not found.")}
      end
    else
      {:error, UserError.new("OpenAI ist nicht eingerichtet.", "OpenAI is not configured.")}
    end
  end

  defp latest_user_message(messages) do
    messages
    |> Enum.reverse()
    |> Enum.find(&(&1.author == "user" and String.trim(&1.body) != ""))
    |> case do
      nil ->
        {:error,
         UserError.new("Die Konversation hat keine Nachricht mit Text.", "The conversation has no message with text.")}

      message ->
        {:ok, message.body}
    end
  end

  defp transcript(messages, redact) do
    messages
    |> Enum.filter(&(String.trim(&1.body) != ""))
    |> Enum.take(-@max_history)
    |> Enum.map_join("\n", fn message ->
      who = if message.author == "user", do: "User", else: "Team"
      "#{who}: #{redact.(String.slice(message.body, 0, @max_message))}"
    end)
  end

  defp app_context(app) do
    rows =
      [
        present(app.support_email) && "Support email: #{app.support_email}",
        present(app.support_url) && "Support URL: #{app.support_url}",
        present(app.tone) && "Preferred tone: #{app.tone}",
        present(app.addressing) && "Preferred form of address: #{app.addressing}",
        present(app.known_issues) && "Known issues / current factual notes:\n#{app.known_issues}",
        present(app.allowed_claims) && "Allowed factual claims:\n#{app.allowed_claims}",
        present(app.forbidden_claims) && "Forbidden claims / things that must not be stated:\n#{app.forbidden_claims}",
        present(app.ai_prompt) && "Additional app-specific context / rules:\n#{app.ai_prompt}"
      ]
      |> Enum.filter(&is_binary/1)

    if rows == [], do: "", else: "Structured app knowledge:\n" <> Enum.join(rows, "\n\n")
  end

  defp present(value) when value in [nil, "", false], do: nil
  defp present(value), do: value
end
