defmodule ReviewRelay.Fixtures.Notifications do
  @moduledoc "Test data and fakes of the Notifications area."

  alias ReviewRelay.Fixtures
  alias ReviewRelay.Notifications.{Notification, NotificationChannelPreference, NotificationPreference, SmtpSetting}

  @doc "Stores notification preferences for a user (system write)."
  def preferences_fixture(tenant, user, attrs \\ %{}) do
    Fixtures.create!(tenant, NotificationPreference, Map.merge(%{user_id: user.id}, Map.new(attrs)))
  end

  @doc "Sets one matrix cell."
  def matrix_cell(tenant, user, type, channel, enabled) do
    Fixtures.create!(tenant, NotificationChannelPreference, %{
      user_id: user.id,
      event_type: type,
      channel: channel,
      enabled: enabled
    })
  end

  def notification_fixture(tenant, user, attrs \\ %{}) do
    Fixtures.create!(
      tenant,
      Notification,
      Map.merge(
        %{
          user_id: user.id,
          type: "assigned",
          title: "Title",
          body: "Body",
          email_status: "skipped",
          push_status: "skipped",
          telegram_status: "skipped"
        },
        Map.new(attrs)
      )
    )
  end

  def smtp_fixture(tenant, attrs \\ %{}) do
    Fixtures.create!(
      tenant,
      SmtpSetting,
      Map.merge(
        %{id: 1, enabled: true, host: "smtp.example.com", port: 587, from_email: "noreply@example.com"},
        Map.new(attrs)
      )
    )
  end

  @doc "Installs the fake SMTP client for the current test (sends `{:smtp, op, payload, config}` to the test)."
  def fake_smtp(result \\ :ok) do
    Application.put_env(:reviewrelay, :smtp_client, ReviewRelay.Fixtures.Notifications.FakeSMTP)
    Application.put_env(:reviewrelay, :fake_smtp, %{pid: self(), result: result})
    ExUnit.Callbacks.on_exit(fn -> Application.delete_env(:reviewrelay, :smtp_client) end)
  end

  defmodule FakeSMTP do
    @moduledoc "SMTP client double: reports every call to the test process."

    def deliver(email, config), do: reply(:deliver, email, config)
    def verify(config), do: reply(:verify, nil, config)

    defp reply(op, payload, config) do
      %{pid: pid, result: result} = Application.fetch_env!(:reviewrelay, :fake_smtp)
      send(pid, {:smtp, op, payload, config})
      result
    end
  end
end
