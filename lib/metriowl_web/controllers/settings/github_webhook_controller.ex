defmodule MetriOwlWeb.GithubWebhookController do
  @moduledoc """
  Webhook of the tenant's GitHub App (`POST /api/github-app/webhook/:tenant_id`, change `add-github-issues-inbox`).

  No session, no CSRF: GitHub signs every delivery with the webhook secret of the tenant (`X-Hub-Signature-256`,
  HMAC-SHA256 over the raw body). The body is read here, after the cheap checks, at most 1 MB
  (`MetriOwlWeb.Public.LenientJSON` leaves it unparsed on this path). An unknown or disabled tenant, a tenant
  without GitHub App or webhook secret and a missing or wrong signature all get the same 401, so the endpoint tells
  nothing about tenants. A valid delivery is noted for the setup checklist; `issues` and `issue_comment` go to the
  support inbox as a job (`MetriOwl.Support.GitHubIssues.enqueue_event/4`, unique per `X-GitHub-Delivery`), every
  other event (`ping` included) is only acknowledged. Answer 202.
  """
  use MetriOwlWeb, :controller

  alias MetriOwl.Settings.GithubWebhookSetup
  alias MetriOwlWeb.Plugs.BodyLimit

  @max_body 1_000_000

  def receive(conn, %{"tenant_id" => tenant_id}) do
    with true <- uuid?(tenant_id) || :unauthorized,
         %{enabled: true} <- MetriOwl.Tenants.enabled(tenant_id) || :unauthorized,
         secret when is_binary(secret) <- GithubWebhookSetup.webhook_secret(tenant_id) || :unauthorized,
         {:ok, raw, conn} <- read(conn),
         true <- valid_signature?(conn, secret, raw) || :unauthorized,
         {:ok, payload} <- Jason.decode(raw) do
      :ok = GithubWebhookSetup.record_event(tenant_id)
      event = conn |> get_req_header("x-github-event") |> List.first() |> to_string()
      delivery = conn |> get_req_header("x-github-delivery") |> List.first() || Ecto.UUID.generate()
      if is_map(payload), do: MetriOwl.Support.GitHubIssues.enqueue_event(tenant_id, event, delivery, payload)
      reply(conn, 202, "accepted")
    else
      :unauthorized -> reply(conn, 401, "unauthorized")
      {:too_large, conn} -> reply(conn, 413, "payload too large")
      {:error, %Jason.DecodeError{}} -> reply(conn, 400, "invalid json")
      _ -> reply(conn, 401, "unauthorized")
    end
  end

  defp read(conn) do
    case BodyLimit.read_limited_body(conn, @max_body) do
      {:ok, raw, conn} -> {:ok, raw, conn}
      {:error, :too_large, conn} -> {:too_large, conn}
      {:error, _reason, _conn} -> :unauthorized
    end
  end

  defp valid_signature?(conn, secret, raw) do
    expected = "sha256=" <> (:crypto.mac(:hmac, :sha256, secret, raw) |> Base.encode16(case: :lower))

    case get_req_header(conn, "x-hub-signature-256") do
      [given | _] -> Plug.Crypto.secure_compare(expected, String.downcase(given))
      _ -> false
    end
  end

  defp uuid?(value), do: is_binary(value) and match?({:ok, _}, Ecto.UUID.cast(value))

  defp reply(conn, status, text) do
    conn
    |> put_resp_header("cache-control", "no-store")
    |> put_status(status)
    |> json(%{status: text})
  end
end
