defmodule RevadraWeb.SettingsLive.Helpers do
  @moduledoc "Shared helpers of the settings LiveViews: client IP at mount, inline step-up (`requireStepUpOrInline`)."

  alias Revadra.UserError

  @doc "Client IP of the LiveView connection (nil on the static render)."
  def client_ip(socket) do
    if Phoenix.LiveView.connected?(socket) do
      headers = Phoenix.LiveView.get_connect_info(socket, :x_headers) || []
      peer = Phoenix.LiveView.get_connect_info(socket, :peer_data)
      Revadra.Auth.ClientIP.from_headers(headers, peer && :inet.ntoa(peer.address) |> to_string())
    end
  rescue
    _ -> nil
  end

  @doc "Step-up window active?"
  def step_up_active?(actor), do: Revadra.Settings.Contracts.step_up_active?(actor)

  @doc """
  Passes inside the step-up window; otherwise verifies the inline `stepUpPassword` / `stepUpCode` fields
  (`Revadra.Auth.StepUp.verify/3` opens the window). Returns `:ok` or `{:error, %UserError{}}`.
  """
  def require_step_up(actor, params, client_ip) do
    password = to_string(params["stepUpPassword"] || "")
    code = String.trim(to_string(params["stepUpCode"] || ""))

    cond do
      step_up_active?(actor) ->
        :ok

      password == "" and code == "" ->
        {:error,
         UserError.new(
           "Bitte bestätige diese Aktion mit deinem Passwort oder 2FA-Code.",
           "Please confirm this action with your password or 2FA code."
         )}

      true ->
        case Revadra.Settings.Contracts.step_up_verify(actor, %{"stepUpPassword" => password, "stepUpCode" => code}, client_ip) do
          :ok -> :ok
          {:error, _} -> {:error, UserError.new("Passwort oder 2FA-Code ist nicht korrekt.", "The password or 2FA code is incorrect.")}
        end
    end
  end

  @doc "Checkbox value of a form (1/on/true)."
  def checked?(params, key), do: params[key] in ["1", "on", "true"]
end
