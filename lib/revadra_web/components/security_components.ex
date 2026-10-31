defmodule RevadraWeb.SecurityComponents do
  @moduledoc """
  Security UI pieces shared across pages (owner: Auth). `step_up_fields/1` renders the inline password / 2FA
  fields of StepUpFields.tsx; they are hidden while the actor's step-up window is active.
  """
  use Phoenix.Component

  import RevadraWeb.I18n, only: [tr: 3]

  attr :actor, :any, required: true
  attr :locale, :string, default: "de"
  attr :variant, :string, default: "adm"

  def step_up_fields(assigns) do
    assigns = assign(assigns, :active, Revadra.Auth.StepUp.active?(assigns.actor))

    ~H"""
    <fieldset :if={!@active} class="admStepUp">
      <legend>{tr(@locale, "Zur Bestätigung", "To confirm")}</legend>
      <label class="admField">
        <span class="admLabel">{tr(@locale, "Aktuelles Passwort", "Current password")}</span>
        <input type="password" name="stepUpPassword" autocomplete="current-password" />
      </label>
      <label class="admField">
        <span class="admLabel">{tr(@locale, "oder 2FA-Code", "or 2FA code")}</span>
        <input type="text" name="stepUpCode" inputmode="numeric" autocomplete="one-time-code" maxlength="128" />
      </label>
    </fieldset>
    """
  end
end
