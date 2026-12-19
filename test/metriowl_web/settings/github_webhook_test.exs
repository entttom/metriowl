defmodule MetriOwlWeb.Settings.GithubWebhookTest do
  # Change add-github-issues-inbox, group 5: webhook endpoint, signature, size limit, deduplication and ping.
  use MetriOwlWeb.ConnCase, async: false
  use Oban.Testing, repo: MetriOwl.Repo

  import MetriOwl.SettingsFixtures
  import MetriOwl.SupportFixtures, only: [github_repo_fixture: 3]

  alias MetriOwl.Settings.GithubApp
  alias MetriOwl.Workers.SupportGitHubEvent

  @secret "webhook-secret-1"

  setup do
    tenant = TestTenants.a()
    app = app_fixture(tenant, %{github_repo: "acme/app-public"})
    github_repo_fixture(tenant, app, %{repo: "acme/app-public"})
    %{tenant: tenant, app: app}
  end

  defp payload(attrs \\ %{}) do
    Map.merge(
      %{
        "action" => "opened",
        "repository" => %{"full_name" => "acme/app-public"},
        "issue" => %{
          "id" => 501,
          "number" => 7,
          "title" => "Crash",
          "body" => "It crashes",
          "state" => "open",
          "labels" => [%{"name" => "bug"}],
          "user" => %{"login" => "octo", "id" => 1, "email" => "x@example.com"},
          "created_at" => "2026-12-01T10:00:00Z",
          "updated_at" => "2026-12-01T10:00:00Z"
        }
      },
      attrs
    )
  end

  defp sign(raw, secret \\ @secret),
    do: "sha256=" <> (:crypto.mac(:hmac, :sha256, secret, raw) |> Base.encode16(case: :lower))

  defp deliver(tenant_id, raw, headers) do
    conn =
      Enum.reduce(headers, build_conn(), fn {k, v}, conn -> put_req_header(conn, k, v) end)
      |> put_req_header("content-type", "application/json")

    post(conn, "/api/github-app/webhook/#{tenant_id}", raw)
  end

  defp event(tenant_id, raw, event \\ "issues", delivery \\ "d-1", signature \\ nil) do
    deliver(tenant_id, raw, [
      {"x-github-event", event},
      {"x-github-delivery", delivery},
      {"x-hub-signature-256", signature || sign(raw)}
    ])
  end

  test "a signed event is accepted, queued once per delivery and noted for the checklist", %{tenant: tenant} do
    github_app_fixture(tenant)
    raw = Jason.encode!(payload())

    assert %{status: 202} = event(tenant.id, raw)
    assert %{status: 202} = event(tenant.id, raw)
    assert [job] = all_enqueued(worker: SupportGitHubEvent)
    assert job.args["delivery"] == "d-1"
    assert job.args["tenant_id"] == tenant.id
    assert job.args["issue"]["labels"] == ["bug"]
    # only the kept fields of the author
    assert job.args["issue"]["user"] == %{"login" => "octo", "id" => 1}
    assert %DateTime{} = GithubApp.get_config(tenant.id).webhook_last_event_at

    assert %{status: 202} = event(tenant.id, raw, "issues", "d-2")
    assert length(all_enqueued(worker: SupportGitHubEvent)) == 2
  end

  test "wrong or missing signature, unknown tenant, no app or no secret: the same 401, nothing changes", ctx do
    %{tenant: tenant} = ctx
    raw = Jason.encode!(payload())

    # no GitHub App
    assert %{status: 401} = event(tenant.id, raw)

    github_app_fixture(tenant)
    assert %{status: 401} = event(tenant.id, raw, "issues", "d-1", sign(raw, "other-secret"))
    assert %{status: 401} = deliver(tenant.id, raw, [{"x-github-event", "issues"}])
    assert %{status: 401} = event(Ecto.UUID.generate(), raw)
    assert %{status: 401} = event("not-a-uuid", raw)
    assert %{status: 401} = event(TestTenants.b().id, raw)

    refute_enqueued(worker: SupportGitHubEvent)
    assert is_nil(GithubApp.get_config(tenant.id).webhook_last_event_at)
  end

  test "an app without webhook secret refuses everything", %{tenant: tenant} do
    github_app_fixture(tenant, webhook_secret: nil)
    assert %{status: 401} = event(tenant.id, Jason.encode!(payload()))
  end

  test "payloads over 1 MB are refused", %{tenant: tenant} do
    github_app_fixture(tenant)
    raw = Jason.encode!(payload(%{"padding" => String.duplicate("x", 1_100_000)}))
    assert %{status: 413} = event(tenant.id, raw)
    refute_enqueued(worker: SupportGitHubEvent)
  end

  test "ping and other events are only acknowledged; repositories not switched on are dropped", %{tenant: tenant} do
    github_app_fixture(tenant)
    raw = Jason.encode!(%{"zen" => "Keep it logically awesome.", "hook_id" => 1})
    assert %{status: 202} = event(tenant.id, raw, "ping")
    assert %DateTime{} = GithubApp.get_config(tenant.id).webhook_last_event_at

    other = Jason.encode!(payload(%{"repository" => %{"full_name" => "acme/other"}}))
    assert %{status: 202} = event(tenant.id, other, "issues", "d-9")

    pr = Jason.encode!(payload(%{"issue" => Map.put(payload()["issue"], "pull_request", %{"url" => "x"})}))
    assert %{status: 202} = event(tenant.id, pr, "issue_comment", "d-10")

    refute_enqueued(worker: SupportGitHubEvent)
  end
end
