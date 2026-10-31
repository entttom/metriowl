defmodule ReviewRelayWeb.Feedback do
  @moduledoc """
  Friendly, bilingual error messages for failed actions (port of `friendlyError` in `src/lib/http-feedback.ts`),
  for every area: `friendly_error(error, context, locale)` → `%{message, detail}`.

  Contexts: `:appstore`, `:telegram`, `:openai`, `:smtp`, `:database`, `:backup`, `:auth`, `:generic`.
  `%ReviewRelay.UserError{}` is shown as is. Raw exception text is only used for classification, never displayed.

  Flash helpers (`put_error/4`, `put_success/3`) put `%{message, detail}` maps that `ReviewRelayWeb.CoreComponents.flash/1`
  renders with title, text and detail.
  """

  alias ReviewRelay.UserError

  @type context :: :appstore | :telegram | :openai | :smtp | :database | :backup | :auth | :generic

  @doc "`%{message, detail}` for an error in the given locale."
  def friendly_error(error, context \\ :generic, locale \\ "de")

  def friendly_error(%UserError{} = error, _context, locale),
    do: %{message: UserError.localized(error, locale), detail: nil}

  def friendly_error(error, context, locale) do
    raw = raw_message(error)
    value = String.downcase(raw)
    l = fn de, en -> if locale == "en", do: en, else: de end
    common(raw, value, l) || by_context(context, value, l)
  end

  @doc "Puts a friendly error flash on a socket or conn."
  def put_error(socket_or_conn, error, context \\ :generic, locale \\ nil) do
    locale = locale || locale_of(socket_or_conn)
    put(socket_or_conn, :error, friendly_error(error, context, locale))
  end

  @doc "Puts an error flash with a `{de, en}` message and optional `{de, en}` detail."
  def put_error_text(socket_or_conn, {de, en}, detail \\ nil) do
    locale = locale_of(socket_or_conn)

    put(socket_or_conn, :error, %{
      message: pick(locale, de, en),
      detail: detail && pick(locale, elem(detail, 0), elem(detail, 1))
    })
  end

  @doc "Puts a success flash with a `{de, en}` message and optional `{de, en}` detail."
  def put_success(socket_or_conn, {de, en}, detail \\ nil) do
    locale = locale_of(socket_or_conn)

    put(socket_or_conn, :info, %{
      message: pick(locale, de, en),
      detail: detail && pick(locale, elem(detail, 0), elem(detail, 1))
    })
  end

  defp put(%Phoenix.LiveView.Socket{} = socket, kind, %{detail: nil, message: m}),
    do: Phoenix.LiveView.put_flash(socket, kind, m)

  defp put(%Phoenix.LiveView.Socket{} = socket, kind, payload), do: Phoenix.LiveView.put_flash(socket, kind, payload)
  defp put(%Plug.Conn{} = conn, kind, %{detail: nil, message: m}), do: Phoenix.Controller.put_flash(conn, kind, m)
  defp put(%Plug.Conn{} = conn, kind, payload), do: Phoenix.Controller.put_flash(conn, kind, payload)

  defp locale_of(%Phoenix.LiveView.Socket{assigns: assigns}), do: assigns[:locale] || "de"
  defp locale_of(%Plug.Conn{} = conn), do: conn.assigns[:locale] || Plug.Conn.get_session(conn, "locale") || "de"

  defp pick("en", _de, en), do: en
  defp pick(_, de, _en), do: de

  defp raw_message(%{__exception__: true} = e), do: Exception.message(e)
  defp raw_message(%{message: m}) when is_binary(m), do: m
  defp raw_message(m) when is_binary(m), do: m
  defp raw_message(nil), do: ""
  defp raw_message(other), do: inspect(other)

  defp any?(value, needles), do: Enum.any?(needles, &String.contains?(value, &1))

  defp gate_detail(raw), do: raw |> String.split(":") |> Enum.drop(2) |> Enum.join(":") |> String.trim()

  defp common(raw, value, l) do
    cond do
      String.contains?(value, "quality_gate_blocked") ->
        detail = gate_detail(raw)

        %{
          message: l.("Das Quality Gate hat die Veröffentlichung blockiert.", "The quality gate blocked publishing."),
          detail:
            if(detail != "",
              do: detail,
              else:
                l.(
                  "Bitte den Entwurf im Web prüfen. Ein Admin kann die Sperre nach menschlicher Prüfung mit Begründung übersteuern.",
                  "Please review the draft in the web app. An admin can override the block with a justification after human review."
                )
            )
        }

      String.contains?(value, "quality_gate_warning") ->
        detail = gate_detail(raw)

        %{
          message:
            l.(
              "Das Quality Gate hat Hinweise gefunden; die Antwort wurde noch nicht veröffentlicht.",
              "The quality gate found issues; the response has not been published yet."
            ),
          detail:
            String.trim(
              if(detail != "", do: detail <> " ", else: "") <>
                l.(
                  "Bitte den Entwurf im Web öffnen, die Hinweise prüfen und dort ausdrücklich bestätigen.",
                  "Please open the draft in the web app, review the findings and confirm explicitly there."
                )
            )
        }

      String.contains?(value, "app_encryption_key") ->
        %{
          message: l.("Die Verschlüsselung ist nicht korrekt konfiguriert.", "Encryption is not configured correctly."),
          detail:
            l.(
              "APP_ENCRYPTION_KEY muss exakt 64 Hex-Zeichen (32 Bytes) enthalten. Bitte den Wert korrigieren und neu starten.",
              "APP_ENCRYPTION_KEY must contain exactly 64 hex characters (32 bytes). Please correct the value and restart."
            )
        }

      String.contains?(value, "session_secret") ->
        %{
          message: l.("Die Sitzungs-Konfiguration ist ungültig.", "The session configuration is invalid."),
          detail:
            l.(
              "SESSION_SECRET muss gesetzt und mindestens 24 Zeichen lang sein. Bitte die Umgebungsvariable prüfen.",
              "SESSION_SECRET must be set and at least 24 characters long. Please check the environment variable."
            )
        }

      any?(value, ["deadlock", "lock_not_available", "database is locked", "could not obtain lock"]) ->
        %{
          message: l.("Die Datenbank ist momentan beschäftigt.", "The database is currently busy."),
          detail: l.("Bitte die Aktion in einigen Sekunden erneut versuchen.", "Please try again in a few seconds.")
        }

      any?(value, ["read-only transaction", "readonly database"]) ->
        %{
          message: l.("Die Datenbank ist schreibgeschützt.", "The database is read-only."),
          detail:
            l.(
              "Bitte prüfen, ob die PostgreSQL-Datenbank beschreibbar ist.",
              "Please check that the PostgreSQL database is writable."
            )
        }

      any?(value, ["disk is full", "no space left", "enospc", "disk_full"]) ->
        %{
          message: l.("Auf dem Server ist nicht genügend Speicherplatz verfügbar.", "The server is out of disk space."),
          detail:
            l.(
              "Bitte freien Speicherplatz bzw. das Docker-Volume prüfen.",
              "Please check free disk space and the Docker volume."
            )
        }

      any?(value, ["eacces", "permission denied", "eperm"]) ->
        %{
          message:
            l.(
              "Der Server hat keine ausreichenden Dateiberechtigungen.",
              "The server lacks the required file permissions."
            ),
          detail:
            l.(
              "Bitte Berechtigungen des persistenten /data-Volumes prüfen.",
              "Please check the permissions of the persistent /data volume."
            )
        }

      any?(value, ["fetch failed", "econnrefused", "enotfound", "etimedout", "timeout", "network", "nxdomain", "closed"]) ->
        %{
          message:
            l.("Der externe Dienst ist derzeit nicht erreichbar.", "The external service is currently unreachable."),
          detail:
            l.(
              "Bitte Internetverbindung, DNS und Firewall des ReviewRelay-Servers prüfen und die Aktion erneut versuchen.",
              "Please check the ReviewRelay server's internet connection, DNS and firewall, then try again."
            )
        }

      true ->
        nil
    end
  end

  defp by_context(:appstore, value, l) do
    cond do
      any?(value, ["401", "unauthorized", "invalid token", "authentication credentials"]) ->
        %{
          message: l.("App Store Connect hat die Anmeldung abgelehnt.", "App Store Connect rejected the credentials."),
          detail:
            l.(
              "Bitte Key ID, Issuer ID, Key-Typ und die zugehörige .p8-Datei prüfen.",
              "Please check the key ID, issuer ID, key type and the matching .p8 file."
            )
        }

      any?(value, ["403", "forbidden", "permission", "not authorized"]) ->
        %{
          message:
            l.(
              "Der App-Store-Connect-Key hat nicht die nötigen Berechtigungen.",
              "The App Store Connect key lacks the required permissions."
            ),
          detail:
            l.(
              "Bitte die Rolle/Berechtigungen des API-Keys in App Store Connect prüfen.",
              "Please check the API key's role/permissions in App Store Connect."
            )
        }

      any?(value, ["private key", "pem", "pkcs8", "es256", "jwt"]) ->
        %{
          message:
            l.(
              "Der App-Store-Connect-Schlüssel konnte nicht verarbeitet werden.",
              "The App Store Connect key could not be processed."
            ),
          detail:
            l.(
              "Bitte eine unveränderte Apple-.p8-Datei verwenden und Key ID sowie Issuer ID kontrollieren.",
              "Please use an unmodified Apple .p8 file and check the key ID and issuer ID."
            )
        }

      any?(value, ["429", "rate limit", "too many requests"]) ->
        %{
          message:
            l.(
              "App Store Connect begrenzt derzeit die Anzahl der Anfragen.",
              "App Store Connect is currently rate-limiting requests."
            ),
          detail: l.("Bitte einige Minuten warten und erneut versuchen.", "Please wait a few minutes and try again.")
        }

      true ->
        %{
          message:
            l.(
              "App Store Connect konnte die Anfrage nicht verarbeiten.",
              "App Store Connect could not process the request."
            ),
          detail:
            l.(
              "Bitte Zugangsdaten, Berechtigungen und Serververbindung prüfen.",
              "Please check credentials, permissions and the server connection."
            )
        }
    end
  end

  defp by_context(:telegram, value, l) do
    cond do
      any?(value, ["401", "unauthorized", "invalid token"]) ->
        %{
          message: l.("Telegram hat den Bot-Token abgelehnt.", "Telegram rejected the bot token."),
          detail:
            l.(
              "Bitte den Token direkt aus BotFather kopieren und erneut speichern.",
              "Please copy the token directly from BotFather and save it again."
            )
        }

      any?(value, ["409", "conflict", "terminated by other getupdates"]) ->
        %{
          message:
            l.(
              "Dieser Telegram-Bot wird bereits von einer anderen Instanz abgefragt.",
              "This Telegram bot is already being polled by another instance."
            ),
          detail:
            l.(
              "Pro Bot-Token darf nur ein Long-Polling-Client aktiv sein. Bitte ioBroker, alte ReviewRelay-Instanzen oder andere Bot-Clients prüfen.",
              "Only one long-polling client may be active per bot token. Please check ioBroker, old ReviewRelay instances or other bot clients."
            )
        }

      any?(value, ["chat not found", "bot was kicked", "forbidden", "not enough rights"]) ->
        %{
          message:
            l.("Telegram kann das konfigurierte Ziel nicht erreichen.", "Telegram cannot reach the configured target."),
          detail:
            l.(
              "Bitte Chat-ID prüfen und sicherstellen, dass der Bot Mitglied des Chats ist und Nachrichten senden darf.",
              "Please check the chat ID and make sure the bot is a member of the chat and allowed to send messages."
            )
        }

      any?(value, ["400", "bad request"]) ->
        %{
          message: l.("Telegram hat die Anfrage als ungültig abgelehnt.", "Telegram rejected the request as invalid."),
          detail:
            l.(
              "Bitte Bot-Konfiguration, Chat-ID und Berechtigungen prüfen.",
              "Please check the bot configuration, chat ID and permissions."
            )
        }

      true ->
        %{
          message: l.("Telegram konnte die Anfrage nicht verarbeiten.", "Telegram could not process the request."),
          detail:
            l.(
              "Bitte Bot-Token, Chat-ID, Berechtigungen und Netzwerkverbindung prüfen.",
              "Please check the bot token, chat ID, permissions and network connection."
            )
        }
    end
  end

  defp by_context(:openai, value, l) do
    cond do
      any?(value, ["401", "incorrect api key", "invalid api key", "authentication"]) ->
        %{
          message: l.("OpenAI hat den API-Key abgelehnt.", "OpenAI rejected the API key."),
          detail:
            l.(
              "Bitte den API-Key prüfen und gegebenenfalls neu hinterlegen.",
              "Please check the API key and save it again if needed."
            )
        }

      any?(value, ["403", "permission", "not allowed"]) ->
        %{
          message:
            l.(
              "Der OpenAI-API-Key darf diese Anfrage nicht ausführen.",
              "The OpenAI API key is not allowed to perform this request."
            ),
          detail:
            l.(
              "Bitte Projekt-/Modellberechtigungen des API-Keys prüfen.",
              "Please check the API key's project/model permissions."
            )
        }

      any?(value, ["429", "rate limit", "quota", "insufficient_quota"]) ->
        %{
          message:
            l.(
              "OpenAI kann die Anfrage derzeit wegen eines Limits nicht ausführen.",
              "OpenAI cannot run the request right now because of a limit."
            ),
          detail:
            l.(
              "Bitte API-Limit, Guthaben/Billing oder Rate-Limit des verwendeten Projekts prüfen.",
              "Please check the API limit, credit/billing or rate limit of the project in use."
            )
        }

      any?(value, ["model", "not found", "does not exist", "unsupported"]) ->
        %{
          message:
            l.("Das konfigurierte OpenAI-Modell ist nicht verfügbar.", "The configured OpenAI model is not available."),
          detail:
            l.(
              "Bitte den Modellnamen prüfen bzw. ein für den API-Key freigeschaltetes Modell auswählen.",
              "Please check the model name or select a model enabled for this API key."
            )
        }

      true ->
        %{
          message: l.("OpenAI konnte die Anfrage nicht verarbeiten.", "OpenAI could not process the request."),
          detail:
            l.(
              "Bitte API-Key, Modell und Netzwerkverbindung prüfen.",
              "Please check the API key, model and network connection."
            )
        }
    end
  end

  defp by_context(:smtp, value, l) do
    cond do
      any?(value, [
        "eauth",
        "535",
        "534",
        "authentication unsuccessful",
        "invalid login",
        "username and password not accepted"
      ]) ->
        %{
          message: l.("Der SMTP-Server hat die Anmeldung abgelehnt.", "The SMTP server rejected the login."),
          detail:
            l.(
              "Bitte SMTP-Benutzername und Passwort prüfen. Bei manchen Anbietern ist ein App-Passwort erforderlich.",
              "Please check the SMTP username and password. Some providers require an app password."
            )
        }

      any?(value, ["certificate", "self signed", "unable to verify", "tls", "ssl", "wrong version number"]) ->
        %{
          message:
            l.(
              "Die verschlüsselte SMTP-Verbindung konnte nicht aufgebaut werden.",
              "The encrypted SMTP connection could not be established."
            ),
          detail:
            l.(
              "Bitte Port und TLS-Einstellung prüfen. Typisch sind Port 465 mit direktem TLS oder Port 587 mit STARTTLS.",
              "Please check the port and TLS setting. Typical are port 465 with direct TLS or port 587 with STARTTLS."
            )
        }

      any?(value, ["550", "551", "552", "553", "554", "recipient", "mailbox unavailable", "rejected"]) ->
        %{
          message:
            l.(
              "Der SMTP-Server hat die Nachricht oder den Empfänger abgelehnt.",
              "The SMTP server rejected the message or recipient."
            ),
          detail:
            l.(
              "Bitte Empfänger- und Absenderadresse sowie die Versandrichtlinien des Mailservers prüfen.",
              "Please check the recipient and sender addresses and the mail server's sending policies."
            )
        }

      any?(value, ["smtp ist nicht aktiviert", "smtp ist unvollständig konfiguriert"]) ->
        %{
          message:
            l.("E-Mail-Versand ist noch nicht vollständig eingerichtet.", "Email delivery is not fully set up yet."),
          detail:
            l.(
              "Bitte unter Benachrichtigungen SMTP-Server, Port, Absender und gegebenenfalls Zugangsdaten speichern und SMTP aktivieren.",
              "Please save the SMTP server, port, sender and credentials (if needed) under Notifications and enable SMTP."
            )
        }

      true ->
        %{
          message: l.("Die E-Mail konnte nicht über SMTP versendet werden.", "The email could not be sent via SMTP."),
          detail:
            l.(
              "Bitte SMTP-Server, Port, TLS-Einstellung, Zugangsdaten und Absenderadresse prüfen.",
              "Please check the SMTP server, port, TLS setting, credentials and sender address."
            )
        }
    end
  end

  defp by_context(:backup, _value, l),
    do: %{
      message: l.("Das Datenbank-Backup konnte nicht erstellt werden.", "The database backup could not be created."),
      detail:
        l.(
          "Bitte Datenbankverbindung, freien Speicherplatz und die Server-Logs prüfen.",
          "Please check the database connection, free disk space and the server logs."
        )
    }

  defp by_context(:auth, _value, l),
    do: %{
      message: l.("Die Anmeldung konnte nicht abgeschlossen werden.", "Sign-in could not be completed."),
      detail: l.("Bitte SESSION_SECRET und die Server-Logs prüfen.", "Please check SESSION_SECRET and the server logs.")
    }

  defp by_context(:database, _value, l),
    do: %{
      message: l.("Die Datenbankoperation ist fehlgeschlagen.", "The database operation failed."),
      detail:
        l.(
          "Bitte die PostgreSQL-Verbindung und die Server-Logs prüfen.",
          "Please check the PostgreSQL connection and the server logs."
        )
    }

  defp by_context(_generic, _value, l),
    do: %{
      message: l.("Die Aktion konnte nicht abgeschlossen werden.", "The action could not be completed."),
      detail:
        l.(
          "Bitte die Eingaben prüfen und die Aktion erneut versuchen. Falls der Fehler bestehen bleibt, die ReviewRelay-Logs prüfen.",
          "Please check your input and try again. If the error persists, check the ReviewRelay logs."
        )
    }
end
