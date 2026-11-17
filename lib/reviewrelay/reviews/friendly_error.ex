defmodule ReviewRelay.Reviews.FriendlyError do
  @moduledoc """
  User-facing explanations for store and AI errors (the "appstore"/"openai" contexts of `friendlyError` in
  `src/lib/http-feedback.ts`). Returns `{message_pair, detail_pair}` with `{de, en}` tuples; raw upstream text is
  never shown.
  """

  alias ReviewRelay.UserError

  def explain(%UserError{de: de, en: en}, _context), do: {{de, en}, nil}

  def explain(error, context) do
    value = error |> ReviewRelay.Reviews.AppStore.error_text() |> String.downcase()

    cond do
      String.contains?(value, "quality_gate_blocked") ->
        {{"Das Quality Gate hat die Veröffentlichung blockiert.", "The quality gate blocked publishing."},
         {"Bitte den Entwurf im Web prüfen. Ein Admin kann die Sperre nach menschlicher Prüfung mit Begründung übersteuern.",
          "Please review the draft in the web app. An admin can override the block with a justification after human review."}}

      any?(value, [
        "fetch failed",
        "econnrefused",
        "enotfound",
        "etimedout",
        "timeout",
        "network",
        "nicht erreichbar",
        "unreachable"
      ]) ->
        {{"Der externe Dienst ist derzeit nicht erreichbar.", "The external service is currently unreachable."},
         {"Bitte Internetverbindung, DNS und Firewall des ReviewRelay-Servers prüfen und die Aktion erneut versuchen.",
          "Please check the ReviewRelay server's internet connection, DNS and firewall, then try again."}}

      true ->
        by_context(value, context)
    end
  end

  defp any?(value, needles), do: Enum.any?(needles, &String.contains?(value, &1))

  defp by_context(value, :appstore) do
    cond do
      any?(value, ["401", "unauthorized", "invalid token", "authentication credentials"]) ->
        {{"App Store Connect hat die Anmeldung abgelehnt.", "App Store Connect rejected the credentials."},
         {"Bitte Key ID, Issuer ID, Key-Typ und die zugehörige .p8-Datei prüfen.",
          "Please check the key ID, issuer ID, key type and the matching .p8 file."}}

      any?(value, ["403", "forbidden", "permission", "not authorized"]) ->
        {{"Der App-Store-Connect-Key hat nicht die nötigen Berechtigungen.",
          "The App Store Connect key lacks the required permissions."},
         {"Bitte die Rolle/Berechtigungen des API-Keys in App Store Connect prüfen.",
          "Please check the API key's role/permissions in App Store Connect."}}

      any?(value, ["private key", "pem", "pkcs8", "es256", "jwt"]) ->
        {{"Der App-Store-Connect-Schlüssel konnte nicht verarbeitet werden.",
          "The App Store Connect key could not be processed."},
         {"Bitte eine unveränderte Apple-.p8-Datei verwenden und Key ID sowie Issuer ID kontrollieren.",
          "Please use an unmodified Apple .p8 file and check the key ID and issuer ID."}}

      any?(value, ["429", "rate limit", "too many requests"]) ->
        {{"App Store Connect begrenzt derzeit die Anzahl der Anfragen.",
          "App Store Connect is currently rate-limiting requests."},
         {"Bitte einige Minuten warten und erneut versuchen.", "Please wait a few minutes and try again."}}

      true ->
        {{"App Store Connect konnte die Anfrage nicht verarbeiten.",
          "App Store Connect could not process the request."},
         {"Bitte Zugangsdaten, Berechtigungen und Serververbindung prüfen.",
          "Please check credentials, permissions and the server connection."}}
    end
  end

  defp by_context(value, :openai) do
    cond do
      any?(value, ["401", "incorrect api key", "invalid api key", "authentication"]) ->
        {{"OpenAI hat den API-Key abgelehnt.", "OpenAI rejected the API key."},
         {"Bitte den API-Key prüfen und gegebenenfalls neu hinterlegen.",
          "Please check the API key and save it again if needed."}}

      any?(value, ["429", "rate limit", "quota", "insufficient_quota"]) ->
        {{"OpenAI kann die Anfrage derzeit wegen eines Limits nicht ausführen.",
          "OpenAI cannot run the request right now because of a limit."},
         {"Bitte API-Limit, Guthaben/Billing oder Rate-Limit des verwendeten Projekts prüfen.",
          "Please check the API limit, credit/billing or rate limit of the project in use."}}

      true ->
        {{"OpenAI konnte die Anfrage nicht verarbeiten.", "OpenAI could not process the request."},
         {"Bitte API-Key, Modell und Netzwerkverbindung prüfen.",
          "Please check the API key, model and network connection."}}
    end
  end

  # Texts of `ReviewRelay.Reviews.GooglePlay` (token, Android Publisher API).
  defp by_context(value, :google_play) do
    cond do
      String.contains?(value, "connection is unavailable or disabled") ->
        {{"Das Google-Play-Konto ist deaktiviert oder existiert nicht mehr.",
          "The Google Play account is disabled or no longer exists."},
         {"Bitte ein aktives Google-Play-Konto auswählen.", "Please select an active Google Play account."}}

      any?(value, ["google oauth", "google play 401"]) or
          (not String.starts_with?(value, "google play ") and any?(value, ["service-account", "service account"])) ->
        {{"Google hat die Anmeldung des Service-Accounts abgelehnt.", "Google rejected the service account sign-in."},
         {"Bitte das Service-Account-JSON des Google-Play-Kontos prüfen (Schlüssel gültig und nicht widerrufen).",
          "Please check the service account JSON of the Google Play account (key valid and not revoked)."}}

      String.contains?(value, "google play 403") ->
        {{"Der Service-Account hat keinen Zugriff auf diese App.", "The service account has no access to this app."},
         {"Prüfe in der Play Console unter „Nutzer und Berechtigungen“, ob der Service-Account Zugriff auf die App hat und auf Reviews antworten darf. Neue Berechtigungen können bis zu 24 Stunden brauchen.",
          "Check under “Users and permissions” in the Play Console that the service account can access the app and reply to reviews. New permissions can take up to 24 hours."}}

      String.contains?(value, "google play 404") ->
        {{"Google Play kennt keine App mit diesem Package-Namen.", "Google Play knows no app with this package name."},
         {"Bitte den Package-Namen prüfen, z. B. com.example.app.",
          "Please check the package name, e.g. com.example.app."}}

      String.contains?(value, "google play 429") ->
        {{"Google Play begrenzt derzeit die Anzahl der Anfragen.", "Google Play is currently rate-limiting requests."},
         {"Bitte einige Minuten warten und erneut versuchen.", "Please wait a few minutes and try again."}}

      true ->
        {{"Google Play konnte die Anfrage nicht verarbeiten.", "Google Play could not process the request."},
         {"Bitte Service-Account, Berechtigungen in der Play Console und den Package-Namen prüfen.",
          "Please check the service account, the permissions in the Play Console and the package name."}}
    end
  end

  defp by_context(_value, _context) do
    {{"Die Aktion konnte nicht abgeschlossen werden.", "The action could not be completed."},
     {"Bitte die Eingaben prüfen und die Aktion erneut versuchen. Falls der Fehler bestehen bleibt, die ReviewRelay-Logs prüfen.",
      "Please check your input and try again. If the error persists, check the ReviewRelay logs."}}
  end

  @doc "Single-line text (message + detail) for storing as `last_error`."
  def line(error, context, locale \\ "de") do
    {{de, en}, detail} = explain(error, context)
    {dde, den} = detail || {"", ""}
    if locale == "en", do: String.trim("#{en} #{den}"), else: String.trim("#{de} #{dde}")
  end
end
