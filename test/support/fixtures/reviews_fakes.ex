defmodule Revadra.ReviewsFakes do
  @moduledoc """
  Stand-ins for contracts of other areas that are still stubs in the Reviews worktree. Tests install them with
  `Revadra.ReviewsFakes.install/1` (they are resolved through `Revadra.Reviews.Deps`).
  """

  defmodule Drafts do
    @moduledoc false
    def generate(_tenant_id, _review, opts), do: {:ok, %{body: "KI-Antwort: " <> (opts[:instruction] || "Danke!"), model: "fake"}}
    def translate_review(_tenant_id, _review, target), do: {:ok, %{title: nil, body: "Übersetzt", language: target}}
    def classify(_tenant_id, _review), do: {:ok, Process.get(:fake_classify, [])}
    def store_draft_explanation(_tenant_id, _draft), do: :ok
  end

  defmodule OpenAI do
    @moduledoc false
    def respond(_tenant_id, "quality_gate", _params, _opts) do
      {:ok, %{text: Process.get(:fake_gate_json, ~s({"status":"pass","issues":[]})), model: "fake-model", usage: %{}}}
    end

    def configured?(_tenant_id), do: true
  end

  defmodule Notifications do
    @moduledoc false
    def notify_user(_tenant_id, user_id, type, opts) do
      send(self(), {:notify_user, user_id, type, opts})
      :ok
    end
    def notify_mentions(_tenant_id, _review, note, _author) do
      send(self(), {:notify_mentions, note.body})
      :ok
    end
    def notify_assignment(_tenant_id, review, assignee_id, _actor) do
      send(self(), {:notify_assignment, review.id, assignee_id})
      :ok
    end
    def notify_approval_required(_tenant_id, review, _draft, _user) do
      send(self(), {:approval_required, review.id})
      :ok
    end
    def notify_draft_ready(_tenant_id, review, _draft) do
      send(self(), {:draft_ready, review.id})
      :ok
    end
  end

  defmodule Delivery do
    @moduledoc false
    def notify_new_review(_tenant_id, review) do
      send(self(), {:new_review, review.id})
      :ok
    end
  end

  defmodule ApprovalRequired do
    @moduledoc false
    def decide(_tenant_id, _review, _draft, role),
      do: %{required: role != "admin", policy_id: nil, reason: "Testregel"}
  end

  def install(overrides \\ []) do
    defaults = [ai_drafts: Drafts, openai: OpenAI, notifications: Notifications, delivery: Delivery]
    Application.put_env(:revadra, Revadra.Reviews.Deps, Keyword.merge(defaults, overrides))
    ExUnit.Callbacks.on_exit(fn -> Application.delete_env(:revadra, Revadra.Reviews.Deps) end)
    :ok
  end
end
