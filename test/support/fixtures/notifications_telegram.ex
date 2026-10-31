defmodule ReviewRelay.Fixtures.NotificationsTelegram do
  @moduledoc "Telegram bots/targets, a Bot API double and fakes of other areas' contract modules for Telegram tests."

  alias ReviewRelay.Fixtures
  alias ReviewRelay.Notifications.{TelegramBot, TelegramTarget}

  @token "123456:ABCDEFGHIJKLMNOPQRSTUVWXYZ"

  def token, do: @token

  def bot_fixture(tenant, attrs \\ %{}) do
    attrs = Map.new(attrs)
    token = Map.get(attrs, :token, @token)

    Fixtures.create!(
      tenant,
      TelegramBot,
      Map.merge(
        %{
          name: "Bot #{Fixtures.unique()}",
          username: "reviewrelay_test_bot",
          token_encrypted: ReviewRelay.Crypto.encrypt_secret(tenant.id, token),
          webhook_secret_encrypted: ReviewRelay.Crypto.encrypt_secret(tenant.id, "secret"),
          enabled: true
        },
        Map.delete(attrs, :token)
      )
    )
  end

  def target_fixture(tenant, bot, attrs \\ %{}) do
    Fixtures.create!(
      tenant,
      TelegramTarget,
      Map.merge(%{bot_id: bot.id, name: "Team", chat_id: "-100#{Fixtures.unique()}", enabled: true}, Map.new(attrs))
    )
  end

  @doc """
  Stubs the Telegram Bot API. Every call is reported to `pid` as `{:telegram, method, payload}`. `responder` may
  return `{status, json_map}` for a method to override the default success answer.
  """
  def stub_telegram(pid \\ self(), responder \\ fn _method, _payload -> :default end) do
    counter = :counters.new(1, [])

    Req.Test.stub(ReviewRelay.ExternalHTTP, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      method = conn.request_path |> String.split("/") |> List.last()
      payload = if body == "", do: %{}, else: Jason.decode!(body)
      send(pid, {:telegram, method, payload})

      {status, json} =
        case responder.(method, payload) do
          :default -> {200, default_answer(method, payload, counter)}
          other -> other
        end

      conn |> Plug.Conn.put_resp_content_type("application/json") |> Plug.Conn.send_resp(status, Jason.encode!(json))
    end)
  end

  defp default_answer(method, payload, counter) when method in ["sendMessage", "editMessageText"] do
    :counters.add(counter, 1, 1)

    %{
      "ok" => true,
      "result" => %{"message_id" => 1000 + :counters.get(counter, 1), "chat" => %{"id" => payload["chat_id"]}}
    }
  end

  defp default_answer("getUpdates", _payload, _counter), do: %{"ok" => true, "result" => []}
  defp default_answer("getMe", _payload, _counter), do: %{"ok" => true, "result" => %{"id" => 1, "username" => "bot"}}
  defp default_answer(_method, _payload, _counter), do: %{"ok" => true, "result" => true}

  @doc "Builds a callback update."
  def callback_update(chat_id, from_id, data, opts \\ []) do
    %{
      "update_id" => Keyword.get(opts, :update_id, 1),
      "callback_query" => %{
        "id" => "cb-#{Fixtures.unique()}",
        "data" => data,
        "from" => %{"id" => from_id, "language_code" => Keyword.get(opts, :lang, "de")},
        "message" => %{"message_id" => Keyword.get(opts, :message_id, 77), "chat" => %{"id" => chat_id}, "text" => "x"}
      }
    }
  end

  @doc "Builds a text message update."
  def message_update(chat_id, from_id, text, opts \\ []) do
    message = %{
      "message_id" => Fixtures.unique(),
      "text" => text,
      "chat" => %{"id" => chat_id},
      "from" => %{"id" => from_id, "language_code" => Keyword.get(opts, :lang, "de")}
    }

    message =
      case opts[:reply_to] do
        nil -> message
        id -> Map.put(message, "reply_to_message", %{"message_id" => id})
      end

    %{"update_id" => Keyword.get(opts, :update_id, 1), "message" => message}
  end

  @doc "Installs the fake contract modules (and clears them on exit). `config` keys: :gate, :stale, :publish."
  def fake_contracts(config \\ %{}) do
    Application.put_env(:reviewrelay, :telegram_test_fakes, Map.merge(%{pid: self(), gate: "pass", stale: nil}, config))

    for {module, fake} <- [
          {ReviewRelay.AI.Drafts, __MODULE__.FakeDrafts},
          {ReviewRelay.Reviews.Publishing, __MODULE__.FakePublishing},
          {ReviewRelay.Reviews.QualityGate, __MODULE__.FakeQualityGate},
          {ReviewRelay.Reviews.Collaboration, __MODULE__.FakeCollaboration},
          {ReviewRelay.Reviews.Poller, __MODULE__.FakePoller},
          {ReviewRelay.AI.OpenAI, __MODULE__.FakeOpenAI}
        ],
        do: ReviewRelay.Notifications.Ext.put_override(module, fake)

    ExUnit.Callbacks.on_exit(fn ->
      ReviewRelay.Notifications.Ext.clear_overrides()
      Application.delete_env(:reviewrelay, :telegram_test_fakes)
    end)
  end

  def fake_config, do: Application.fetch_env!(:reviewrelay, :telegram_test_fakes)

  defmodule FakeDrafts do
    @moduledoc false
    alias ReviewRelay.Fixtures.NotificationsTelegram, as: Fakes

    def generate(_tenant_id, review, opts) do
      send(Fakes.fake_config().pid, {:generate, review.id, opts})
      {:ok, %{body: "KI-Antwort für #{review.id}", model: "test-model"}}
    end

    def translate_review(_tenant_id, _review, language), do: {:ok, %{title: "T", body: "Übersetzt", language: language}}
    def store_draft_explanation(_tenant_id, _draft), do: :ok
  end

  defmodule FakePublishing do
    @moduledoc false
    alias ReviewRelay.Fixtures.NotificationsTelegram, as: Fakes

    # Same result shape as `ReviewRelay.Reviews.Publishing.publish_draft/5`: `state` is the review status,
    # `store_state` the store's response state.
    def publish_draft(_tenant_id, actor, review_id, draft_id, opts) do
      send(Fakes.fake_config().pid, {:publish, actor, review_id, draft_id, opts})

      Map.get(
        Fakes.fake_config(),
        :publish,
        {:ok, %{state: "published", store_state: "PUBLISHED", response_id: "resp-1"}}
      )
    end

    # `ReviewRelay.Reviews.Publishing.publish/5` (feedback shape).
    def publish(_tenant_id, actor, review_id, draft_id, opts) do
      send(Fakes.fake_config().pid, {:publish, actor, review_id, draft_id, opts})

      Map.get(
        Fakes.fake_config(),
        :publish_feedback,
        ReviewRelay.Reviews.Feedback.ok(
          {"Antwort Version 2 wurde veröffentlicht.", "Response version 2 was published."},
          data: %{state: "published", store_state: "PUBLISHED", response_id: "resp-1"}
        )
      )
    end
  end

  defmodule FakeQualityGate do
    @moduledoc false
    alias ReviewRelay.Fixtures.NotificationsTelegram, as: Fakes

    def run(_tenant_id, _review, _draft, _opts),
      do:
        {:ok,
         %{
           id: "gate-1",
           status: Fakes.fake_config().gate,
           issues: [%{message: "Hinweis"}]
         }}
  end

  defmodule FakeCollaboration do
    @moduledoc false
    alias ReviewRelay.Fixtures.NotificationsTelegram, as: Fakes
    def draft_stale_reason(_tenant_id, _review, _draft), do: Fakes.fake_config().stale
    def next_draft_version(_tenant_id, _review_id), do: 1
    def user_can_work_on_review?(_tenant_id, _user, _review), do: true
  end

  defmodule FakePoller do
    @moduledoc false
    alias ReviewRelay.Fixtures.NotificationsTelegram, as: Fakes

    def poll_tenant(tenant_id, _opts) do
      send(Fakes.fake_config().pid, {:poll_tenant, tenant_id})
      {:ok, %{}}
    end
  end

  defmodule FakeOpenAI do
    @moduledoc false

    def respond(_tenant_id, operation, _params, _opts),
      do: {:ok, %{text: "Demo #{operation}", model: "test-model", usage: %{}}}
  end
end
