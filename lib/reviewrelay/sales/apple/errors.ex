defmodule ReviewRelay.Sales.Apple.Errors do
  @moduledoc """
  Error mapping of the Apple sales import (own module: `Reviews.FriendlyError` is not touched).

  Low-level failures are plain reasons (`t:reason/0`, produced by `Sales.Apple.Client`, the parsers and the importer).
  This module turns them into

  * a **stable code** (`t:code/0`), stored as the prefix of `SalesSource.last_error` (`"forbidden: ..."`) so the UI
    can localise it with `message/2` regardless of the language of the stored text,
  * a **sanitised English text** for `last_error` (`store_text/1`; never the raw upstream body, never a token), and
  * a `ReviewRelay.UserError` with German and English text (`user_error/1`).

  Upstream detail goes through `ReviewRelay.ExternalHTTP.sanitize_upstream_text/2`; secrets never reach these
  functions (the client does not put tokens or keys into reasons).
  """

  alias ReviewRelay.{ExternalHTTP, UserError}

  @type code ::
          :unauthorized
          | :forbidden
          | :not_found
          | :rate_limited
          | :upstream
          | :bad_request
          | :conflict
          | :bad_credentials
          | :too_large
          | :invalid_response
          | :invalid_report
          | :checksum_mismatch
          | :unexpected_host
          | :outbound_disabled
          | :no_connection
          | :connection_disabled
          | :analytics_forbidden
          | :analytics_stopped
          | :analytics_missing
          | :unknown

  @type reason ::
          :unauthorized
          | :forbidden
          | :not_found
          | :bad_credentials
          | :too_large
          | :invalid_response
          | :unexpected_host
          | :checksum_mismatch
          | :outbound_disabled
          | :no_connection
          | :connection_disabled
          | :analytics_forbidden
          | :analytics_stopped
          | :analytics_missing
          | {:bad_request, String.t()}
          | {:conflict, String.t()}
          | {:rate_limited, DateTime.t()}
          | {:upstream, integer() | :transport}
          | {:invalid_report, String.t()}
          | {:checksum_mismatch, String.t()}
          | term()

  @codes ~w(unauthorized forbidden not_found rate_limited upstream bad_request conflict bad_credentials too_large
            invalid_response invalid_report checksum_mismatch unexpected_host outbound_disabled no_connection
            connection_disabled analytics_forbidden analytics_stopped analytics_missing unknown)a

  @messages %{
    unauthorized:
      {"Apple hat den API-Schlüssel abgelehnt (401). Schlüssel, Key-ID und Issuer-ID der Verbindung prüfen.",
       "Apple rejected the API key (401). Check the key, key ID and issuer ID of the connection."},
    forbidden:
      {"Dem API-Schlüssel fehlt die Berechtigung für diesen Bericht (403). Erforderlich: Rolle Vertrieb, Finanzen, Admin oder Account Holder.",
       "The API key lacks permission for this report (403). Required: the Sales, Finance, Admin or Account Holder role."},
    not_found: {"Apple hat für diesen Zeitraum keine Daten bereitgestellt.", "Apple provided no data for this period."},
    rate_limited:
      {"Apple hat das Anfragelimit erreicht. Der Abruf wird später automatisch fortgesetzt.",
       "Apple's request limit was reached. The import resumes automatically later."},
    upstream:
      {"Apple ist vorübergehend nicht erreichbar oder antwortet mit einem Serverfehler. Der Abruf wird wiederholt.",
       "Apple is temporarily unreachable or returned a server error. The import will be retried."},
    bad_request:
      {"Apple hat die Anfrage abgelehnt. Vendor-Nummer und Berichtsparameter prüfen.",
       "Apple rejected the request. Check the vendor number and report parameters."},
    conflict:
      {"Apple meldet einen Konflikt (die Anfrage existiert bereits oder ist im falschen Zustand).",
       "Apple reported a conflict (the request already exists or is in the wrong state)."},
    bad_credentials:
      {"Der API-Schlüssel der Verbindung kann nicht verwendet werden (entschlüsseln oder Format).",
       "The connection's API key cannot be used (decryption or format)."},
    too_large:
      {"Der Bericht ist größer als das erlaubte Limit und wurde nicht importiert.",
       "The report exceeds the allowed size limit and was not imported."},
    invalid_response:
      {"Die Antwort von Apple ist nicht lesbar (Format oder Komprimierung).",
       "Apple's response could not be read (format or compression)."},
    invalid_report:
      {"Der Bericht hat ein unerwartetes Format. Es wurden keine Daten geschrieben.",
       "The report has an unexpected format. Nothing was written."},
    checksum_mismatch:
      {"Die Prüfsumme des heruntergeladenen Berichts stimmt nicht überein. Es wurden keine Daten geschrieben.",
       "The checksum of the downloaded report does not match. Nothing was written."},
    unexpected_host:
      {"Apple lieferte einen Link auf einen unerwarteten Host. Er wurde nicht aufgerufen.",
       "Apple returned a link to an unexpected host. It was not requested."},
    outbound_disabled:
      {"In der Demo werden keine Anfragen an Apple gesendet.", "The demo does not send requests to Apple."},
    no_connection:
      {"Die Datenquelle hat keine App-Store-Connect-Verbindung mehr.",
       "The data source no longer has an App Store Connect connection."},
    connection_disabled:
      {"Die App-Store-Connect-Verbindung ist deaktiviert.", "The App Store Connect connection is disabled."},
    analytics_forbidden:
      {"Zum Anfordern von Analytics-Berichten ist in App Store Connect die Rolle Admin nötig.",
       "Requesting analytics reports requires the Admin role in App Store Connect."},
    analytics_stopped:
      {"Die Analytics-Anfrage wurde von Apple wegen Inaktivität gestoppt und muss neu angefordert werden.",
       "Apple stopped the analytics request because of inactivity; it must be requested again."},
    analytics_missing:
      {"Die Analytics-Anfrage existiert bei Apple nicht mehr und muss neu angefordert werden.",
       "The analytics request no longer exists at Apple and must be requested again."},
    unknown:
      {"Beim Abruf der Verkaufsdaten ist ein unbekannter Fehler aufgetreten.",
       "An unknown error occurred while importing sales data."}
  }

  @doc "All stable error codes."
  @spec codes() :: [code()]
  def codes, do: @codes

  @doc "Stable code of a reason."
  @spec classify(reason()) :: code()
  def classify(reason) when is_atom(reason) and reason in @codes, do: reason
  def classify({tag, _detail}) when tag in [:bad_request, :conflict, :invalid_report, :checksum_mismatch], do: tag
  def classify({:rate_limited, _until}), do: :rate_limited
  def classify({:upstream, _status}), do: :upstream
  def classify({:partial, _failed, _total}), do: :upstream
  def classify(:not_ready), do: :upstream
  def classify(%UserError{}), do: :upstream
  def classify(_), do: :unknown

  @doc ~S|Localised text of a code (`locale` is `"de"` or `"en"`, anything else is English).|
  @spec message(code() | String.t(), String.t()) :: String.t()
  def message(code, locale) when is_atom(code) do
    {de, en} = Map.get(@messages, code, @messages.unknown)
    if locale == "de", do: de, else: en
  end

  def message(code, locale) when is_binary(code), do: code |> to_code() |> message(locale)

  @doc "Parses a stored code string; unknown strings become `:unknown`."
  @spec to_code(String.t() | nil) :: code()
  def to_code(code) when is_binary(code) do
    Enum.find(@codes, :unknown, &(Atom.to_string(&1) == code))
  end

  def to_code(_), do: :unknown

  @doc """
  Text stored in `SalesSource.last_error` / `SalesImport.last_error`: `"<code>: <sanitised English text>"`. Detail from
  Apple (`bad_request`, `conflict`) or from our own validation (`invalid_report`) is appended, sanitised and cut.
  """
  @spec store_text(reason()) :: String.t()
  def store_text(reason) do
    code = classify(reason)
    base = message(code, "en")

    text =
      case detail(reason) do
        "" -> base
        detail -> base <> " (" <> detail <> ")"
      end

    "#{code}: " <> ExternalHTTP.sanitize_upstream_text(text, 400)
  end

  @doc "Splits a stored `last_error` into `{code, text}`; `nil` stays `nil`."
  @spec parse_stored(String.t() | nil) :: {code(), String.t()} | nil
  def parse_stored(nil), do: nil
  def parse_stored(""), do: nil

  def parse_stored(text) when is_binary(text) do
    case String.split(text, ": ", parts: 2) do
      [code, rest] -> {to_code(code), rest}
      _ -> {:unknown, text}
    end
  end

  @doc "`UserError` (German and English) for a reason."
  @spec user_error(reason()) :: UserError.t()
  def user_error(reason) do
    code = classify(reason)
    UserError.new(message(code, "de"), message(code, "en"))
  end

  @doc "True for reasons that need a person (key, role, format), not just time."
  @spec persistent?(reason()) :: boolean()
  def persistent?(reason),
    do: classify(reason) in [:unauthorized, :forbidden, :bad_credentials, :bad_request, :invalid_report, :no_connection]

  defp detail({:bad_request, detail}) when is_binary(detail), do: detail
  defp detail({:conflict, detail}) when is_binary(detail), do: detail
  defp detail({:invalid_report, detail}) when is_binary(detail), do: detail
  defp detail({:checksum_mismatch, detail}) when is_binary(detail), do: detail
  defp detail({:upstream, status}) when is_integer(status), do: "HTTP #{status}"
  defp detail(_), do: ""
end
