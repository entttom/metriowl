defmodule ReviewRelay.Auth.PasswordChange do
  @moduledoc """
  Self-service password change (`src/lib/password-change.ts`). The current password is checked through the
  throttled step-up, so it cannot be brute-forced with a stolen session. The session version digest includes the
  password hash, so every existing session of the account ends; the caller re-issues its own session cookie.
  """

  alias ReviewRelay.Accounts.User
  alias ReviewRelay.Auth.{Passwords, ServerAdmins, StepUp}
  alias ReviewRelay.{Tenancy, UserError}

  @tenant_min 10
  @server_min 12
  @max 1024

  def tenant_min_length, do: @tenant_min
  def server_min_length, do: @server_min
  def max_length, do: @max

  @type input :: %{current_password: String.t(), new_password: String.t(), confirm_password: String.t()}
  @type failure :: :too_short | :too_long | :mismatch | :unchanged | :current_invalid | :demo_mode

  @spec change_tenant(String.t(), String.t(), input(), String.t() | nil) :: :ok | {:error, failure()}
  def change_tenant(tenant_id, user_id, input, client_ip \\ nil) do
    with :ok <- demo_guard(),
         :ok <- policy(input, @tenant_min),
         true <- StepUp.tenant_password_ok?(tenant_id, user_id, input.current_password, client_ip) || :current_invalid,
         {:ok, %User{enabled: true} = user} <- Ash.get(User, user_id, Tenancy.system_opts(tenant_id)),
         {:ok, _} <-
           user
           |> Ash.Changeset.for_update(:update_security, %{password_hash: Passwords.hash(input.new_password)})
           |> Ash.update(Tenancy.system_opts(tenant_id)) do
      :ok
    else
      {:error, reason} when is_atom(reason) -> {:error, reason}
      :current_invalid -> {:error, :current_invalid}
      _ -> {:error, :current_invalid}
    end
  end

  @spec change_server(String.t(), input(), String.t() | nil) :: :ok | {:error, failure()}
  def change_server(admin_id, input, client_ip \\ nil) do
    with :ok <- demo_guard(),
         :ok <- policy(input, @server_min),
         true <- StepUp.server_password_ok?(admin_id, input.current_password, client_ip) || :current_invalid,
         %{enabled: true} = admin <- ServerAdmins.get(admin_id),
         {:ok, _} <-
           admin
           |> Ash.Changeset.for_update(:update_security, %{password_hash: Passwords.hash(input.new_password)})
           |> Ash.update(actor: ReviewRelay.Actor.system()) do
      :ok
    else
      {:error, reason} when is_atom(reason) -> {:error, reason}
      _ -> {:error, :current_invalid}
    end
  end

  # Demo mode: the shared demo accounts keep their passwords (`ReviewRelay.DemoMode`).
  defp demo_guard do
    case ReviewRelay.DemoMode.guard(:password_change) do
      :ok -> :ok
      {:error, _} -> {:error, :demo_mode}
    end
  end

  defp policy(input, min) do
    new = input.new_password

    cond do
      String.length(new) < min -> {:error, :too_short}
      String.length(new) > @max -> {:error, :too_long}
      new != input.confirm_password -> {:error, :mismatch}
      new == input.current_password -> {:error, :unchanged}
      true -> :ok
    end
  end

  @doc "`{error, detail | nil}` texts for a failure."
  def error(:demo_mode, _min), do: ReviewRelay.DemoMode.refused_pair(:password_change)

  def error(:too_short, min),
    do:
      {UserError.new("Das neue Passwort ist zu kurz.", "The new password is too short."),
       UserError.new("Bitte mindestens #{min} Zeichen verwenden.", "Please use at least #{min} characters.")}

  def error(:too_long, _min),
    do:
      {UserError.new("Das neue Passwort ist zu lang.", "The new password is too long."),
       UserError.new("Höchstens #{@max} Zeichen.", "At most #{@max} characters.")}

  def error(:mismatch, _min),
    do:
      {UserError.new("Die beiden neuen Passwörter stimmen nicht überein.", "The two new passwords do not match."), nil}

  def error(:unchanged, _min),
    do:
      {UserError.new(
         "Das neue Passwort muss sich vom aktuellen unterscheiden.",
         "The new password must differ from the current one."
       ), nil}

  def error(_, _min),
    do:
      {UserError.new("Das aktuelle Passwort ist nicht korrekt.", "The current password is incorrect."),
       UserError.new(
         "Nach zu vielen Fehlversuchen wird das Konto vorübergehend gesperrt.",
         "After too many failed attempts the account is temporarily locked."
       )}
end
