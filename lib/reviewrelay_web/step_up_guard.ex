defmodule ReviewRelayWeb.StepUpGuard do
  @moduledoc """
  Step-up for LiveView actions that set outbound destinations or credentials, or change the server (security review
  finding 4): webhooks, SMTP, Telegram, Slack/Teams channels and user links, store credentials (App Store Connect,
  Google Play), the OpenAI key, the GitHub App, and on the server tenant create/enable/disable and runtime settings.

  Tenant admins pass inside their 10-minute window or with the inline `stepUpPassword` / `stepUpCode` fields
  (`ReviewRelayWeb.SecurityComponents.step_up_fields/1`, which opens the window); server administrators confirm every
  action. Always goes through `ReviewRelay.Auth.StepUp.verify/3`, which also re-checks the stored role.

      def handle_event("save", params, socket) do
        StepUpGuard.run(socket, params, fn socket -> ... {:noreply, socket} end)
      end

  `assign_state/1` sets `:step_up_active` for the forms (`<.step_up_fields active={@step_up_active} …/>`).
  """

  alias ReviewRelay.Auth.StepUp
  alias ReviewRelay.UserError

  @doc "Assigns `:step_up_active` (window state of the current session)."
  def assign_state(socket),
    do: Phoenix.Component.assign(socket, :step_up_active, StepUp.active?(socket.assigns[:current_actor]))

  @doc "Runs `fun.(socket)` after a successful step-up, otherwise answers with the step-up error flash."
  def run(socket, params, fun) when is_function(fun, 1) do
    case check(socket, params) do
      :ok -> fun.(assign_state(socket))
      {:error, socket} -> {:noreply, socket}
    end
  end

  @doc "`:ok` or `{:error, socket_with_error_flash}`."
  def check(socket, params) do
    actor = socket.assigns.current_actor
    ip = ReviewRelayWeb.AuthLive.Helpers.client_ip(socket)

    case ReviewRelayWeb.SettingsLive.Helpers.require_step_up(actor, params || %{}, ip) do
      :ok ->
        :ok

      {:error, %UserError{} = error} ->
        locale = socket.assigns[:locale] || "de"
        detail = StepUp.detail(error)

        # Re-read the window: when it expired since mount, the forms must show the password/code fields again.
        {:error,
         socket
         |> assign_state()
         |> Phoenix.LiveView.put_flash(:error, %{
           message: UserError.localized(error, locale),
           detail: detail && UserError.localized(detail, locale)
         })}
    end
  end
end
