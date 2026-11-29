defmodule MetriOwl.Notifications.SmtpSettings do
  @moduledoc """
  Workspace SMTP settings (admin; port of src/app/api/notifications/smtp/route.ts and test-email/route.ts).

  * The host must pass `MetriOwl.ExternalHTTP.validate_external_network_host/2` (no private/internal targets).
  * Ports 25, 465, 587 and 2525 only, unless the operator sets `ALLOW_CUSTOM_SMTP_PORTS=1`.
  * The password is stored encrypted; a blank field keeps it, `clearPassword` removes it.

  Results are `{:ok, message, detail}` / `{:error, message, detail}` with bilingual `%MetriOwl.UserError{}` texts.
  """

  alias MetriOwl.{Actor, Tenancy, UserError}
  alias MetriOwl.Notifications.{Mailer, SmtpSetting}

  @email ~r/^[^\s@]+@[^\s@]+\.[^\s@]+$/
  @default_ports [25, 465, 587, 2525]

  defp err(de, en, detail \\ nil), do: {:error, UserError.new(de, en), detail}

  @doc "Saves the SMTP settings from form params (`enabled`, `host`, `port`, `secure`, `username`, `password`, …)."
  def save(%Actor{tenant_id: tenant_id} = actor, params) do
    params = Map.new(params, fn {k, v} -> {to_string(k), v} end)
    host_input = text(params, "host")
    port = parse_port(params["port"])
    username = params |> text("username") |> String.slice(0, 500) |> blank_nil()
    password = to_string(params["password"] || "")
    clear_password = password == "" and params["clearPassword"] == "1"
    from_name = params |> text("fromName") |> String.slice(0, 200) |> blank_default("MetriOwl")
    from_email = params |> text("fromEmail") |> String.downcase()
    base_url = params |> text("baseUrl") |> String.replace(~r/\/$/, "") |> blank_nil()

    with {:ok, host} <- validate_host(host_input),
         :ok <- validate_port(port),
         :ok <- validate_from(from_email),
         :ok <- validate_base_url(base_url) do
      existing = Mailer.settings(tenant_id)

      password_encrypted =
        cond do
          password != "" -> MetriOwl.Crypto.encrypt_secret(tenant_id, password)
          clear_password -> nil
          existing -> existing.password_encrypted
          true -> nil
        end

      values = %{
        enabled: params["enabled"] == "1",
        host: host,
        port: port,
        secure: params["secure"] == "1",
        username: username,
        password_encrypted: password_encrypted,
        from_name: from_name,
        from_email: from_email,
        base_url: base_url
      }

      result =
        if existing,
          do: existing |> Ash.Changeset.for_update(:edit, values) |> Ash.update(Tenancy.opts(actor)),
          else:
            SmtpSetting |> Ash.Changeset.for_create(:save, Map.put(values, :id, 1)) |> Ash.create(Tenancy.opts(actor))

      case result do
        {:ok, _} ->
          had_password = existing != nil and existing.password_encrypted not in [nil, ""]

          MetriOwl.Audit.log(tenant_id, "notifications.smtp_updated",
            entity_type: "smtp",
            entity_id: "1",
            actor: actor,
            detail: %{
              enabled: values.enabled,
              host: host,
              port: port,
              secure: values.secure,
              username: username != nil,
              passwordChanged: password != "",
              passwordCleared: clear_password and had_password,
              fromName: from_name,
              fromEmail: from_email,
              baseUrl: base_url
            }
          )

          {:ok, UserError.new("SMTP-Einstellungen wurden gespeichert.", "SMTP settings saved."),
           saved_detail(password, clear_password, had_password)}

        {:error, _} ->
          err("Die Datenbankoperation ist fehlgeschlagen.", "The database operation failed.")
      end
    end
  end

  defp saved_detail(password, _clear, _had) when password != "",
    do: UserError.new("Das SMTP-Passwort wurde verschlüsselt gespeichert.", "The SMTP password was stored encrypted.")

  defp saved_detail(_password, true, true),
    do: UserError.new("Das gespeicherte SMTP-Passwort wurde entfernt.", "The stored SMTP password was removed.")

  defp saved_detail(_password, _clear, true),
    do: UserError.new("Das vorhandene SMTP-Passwort wurde beibehalten.", "The existing SMTP password was kept.")

  defp saved_detail(_password, _clear, _had), do: nil

  defp validate_host(host) do
    case MetriOwl.ExternalHTTP.validate_external_network_host(host, "SMTP-Server") do
      {:ok, host} -> {:ok, host}
      {:error, error} -> {:error, error, nil}
    end
  end

  defp validate_port(port) when is_integer(port) and port >= 1 and port <= 65_535 do
    if port in @default_ports or MetriOwl.Env.enabled?("ALLOW_CUSTOM_SMTP_PORTS") do
      :ok
    else
      err(
        "Dieser SMTP-Port ist serverseitig nicht freigegeben.",
        "This SMTP port is not allowed by the server.",
        UserError.new(
          "Standardmäßig sind 25, 465, 587 und 2525 erlaubt. Andere Ports kann nur der Server-Betreiber mit ALLOW_CUSTOM_SMTP_PORTS=1 freigeben.",
          "By default, ports 25, 465, 587 and 2525 are allowed. Other ports can only be enabled by the server operator with ALLOW_CUSTOM_SMTP_PORTS=1."
        )
      )
    end
  end

  defp validate_port(_), do: err("Der SMTP-Port ist ungültig.", "The SMTP port is invalid.")

  defp validate_from(email) do
    if Regex.match?(@email, email) and String.length(email) <= 254,
      do: :ok,
      else: err("Die Absender-E-Mail-Adresse ist ungültig.", "The sender email address is invalid.")
  end

  defp validate_base_url(nil), do: :ok

  defp validate_base_url(url) do
    case URI.parse(url) do
      %URI{scheme: scheme, host: host, userinfo: nil}
      when scheme in ["http", "https"] and is_binary(host) and host != "" ->
        :ok

      _ ->
        err("Die MetriOwl-Basis-URL ist ungültig.", "The MetriOwl base URL is invalid.")
    end
  end

  defp parse_port(nil), do: 587
  defp parse_port(""), do: 587
  defp parse_port(value) when is_integer(value), do: value

  defp parse_port(value) do
    case Integer.parse(String.trim(to_string(value))) do
      {n, ""} -> n
      _ -> :invalid
    end
  end

  @doc """
  Verifies the saved configuration and sends a test email to `to` (defaults to the admin's email). Admins only (the
  web page is admin-only; the check lives here so the API applies it as well).
  """
  def test_email(%Actor{tenant_id: tenant_id} = actor, to) do
    to = to |> to_string() |> String.trim() |> String.downcase()
    to = if to == "", do: actor_email(actor), else: to

    cond do
      not Actor.admin?(actor) ->
        err("Nur Admins können eine Test-E-Mail senden.", "Only admins can send a test email.")

      Regex.match?(@email, to) ->
        send_test_email(tenant_id, actor, to)

      true ->
        err(
          "Bitte eine gültige Empfänger-E-Mail-Adresse für den Test angeben.",
          "Please enter a valid recipient email address for the test."
        )
    end
  end

  defp send_test_email(tenant_id, actor, to) do
    body =
      "Diese Test-E-Mail bestätigt, dass MetriOwl den konfigurierten SMTP-Server erreichen und E-Mails versenden kann."

    with :ok <- Mailer.verify(tenant_id),
         :ok <-
           Mailer.deliver(tenant_id, %{
             to: to,
             subject: "[MetriOwl] SMTP-Test erfolgreich",
             text: body,
             html: "<h2>SMTP-Test erfolgreich</h2><p>#{body}</p>"
           }) do
      MetriOwl.Audit.log(tenant_id, "notifications.smtp_test_sent",
        entity_type: "smtp",
        entity_id: "1",
        actor: actor,
        detail: %{to: to}
      )

      {:ok, UserError.new("Test-E-Mail wurde an #{to} gesendet.", "Test email sent to #{to}."), nil}
    else
      {:error, %{message: message, detail: detail}} -> {:error, message, detail}
    end
  end

  defp actor_email(%Actor{user: %{email: email}}) when is_binary(email), do: String.downcase(email)
  defp actor_email(_), do: ""

  defp text(params, key), do: params |> Map.get(key) |> to_string() |> String.trim()
  defp blank_nil(""), do: nil
  defp blank_nil(value), do: value
  defp blank_default("", default), do: default
  defp blank_default(value, _default), do: value
end
