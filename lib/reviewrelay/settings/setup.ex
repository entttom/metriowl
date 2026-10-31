defmodule ReviewRelay.Settings.Setup do
  @moduledoc """
  First-run setup (port of `src/app/api/setup/route.ts`): creates the first server administrator atomically
  (count check and insert under one advisory lock in one transaction), stores the poll interval and writes
  `server_admin.bootstrap_created` to the control audit log.
  """

  alias ReviewRelay.Control.ServerAdmin
  alias ReviewRelay.UserError

  @system [actor: ReviewRelay.Actor.system()]

  @doc "True while no server administrator exists."
  def required? do
    Ash.count!(ServerAdmin, @system) == 0
  end

  @doc """
  Optional bootstrap token (security review finding 13): when `REVIEWRELAY_SETUP_TOKEN` is set, the first-run form
  must carry the same value (`setupToken`), so nobody who merely reaches a fresh installation can claim it.
  """
  def token_required?, do: is_binary(ReviewRelay.Env.app_env("SETUP_TOKEN"))

  @doc "True when no token is configured or the supplied one matches (constant time)."
  def token_valid?(supplied) do
    case ReviewRelay.Env.app_env("SETUP_TOKEN") do
      nil -> true
      expected -> ReviewRelay.Crypto.secure_compare(String.trim(expected), String.trim(to_string(supplied || "")))
    end
  end

  @doc """
  Validates and creates the server admin. `params` (string keys as posted): `locale`, `displayName`, `email`,
  `password`, `passwordConfirm`, `pollIntervalSeconds`. Returns `{:ok, admin, locale}`,
  `{:error, :already_completed}` or `{:error, %UserError{}, locale}`.
  """
  def bootstrap(params) do
    locale = if params["locale"] == "en", do: "en", else: "de"
    display_name = String.trim(to_string(params["displayName"] || "Server Administrator"))
    email = params["email"] |> to_string() |> String.trim() |> String.downcase()
    password = to_string(params["password"] || "")
    confirm = to_string(params["passwordConfirm"] || "")
    poll = parse_poll(params["pollIntervalSeconds"])

    with :ok <- validate(display_name, email, password, confirm, poll, locale),
         hash = ReviewRelay.Auth.Passwords.hash(password),
         {:ok, admin} <- insert_first_admin(display_name, email, hash) do
      poll = round(poll)
      ReviewRelay.RuntimeConfig.save_poll_interval(poll)

      ReviewRelay.ControlAudit.log("server_admin.bootstrap_created",
        server_admin_id: admin.id,
        detail: %{email: email, pollIntervalSeconds: poll, locale: locale}
      )

      {:ok, admin, locale}
    end
  end

  defp parse_poll(nil), do: 300
  defp parse_poll(""), do: 300

  defp parse_poll(value) do
    case Float.parse(to_string(value)) do
      {number, ""} -> number
      _ -> :invalid
    end
  end

  defp validate(display_name, email, password, confirm, poll, locale) do
    error =
      cond do
        display_name == "" or String.length(display_name) > 100 ->
          UserError.new("Bitte einen gültigen Anzeigenamen eingeben.", "Please enter a valid display name.")

        email == "" or String.length(email) > 254 or not Regex.match?(~r/^\S+@\S+\.\S+$/, email) ->
          UserError.new("Bitte eine gültige E-Mail-Adresse eingeben.", "Please enter a valid email address.")

        String.length(password) < 12 or String.length(password) > 1024 ->
          UserError.new(
            "Das Server-Administrator-Passwort muss zwischen 12 und 1024 Zeichen lang sein.",
            "The server administrator password must be between 12 and 1024 characters long."
          )

        password != confirm ->
          UserError.new("Die beiden Passwörter stimmen nicht überein.", "The two passwords do not match.")

        poll == :invalid or poll < 60 or poll > 86_400 ->
          UserError.new(
            "Das Polling-Intervall muss zwischen 60 und 86400 Sekunden liegen.",
            "The polling interval must be between 60 and 86400 seconds."
          )

        true ->
          nil
      end

    if error, do: {:error, error, locale}, else: :ok
  end

  defp insert_first_admin(display_name, email, hash) do
    ReviewRelay.KeyLock.with_lock("server-setup", fn ->
      if Ash.count!(ServerAdmin, @system) != 0 do
        {:error, :already_completed}
      else
        ServerAdmin
        |> Ash.Changeset.for_create(:create, %{
          username: username_from_email(email),
          display_name: display_name,
          email: email,
          password_hash: hash,
          enabled: true,
          totp_enabled: false
        })
        |> Ash.create(@system)
      end
    end)
  end

  def username_from_email(email) do
    email
    |> String.split("@")
    |> hd()
    |> String.downcase()
    |> String.replace(~r/[^a-z0-9._-]+/, "-")
    |> String.replace(~r/^-+|-+$/, "")
    |> String.slice(0, 40)
    |> case do
      "" -> "serveradmin"
      name -> name
    end
  end
end
