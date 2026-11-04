defmodule ReviewRelay.Sales.Google.Errors do
  @moduledoc """
  Error mapping of the Google Play sales import (own codes, prefix `gp_`, so a stored `last_error` is localised in the
  language of the store it belongs to; `Sales.Apple.Errors` is not touched).

  Low-level failures are plain reasons (produced by `Sales.Google.Client`, the parsers and the importer):
  `:unauthorized` (401), `:forbidden` (403), `:not_found` (404), `{:bad_request, detail}`, `{:rate_limited, until}`
  (429), `{:upstream, status | :transport}` (5xx, network), `:bad_credentials` (service account unusable),
  `:too_large`, `:invalid_response`, `{:invalid_report, detail}`, `{:checksum_mismatch, detail}`, `:unexpected_host`,
  `:outbound_disabled`, `:no_connection`, `:connection_disabled`, `:bucket_missing`.

  `store_text/1` is what lands in `SalesSource.last_error` / `SalesImport.last_error` (`"gp_forbidden: <English text>"`),
  never the raw upstream body and never a token or key. `user_error/1` gives a German/English `UserError`.
  `capability_hint/3` explains which Play Console permission is missing for a report type.
  """

  alias ReviewRelay.{ExternalHTTP, UserError}

  @type code ::
          :gp_unauthorized
          | :gp_forbidden
          | :gp_not_found
          | :gp_bucket_missing
          | :gp_rate_limited
          | :gp_upstream
          | :gp_bad_request
          | :gp_bad_credentials
          | :gp_too_large
          | :gp_invalid_response
          | :gp_invalid_report
          | :gp_checksum_mismatch
          | :gp_unexpected_host
          | :gp_outbound_disabled
          | :gp_no_connection
          | :gp_connection_disabled
          | :gp_unknown

  @codes ~w(gp_unauthorized gp_forbidden gp_not_found gp_bucket_missing gp_rate_limited gp_upstream gp_bad_request
            gp_bad_credentials gp_too_large gp_invalid_response gp_invalid_report gp_checksum_mismatch gp_unexpected_host
            gp_outbound_disabled gp_no_connection gp_connection_disabled gp_unknown)a

  @messages %{
    gp_unauthorized:
      {"Google hat den Service-Account abgelehnt (401). Verbindung und Service-Account-Schlüssel prüfen.",
       "Google rejected the service account (401). Check the connection and its service-account key."},
    gp_forbidden:
      {"Dem Service-Account fehlt die Berechtigung für diese Berichte (403). In der Play Console unter Nutzer und Berechtigungen das Recht „Berichte herunterladen (Massenberichte)“ und für Verkaufs- und Auszahlungsberichte „Finanzdaten ansehen“ erteilen.",
       "The service account lacks permission for these reports (403). In the Play Console under Users and permissions grant “Download bulk reports” and, for sales and earnings reports, “View financial data”."},
    gp_not_found: {"Google hat diese Datei nicht (mehr) bereitgestellt.", "Google no longer provides this file."},
    gp_bucket_missing:
      {"Der Cloud-Storage-Bucket wurde nicht gefunden. Die Bucket-ID in der Play Console unter „Berichte herunterladen“ prüfen (pubsite_prod_rev_…).",
       "The Cloud Storage bucket was not found. Check the bucket ID in the Play Console under “Download reports” (pubsite_prod_rev_…)."},
    gp_rate_limited:
      {"Google hat das Anfragelimit erreicht. Der Abruf wird später automatisch fortgesetzt.",
       "Google's request limit was reached. The import resumes automatically later."},
    gp_upstream:
      {"Google ist vorübergehend nicht erreichbar oder antwortet mit einem Serverfehler. Der Abruf wird wiederholt.",
       "Google is temporarily unreachable or returned a server error. The import will be retried."},
    gp_bad_request:
      {"Google hat die Anfrage abgelehnt. Bucket-ID und Berichtspfad prüfen.",
       "Google rejected the request. Check the bucket ID and report path."},
    gp_bad_credentials:
      {"Der Service-Account der Verbindung kann nicht verwendet werden (entschlüsseln, Format oder Schlüssel widerrufen).",
       "The connection's service account cannot be used (decryption, format or revoked key)."},
    gp_too_large:
      {"Die Berichtsdatei ist größer als das erlaubte Limit und wurde nicht importiert.",
       "The report file exceeds the allowed size limit and was not imported."},
    gp_invalid_response:
      {"Die Antwort von Google ist nicht lesbar (Format, Kodierung oder Komprimierung).",
       "Google's response could not be read (format, encoding or compression)."},
    gp_invalid_report:
      {"Der Bericht hat ein unerwartetes Format. Es wurden keine Daten geschrieben.",
       "The report has an unexpected format. Nothing was written."},
    gp_checksum_mismatch:
      {"Die Prüfsumme der heruntergeladenen Datei stimmt nicht überein. Es wurden keine Daten geschrieben.",
       "The checksum of the downloaded file does not match. Nothing was written."},
    gp_unexpected_host:
      {"Die Anfrage zielte auf einen unerwarteten Host und wurde nicht gesendet.",
       "The request targeted an unexpected host and was not sent."},
    gp_outbound_disabled:
      {"In der Demo werden keine Anfragen an Google gesendet.", "The demo does not send requests to Google."},
    gp_no_connection:
      {"Die Datenquelle hat keine Google-Play-Verbindung mehr.",
       "The data source no longer has a Google Play connection."},
    gp_connection_disabled: {"Die Google-Play-Verbindung ist deaktiviert.", "The Google Play connection is disabled."},
    gp_unknown:
      {"Beim Abruf der Google-Play-Daten ist ein unbekannter Fehler aufgetreten.",
       "An unknown error occurred while importing Google Play data."}
  }

  @doc "All stable error codes."
  @spec codes() :: [code()]
  def codes, do: @codes

  @doc "True for a code (atom or string) of this module."
  @spec code?(term()) :: boolean()
  def code?(code) when is_atom(code), do: code in @codes
  def code?(code) when is_binary(code), do: Enum.any?(@codes, &(Atom.to_string(&1) == code))
  def code?(_), do: false

  @doc "True when a stored `last_error` text starts with one of this module's codes."
  @spec stored?(term()) :: boolean()
  def stored?(text) when is_binary(text), do: String.starts_with?(text, "gp_")
  def stored?(_), do: false

  @doc "Stable code of a reason."
  @spec classify(term()) :: code()
  def classify(:unauthorized), do: :gp_unauthorized
  def classify(:forbidden), do: :gp_forbidden
  def classify(:not_found), do: :gp_not_found
  def classify(:bucket_missing), do: :gp_bucket_missing
  def classify(:bad_credentials), do: :gp_bad_credentials
  def classify(:too_large), do: :gp_too_large
  def classify(:invalid_response), do: :gp_invalid_response
  def classify(:unexpected_host), do: :gp_unexpected_host
  def classify(:outbound_disabled), do: :gp_outbound_disabled
  def classify(:no_connection), do: :gp_no_connection
  def classify(:connection_disabled), do: :gp_connection_disabled
  def classify({:bad_request, _}), do: :gp_bad_request
  def classify({:invalid_report, _}), do: :gp_invalid_report
  def classify({:checksum_mismatch, _}), do: :gp_checksum_mismatch
  def classify({:rate_limited, _}), do: :gp_rate_limited
  def classify({:upstream, _}), do: :gp_upstream
  def classify({:partial, _, _}), do: :gp_upstream
  def classify(code) when is_atom(code) and code in @codes, do: code
  def classify(%UserError{}), do: :gp_upstream
  def classify(_), do: :gp_unknown

  @doc ~S|Localised text of a code (`locale` is `"de"` or `"en"`, anything else is English).|
  @spec message(code() | String.t(), String.t()) :: String.t()
  def message(code, locale) when is_atom(code) do
    {de, en} = Map.get(@messages, code, @messages.gp_unknown)
    if locale == "de", do: de, else: en
  end

  def message(code, locale) when is_binary(code), do: code |> to_code() |> message(locale)

  @doc "Parses a stored code string; unknown strings become `:gp_unknown`."
  @spec to_code(String.t() | nil) :: code()
  def to_code(code) when is_binary(code), do: Enum.find(@codes, :gp_unknown, &(Atom.to_string(&1) == code))
  def to_code(_), do: :gp_unknown

  @doc "Text for `last_error`: `\"<code>: <sanitised English text>\"`, with sanitised detail for requests and reports."
  @spec store_text(term()) :: String.t()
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
      _ -> {:gp_unknown, text}
    end
  end

  @doc "`UserError` (German and English) for a reason."
  @spec user_error(term()) :: UserError.t()
  def user_error(reason) do
    code = classify(reason)
    UserError.new(message(code, "de"), message(code, "en"))
  end

  @doc "True for reasons that need a person (permission, key, format), not just time."
  @spec persistent?(term()) :: boolean()
  def persistent?(reason),
    do:
      classify(reason) in [
        :gp_unauthorized,
        :gp_forbidden,
        :gp_bad_credentials,
        :gp_bad_request,
        :gp_bucket_missing,
        :gp_invalid_report,
        :gp_no_connection
      ]

  @doc """
  Guidance for a capability state of a report type (`kind`: `"sales"`, `"finance"` or `"analytics"`; `state`:
  `"ok" | "forbidden" | "empty" | "unknown"`). `nil` when nothing needs to be said.
  """
  @spec capability_hint(String.t(), String.t(), String.t()) :: String.t() | nil
  def capability_hint("sales", "forbidden", locale),
    do:
      tr(
        locale,
        "Für die Verkaufsberichte fehlt die Berechtigung „Finanzdaten ansehen“ (und „Berichte herunterladen“) des Service-Accounts in der Play Console.",
        "The service account lacks the “View financial data” (and “Download bulk reports”) permission for the sales reports in the Play Console."
      )

  def capability_hint("finance", "forbidden", locale),
    do:
      tr(
        locale,
        "Für die Auszahlungsberichte fehlt die Berechtigung „Finanzdaten ansehen“ des Service-Accounts in der Play Console.",
        "The service account lacks the “View financial data” permission for the earnings reports in the Play Console."
      )

  def capability_hint("analytics", "forbidden", locale),
    do:
      tr(
        locale,
        "Für die Installationsstatistiken fehlt die Berechtigung „Berichte herunterladen“ des Service-Accounts in der Play Console.",
        "The service account lacks the “Download bulk reports” permission for the install statistics in the Play Console."
      )

  def capability_hint(_kind, "empty", locale),
    do:
      tr(
        locale,
        "Der Bucket enthält hier noch keine Dateien. Google legt Berichte täglich ab; bei einem neuen Konto kann es einige Tage dauern.",
        "The bucket contains no files here yet. Google adds reports daily; a new account can take a few days."
      )

  def capability_hint(_kind, _state, _locale), do: nil

  defp tr("de", de, _en), do: de
  defp tr(_, _de, en), do: en

  defp detail({:bad_request, detail}) when is_binary(detail), do: detail
  defp detail({:invalid_report, detail}) when is_binary(detail), do: detail
  defp detail({:checksum_mismatch, detail}) when is_binary(detail), do: detail
  defp detail({:upstream, status}) when is_integer(status), do: "HTTP #{status}"
  defp detail(_), do: ""
end
