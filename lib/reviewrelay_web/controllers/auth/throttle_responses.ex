defmodule ReviewRelayWeb.ThrottleResponses do
  @moduledoc "Per-IP throttle answers (`src/lib/ip-throttle-http.ts`): form redirect or JSON 429, Retry-After, no-store."
  import Plug.Conn

  alias ReviewRelay.Auth.IpThrottle
  alias ReviewRelayWeb.AuthFeedback

  def ip_blocked_redirect(conn, path, retry_after_seconds) do
    {error, detail} = IpThrottle.feedback(retry_after_seconds)

    conn
    |> put_resp_header("retry-after", to_string(retry_after_seconds))
    |> AuthFeedback.no_store()
    |> AuthFeedback.error(path, error, detail)
  end

  def ip_blocked_json(conn, retry_after_seconds) do
    {error, detail} = IpThrottle.feedback(retry_after_seconds)

    conn
    |> put_resp_header("retry-after", to_string(retry_after_seconds))
    |> AuthFeedback.no_store()
    |> put_status(429)
    |> Phoenix.Controller.json(%{
      error: AuthFeedback.text(conn, error),
      detail: AuthFeedback.text(conn, detail),
      retryAfterSeconds: retry_after_seconds
    })
  end
end
