defmodule ReviewRelayDev.VendorMock do
  @moduledoc """
  Development-only stand-in for the OpenAI Responses API and App Store Connect, used for local end-to-end checks
  in the browser (`REVIEWRELAY_DEV_MOCK_VENDORS=1 mix phx.server`, see `dev/e2e_setup.exs`). Compiled only in the dev
  environment (`elixirc_paths(:dev)`); every outbound request goes through `ReviewRelay.ExternalHTTP`, which sends it
  to this plug instead of the network when `:external_http_plug` is configured.
  """
  import Plug.Conn

  def init(opts), do: opts

  def call(%Plug.Conn{host: "api.openai.com", request_path: "/v1/responses"} = conn, _opts) do
    {:ok, body, conn} = read_body(conn)
    request = Jason.decode!(body)

    text =
      if request["max_output_tokens"] == 700,
        do: ~s({"status":"pass","issues":[]}),
        else:
          "Hallo und danke für dein ehrliches Feedback! Das tut uns leid. Unser Team hat das Problem bereits " <>
            "analysiert, ein Update ist in Arbeit. Melde dich gern beim Support, wenn du weitere Fragen hast."

    json(conn, 200, %{
      model: request["model"] || "gpt-5.6-luna",
      output: [%{type: "message", content: [%{type: "output_text", text: text}]}],
      usage: %{input_tokens: 420, output_tokens: 80, total_tokens: 500}
    })
  end

  def call(%Plug.Conn{host: "api.appstoreconnect.apple.com", method: "POST", request_path: "/v1/customerReviewResponses"} = conn, _) do
    {:ok, body, conn} = read_body(conn)
    text = get_in(Jason.decode!(body), ["data", "attributes", "responseBody"])

    json(conn, 201, %{
      data: %{
        id: "mock-response-#{System.unique_integer([:positive])}",
        type: "customerReviewResponses",
        attributes: %{responseBody: text, state: "PUBLISHED", lastModifiedDate: DateTime.utc_now() |> DateTime.to_iso8601()}
      }
    })
  end

  def call(%Plug.Conn{host: "api.appstoreconnect.apple.com"} = conn, _), do: json(conn, 200, %{data: [], links: %{}})

  def call(conn, _), do: json(conn, 503, %{error: %{message: "dev mock: no stub for #{conn.host}#{conn.request_path}"}})

  defp json(conn, status, body) do
    conn |> put_resp_content_type("application/json") |> send_resp(status, Jason.encode!(body))
  end
end
