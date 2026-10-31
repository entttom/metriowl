defmodule Revadra.Auth.StepUp do
  @moduledoc """
  Step-up (sudo mode) before critical actions (owner: Auth, port of src/lib/security-step-up.ts).

  Contract stub created by the foundation (phase 1). The owning area replaces the bodies; other areas only call
  the documented functions.
  """

  @doc "True while the session (jti) has a valid 10-minute step-up window."
  def active?(_actor), do: false

  @doc ~S"""
  Verifies `%{"stepUpPassword" => …, "stepUpCode" => …}` for the actor and opens the window. Returns `:ok` or `{:error, %Revadra.UserError{}}`.
  """
  def verify(_actor, _params, _client_ip),
    do: {:error, Revadra.UserError.new("Bestätigung erforderlich.", "Confirmation required.")}
end
