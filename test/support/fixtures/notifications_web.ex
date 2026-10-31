defmodule ReviewRelay.Fixtures.NotificationsWeb do
  @moduledoc "Helpers for the Notifications page/controller tests: step-up fake and form params."

  @doc "Routes `ReviewRelay.Auth.StepUp.verify/3` to a fake that accepts `password` (cleared on exit)."
  def fake_step_up(password \\ "correct-password") do
    Application.put_env(:reviewrelay, :notifications_web_step_up, password)
    ReviewRelay.Notifications.Ext.put_override(ReviewRelay.Auth.StepUp, __MODULE__.FakeStepUp)

    ExUnit.Callbacks.on_exit(fn ->
      ReviewRelay.Notifications.Ext.clear_overrides()
      Application.delete_env(:reviewrelay, :notifications_web_step_up)
    end)
  end

  @doc "Valid personal-settings form params (all channels off except web, every matrix cell on)."
  def settings_params(user, overrides \\ %{}) do
    matrix =
      for type <- ReviewRelay.Notifications.Preferences.types(),
          channel <- ReviewRelay.Notifications.Preferences.channels(),
          into: %{},
          do: {"matrix_#{type}_#{channel}", "1"}

    %{
      "email" => user.email,
      "webEnabled" => "1",
      "newReviewMaxRating" => "5",
      "digestHour" => "8",
      "timezone" => "Europe/Vienna",
      "quietStart" => "22:00",
      "quietEnd" => "07:00",
      "pushEnabledPresent" => "1"
    }
    |> Map.merge(matrix)
    |> Map.merge(overrides)
  end

  defmodule FakeStepUp do
    @moduledoc false
    def active?(_actor), do: false

    def verify(_actor, %{"stepUpPassword" => password}, _ip) do
      if password == Application.get_env(:reviewrelay, :notifications_web_step_up),
        do: :ok,
        else: {:error, ReviewRelay.UserError.new("Falsch.", "Wrong.")}
    end
  end
end
