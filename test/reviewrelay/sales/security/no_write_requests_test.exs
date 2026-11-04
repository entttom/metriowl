defmodule ReviewRelay.Sales.Security.NoWriteRequestsTest do
  @moduledoc """
  QA: recorded over complete flows, the sales and ASO code never writes at Apple or Google. The only mutating request
  is the explicit admin action "request analytics reports" (`POST /v1/analyticsReportRequests`), and Google's
  insert/delete of an edit that is never committed.
  """
  use ReviewRelay.DataCase, async: false

  import ReviewRelay.SalesAppleFixtures

  alias ReviewRelay.ASO.MetadataSync
  alias ReviewRelay.{ASOFixtures, SalesFixtures}
  alias ReviewRelay.Sales.{Sources, Sync}

  @today ~D[2026-11-04]

  defp write_requests(requests), do: Enum.filter(requests, &(&1.method not in ["GET", "HEAD"]))

  test "a full Apple sales pass, access probe, resync and sync-now only read" do
    tenant = TestTenants.a()
    admin = SalesFixtures.actor_for(tenant, "admin")

    %{source: source} =
      setup_source(tenant, %{
        history_from: ~D[2026-10-30],
        finance_enabled: true,
        analytics_enabled: true,
        subscriptions_enabled: true
      })

    day = ~D[2026-11-03]
    stub_apple(sales_handler(%{day => sales_tsv([sales_row(day)])}))

    Sync.pass(tenant.id, today: @today, force: true, skip_analysis: true)
    Sources.check_access(admin, source.id)
    Sources.request_resync(admin, source.id, ~D[2026-11-01], day)
    Sources.sync_now(admin, source.id)

    seen = requests()
    assert seen != []
    assert write_requests(seen) == []
    assert Enum.all?(seen, &(&1.host == "api.appstoreconnect.apple.com"))
  end

  test "requesting analytics reports is the only POST and goes to the report request endpoint" do
    tenant = TestTenants.a()
    admin = SalesFixtures.actor_for(tenant, "admin")
    %{source: source} = setup_source(tenant)

    stub_apple(fn
      %{method: "GET"} -> {:json, 200, %{data: [], links: %{}}}
      %{method: "POST"} -> {:json, 201, %{data: %{id: "req-1", attributes: %{accessType: "ONGOING"}}}}
    end)

    assert {:ok, _} = Sources.request_analytics(admin, source.id)

    writes = write_requests(requests())
    assert writes != []
    assert Enum.all?(writes, &(&1.method == "POST" and &1.path == "/v1/analyticsReportRequests"))
  end

  test "ASO metadata sync of an Apple app only reads" do
    tenant = TestTenants.a()
    editor = SalesFixtures.actor_for(tenant, "editor")
    app = ASOFixtures.apple_app(tenant)
    ASOFixtures.stub_apple(app.apple_id, %{infos: [], info_localizations: [], versions: [], version_localizations: %{}})

    MetadataSync.sync_app(editor, app.id, rate_limit: false)
    MetadataSync.sync_tenant(tenant.id)

    methods = ASOFixtures.requests() |> Enum.map(&elem(&1, 0)) |> Enum.uniq()
    assert methods != []
    assert methods == ["GET"]
  end

  test "ASO metadata sync of a Google Play app never commits or updates" do
    tenant = TestTenants.a()
    editor = SalesFixtures.actor_for(tenant, "editor")
    app = ASOFixtures.google_app(tenant)
    ASOFixtures.stub_google(app.google_package_name, [%{"language" => "de-DE", "title" => "T"}])

    MetadataSync.sync_app(editor, app.id, rate_limit: false)
    MetadataSync.sync_tenant(tenant.id)

    seen = ASOFixtures.requests()
    assert seen != []

    for {method, path} <- seen do
      refute path =~ ":commit"
      assert method in ["POST", "GET", "DELETE"]
      if method == "POST", do: assert(String.ends_with?(path, "/edits"))
    end
  end
end
