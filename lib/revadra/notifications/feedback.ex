defmodule Revadra.Notifications.Feedback do
  @moduledoc """
  User-facing error texts for failures of external services (port of `friendlyError` in src/lib/http-feedback.ts,
  contexts used by this area: telegram, smtp, openai, appstore, database, generic). Returns
  `%{message: %Revadra.UserError{}, detail: %Revadra.UserError{} | nil}`; raw upstream messages are only
  classified, never shown.
  """

  alias Revadra.UserError

  @type context :: :telegram | :smtp | :openai | :appstore | :database | :generic

  @doc "Classifies an error. A `%Revadra.UserError{}` is shown as is (detail nil)."
  def friendly(%UserError{} = error, _context), do: %{message: error, detail: nil}

  def friendly({:user_error, %UserError{} = message, detail}, _context), do: %{message: message, detail: detail}

  def friendly(error, context) do
    raw = raw_message(error)
    value = String.downcase(raw)
    general(raw, value) || contextual(value, context)
  end

  @doc "German text \"message detail\" (Telegram chat messages and stored delivery errors are German, as in the TS app)."
  def text(error, context, locale \\ "de") do
    %{message: message, detail: detail} = friendly(error, context)

    [UserError.localized(message, locale), detail && UserError.localized(detail, locale)]
    |> Enum.reject(&(&1 in [nil, ""]))
    |> Enum.join(" ")
  end

  @doc "Raw message of an error term (for classification and logs only)."
  def raw_message(%UserError{de: de}), do: de
  def raw_message(%{__exception__: true} = e), do: Exception.message(e)
  def raw_message({:error, reason}), do: raw_message(reason)
  def raw_message(value) when is_binary(value), do: value
  def raw_message(value) when is_atom(value), do: Atom.to_string(value)
  def raw_message(value), do: inspect(value)

  defp l(de, en), do: UserError.new(de, en)

  defp general(raw, value) do
    cond do
      String.contains?(value, "quality_gate_blocked") ->
        detail = raw |> String.split(":") |> Enum.drop(2) |> Enum.join(":") |> String.trim()

        %{
          message: l("Das Quality Gate hat die Veröffentlichung blockiert.", "The quality gate blocked publishing."),
          detail:
            if(detail != "",
              do: l(detail, detail),
              else:
                l(
                  "Bitte den Entwurf im Web prüfen. Ein Admin kann die Sperre nach menschlicher Prüfung mit Begründung übersteuern.",
                  "Please review the draft in the web app. An admin can override the block with a justification after human review."
                )
            )
        }

      String.contains?(value, "quality_gate_warning") ->
        detail = raw |> String.split(":") |> Enum.drop(2) |> Enum.join(":") |> String.trim()
        prefix = if detail != "", do: detail <> " ", else: ""

        %{
          message:
            l(
              "Das Quality Gate hat Hinweise gefunden; die Antwort wurde noch nicht veröffentlicht.",
              "The quality gate found issues; the response has not been published yet."
            ),
          detail:
            l(
              prefix <>
                "Bitte den Entwurf im Web öffnen, die Hinweise prüfen und dort ausdrücklich bestätigen.",
              prefix <> "Please open the draft in the web app, review the findings and confirm explicitly there."
            )
        }

      any?(value, ["fetch failed", "econnrefused", "enotfound", "etimedout", "timeout", "nxdomain", "network"]) ->
        %{
          message:
            l("Der externe Dienst ist derzeit nicht erreichbar.", "The external service is currently unreachable."),
          detail:
            l(
              "Bitte Internetverbindung, DNS und Firewall des Revadra-Servers prüfen und die Aktion erneut versuchen.",
              "Please check the Revadra server's internet connection, DNS and firewall, then try again."
            )
        }

      true ->
        nil
    end
  end

  defp contextual(value, :telegram) do
    cond do
      any?(value, ["401", "unauthorized", "invalid token"]) ->
        %{
          message: l("Telegram hat den Bot-Token abgelehnt.", "Telegram rejected the bot token."),
          detail:
            l(
              "Bitte den Token direkt aus BotFather kopieren und erneut speichern.",
              "Please copy the token directly from BotFather and save it again."
            )
        }

      any?(value, ["409", "conflict", "terminated by other getupdates"]) ->
        %{
          message:
            l(
              "Dieser Telegram-Bot wird bereits von einer anderen Instanz abgefragt.",
              "This Telegram bot is already being polled by another instance."
            ),
          detail:
            l(
              "Pro Bot-Token darf nur ein Long-Polling-Client aktiv sein. Bitte ioBroker, alte Revadra-Instanzen oder andere Bot-Clients prüfen.",
              "Only one long-polling client may be active per bot token. Please check ioBroker, old Revadra instances or other bot clients."
            )
        }

      any?(value, ["chat not found", "bot was kicked", "forbidden", "not enough rights"]) ->
        %{
          message:
            l("Telegram kann das konfigurierte Ziel nicht erreichen.", "Telegram cannot reach the configured target."),
          detail:
            l(
              "Bitte Chat-ID prüfen und sicherstellen, dass der Bot Mitglied des Chats ist und Nachrichten senden darf.",
              "Please check the chat ID and make sure the bot is a member of the chat and allowed to send messages."
            )
        }

      any?(value, ["400", "bad request"]) ->
        %{
          message: l("Telegram hat die Anfrage als ungültig abgelehnt.", "Telegram rejected the request as invalid."),
          detail:
            l(
              "Bitte Bot-Konfiguration, Chat-ID und Berechtigungen prüfen.",
              "Please check the bot configuration, chat ID and permissions."
            )
        }

      true ->
        %{
          message: l("Telegram konnte die Anfrage nicht verarbeiten.", "Telegram could not process the request."),
          detail:
            l(
              "Bitte Bot-Token, Chat-ID, Berechtigungen und Netzwerkverbindung prüfen.",
              "Please check the bot token, chat ID, permissions and network connection."
            )
        }
    end
  end

  defp contextual(value, :openai) do
    cond do
      any?(value, ["401", "incorrect api key", "invalid api key", "authentication"]) ->
        %{
          message: l("OpenAI hat den API-Key abgelehnt.", "OpenAI rejected the API key."),
          detail:
            l(
              "Bitte den API-Key prüfen und gegebenenfalls neu hinterlegen.",
              "Please check the API key and save it again if needed."
            )
        }

      any?(value, ["403", "permission", "not allowed"]) ->
        %{
          message:
            l(
              "Der OpenAI-API-Key darf diese Anfrage nicht ausführen.",
              "The OpenAI API key is not allowed to perform this request."
            ),
          detail:
            l(
              "Bitte Projekt-/Modellberechtigungen des API-Keys prüfen.",
              "Please check the API key's project/model permissions."
            )
        }

      any?(value, ["429", "rate limit", "quota", "insufficient_quota"]) ->
        %{
          message:
            l(
              "OpenAI kann die Anfrage derzeit wegen eines Limits nicht ausführen.",
              "OpenAI cannot run the request right now because of a limit."
            ),
          detail:
            l(
              "Bitte API-Limit, Guthaben/Billing oder Rate-Limit des verwendeten Projekts prüfen.",
              "Please check the API limit, credit/billing or rate limit of the project in use."
            )
        }

      any?(value, ["model", "not found", "does not exist", "unsupported"]) ->
        %{
          message:
            l("Das konfigurierte OpenAI-Modell ist nicht verfügbar.", "The configured OpenAI model is not available."),
          detail:
            l(
              "Bitte den Modellnamen prüfen bzw. ein für den API-Key freigeschaltetes Modell auswählen.",
              "Please check the model name or select a model enabled for this API key."
            )
        }

      true ->
        %{
          message: l("OpenAI konnte die Anfrage nicht verarbeiten.", "OpenAI could not process the request."),
          detail:
            l(
              "Bitte API-Key, Modell und Netzwerkverbindung prüfen.",
              "Please check the API key, model and network connection."
            )
        }
    end
  end

  defp contextual(value, :smtp) do
    cond do
      any?(value, [
        "eauth",
        "535",
        "534",
        "authentication unsuccessful",
        "invalid login",
        "username and password not accepted",
        "auth_failed"
      ]) ->
        %{
          message: l("Der SMTP-Server hat die Anmeldung abgelehnt.", "The SMTP server rejected the login."),
          detail:
            l(
              "Bitte SMTP-Benutzername und Passwort prüfen. Bei manchen Anbietern ist ein App-Passwort erforderlich.",
              "Please check the SMTP username and password. Some providers require an app password."
            )
        }

      any?(value, ["certificate", "self signed", "unable to verify", "tls", "ssl", "wrong version number"]) ->
        %{
          message:
            l(
              "Die verschlüsselte SMTP-Verbindung konnte nicht aufgebaut werden.",
              "The encrypted SMTP connection could not be established."
            ),
          detail:
            l(
              "Bitte Port und TLS-Einstellung prüfen. Typisch sind Port 465 mit direktem TLS oder Port 587 mit STARTTLS.",
              "Please check the port and TLS setting. Typical are port 465 with direct TLS or port 587 with STARTTLS."
            )
        }

      any?(value, ["550", "551", "552", "553", "554", "recipient", "mailbox unavailable", "rejected"]) ->
        %{
          message:
            l(
              "Der SMTP-Server hat die Nachricht oder den Empfänger abgelehnt.",
              "The SMTP server rejected the message or recipient."
            ),
          detail:
            l(
              "Bitte Empfänger- und Absenderadresse sowie die Versandrichtlinien des Mailservers prüfen.",
              "Please check the recipient and sender addresses and the mail server's sending policies."
            )
        }

      any?(value, ["smtp ist nicht aktiviert", "smtp ist unvollständig konfiguriert"]) ->
        %{
          message:
            l("E-Mail-Versand ist noch nicht vollständig eingerichtet.", "Email delivery is not fully set up yet."),
          detail:
            l(
              "Bitte unter Benachrichtigungen SMTP-Server, Port, Absender und gegebenenfalls Zugangsdaten speichern und SMTP aktivieren.",
              "Please save the SMTP server, port, sender and credentials (if needed) under Notifications and enable SMTP."
            )
        }

      true ->
        %{
          message: l("Die E-Mail konnte nicht über SMTP versendet werden.", "The email could not be sent via SMTP."),
          detail:
            l(
              "Bitte SMTP-Server, Port, TLS-Einstellung, Zugangsdaten und Absenderadresse prüfen.",
              "Please check the SMTP server, port, TLS setting, credentials and sender address."
            )
        }
    end
  end

  defp contextual(value, :appstore) do
    cond do
      any?(value, ["429", "rate limit", "too many requests"]) ->
        %{
          message:
            l(
              "App Store Connect begrenzt derzeit die Anzahl der Anfragen.",
              "App Store Connect is currently rate-limiting requests."
            ),
          detail: l("Bitte einige Minuten warten und erneut versuchen.", "Please wait a few minutes and try again.")
        }

      true ->
        %{
          message:
            l(
              "App Store Connect konnte die Anfrage nicht verarbeiten.",
              "App Store Connect could not process the request."
            ),
          detail:
            l(
              "Bitte Zugangsdaten, Berechtigungen und Serververbindung prüfen.",
              "Please check credentials, permissions and the server connection."
            )
        }
    end
  end

  defp contextual(_value, :database) do
    %{
      message: l("Die Datenbankoperation ist fehlgeschlagen.", "The database operation failed."),
      detail: l("Bitte die Server-Logs prüfen.", "Please check the server logs.")
    }
  end

  defp contextual(_value, _generic) do
    %{
      message: l("Die Aktion konnte nicht abgeschlossen werden.", "The action could not be completed."),
      detail:
        l(
          "Bitte die Eingaben prüfen und die Aktion erneut versuchen. Falls der Fehler bestehen bleibt, die Revadra-Logs prüfen.",
          "Please check your input and try again. If the error persists, check the Revadra logs."
        )
    }
  end

  defp any?(value, needles), do: Enum.any?(needles, &String.contains?(value, &1))
end
