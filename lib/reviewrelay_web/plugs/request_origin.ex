defmodule ReviewRelayWeb.Plugs.RequestOrigin do
  @moduledoc """
  Central CSRF defence for every state-changing `/api/*` request (port of `csrfCheck` in `src/proxy.ts`).
  Machine endpoints authenticated by tokens or signatures are exempt: /api/v1, /api/mcp, /api/telemetry/ingest/,
  /api/collaboration/slack/ and /api/health. Phoenix CSRF tokens protect HTML forms in addition.
  """
  import Plug.Conn

  @exempt ~r{^/api/(?:v1(?:/|$)|mcp(?:/|$)|telemetry/ingest/|collaboration/slack/|health(?:/|$))}
  @safe ~w(GET HEAD OPTIONS)

  def init(opts), do: opts

  def call(%Plug.Conn{request_path: "/api/" <> _ = path, method: method} = conn, _opts) do
    if method in @safe or Regex.match?(@exempt, path) or ReviewRelayWeb.RequestInfo.same_origin?(conn) do
      conn
    else
      en = conn |> fetch_cookies() |> Map.get(:cookies) |> Map.get("reviewrelay_locale") == "en"

      body =
        Jason.encode!(%{
          ok: false,
          error: if(en, do: "Cross-site request blocked.", else: "Websiteübergreifende Anfrage blockiert."),
          detail:
            if(en,
              do: "Please reload the page and try again.",
              else: "Bitte die Seite neu laden und erneut versuchen."
            )
        })

      conn
      |> put_resp_header("cache-control", "no-store")
      |> put_resp_content_type("application/json")
      |> send_resp(403, body)
      |> halt()
    end
  end

  def call(conn, _opts), do: conn

  def exempt?(path), do: Regex.match?(@exempt, path)
end
