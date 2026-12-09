defmodule MetriOwl.Support.ReplyHelpers do
  @moduledoc """
  Helpers of the reply composer: response templates, an AI draft and translation. Everything is text for the editor
  to read and change; nothing is sent from here.

  * `templates/2` – the enabled text templates of the app (`MetriOwl.Reviews.Templates`), rendered with `{{app}}`,
    `{{support_email}}`, `{{support_url}}` (`{{reviewer}}` and `{{rating}}` are empty in a conversation).
  * `ai_status/1` – `:ok`, or the reason AI cannot be used (`:not_configured`, `:budget_exhausted`) so the page can
    disable the button and say why.
  * `draft/3` – AI draft from the conversation so far (internal notes are never sent to the AI, user texts are
    redacted by the privacy settings of the workspace, the budget applies): interface `MetriOwl.AI.SupportDrafts`.
  * `translate/4` – translation of a text into German or English.

  The AI calls need the editor role and access to the conversation's app.
  """

  alias MetriOwl.{Actor, UserError}
  alias MetriOwl.AI.SupportDrafts
  alias MetriOwl.Reviews.{App, Templates}
  alias MetriOwl.Support.Inbox
  alias MetriOwl.Tenancy

  @doc "Enabled text templates of the app as `%{id, name, body}` (body with the variables filled in)."
  @spec templates(Actor.t(), String.t()) :: [map()]
  def templates(%Actor{} = actor, app_id) do
    case Ash.get(App, app_id, Keyword.put(Tenancy.opts(actor), :not_found_error?, false)) do
      {:ok, %App{} = app} ->
        for template <- Templates.for_app(actor.tenant_id, app.id), template.kind == "text" do
          %{
            id: template.id,
            name: template.name,
            body: Templates.render_body(template.body, %{reviewer_nickname: nil, rating: ""}, app)
          }
        end

      _ ->
        []
    end
  end

  @doc "Whether AI can be used: `:ok` or `{:unavailable, reason}`."
  @spec ai_status(String.t()) :: :ok | {:unavailable, :not_configured | :budget_exhausted}
  def ai_status(tenant_id), do: SupportDrafts.available(tenant_id)

  @doc "AI draft for the conversation (an id the actor can see). `opts`: `:instruction`."
  @spec draft(Actor.t(), String.t(), keyword()) :: {:ok, String.t()} | {:error, UserError.t()}
  def draft(%Actor{} = actor, conversation_id, opts \\ []) do
    with :ok <- editor(actor),
         {:ok, %{conversation: conversation, messages: messages}} <- load(actor, conversation_id),
         {:ok, %{body: body}} <-
           SupportDrafts.draft_reply(actor.tenant_id, conversation.app_id, transcript(messages),
             instruction: opts[:instruction],
             user_id: actor.user_id,
             app_version: version(messages)
           ) do
      {:ok, body}
    end
  end

  @doc "Translation of `text` into `target` (German or English) for a conversation the actor can see."
  @spec translate(Actor.t(), String.t(), String.t(), String.t()) :: {:ok, String.t()} | {:error, UserError.t()}
  def translate(%Actor{} = actor, conversation_id, text, target) do
    with :ok <- editor(actor),
         {:ok, %{conversation: conversation}} <- load(actor, conversation_id),
         {:ok, %{body: body}} <-
           SupportDrafts.translate(actor.tenant_id, text, target, app_id: conversation.app_id, user_id: actor.user_id) do
      {:ok, body}
    end
  end

  defp load(actor, id) do
    case Inbox.get(actor, id) do
      {:ok, data} -> {:ok, data}
      {:error, :not_found} -> {:error, UserError.new("Konversation nicht gefunden.", "Conversation not found.")}
    end
  end

  # Internal notes and system messages are not part of what the AI sees.
  defp transcript(messages) do
    for %{message: message} <- messages, not message.internal, message.author_kind in ["user", "team"] do
      %{author: message.author_kind, body: message.body}
    end
  end

  defp version(messages) do
    Enum.find_value(Enum.reverse(messages), fn %{message: message} -> message.diagnostics["app_version"] end)
  end

  defp editor(actor) do
    if Actor.editor?(actor),
      do: :ok,
      else: {:error, UserError.new("Dafür ist die Rolle Editor nötig.", "This needs the editor role.")}
  end
end
