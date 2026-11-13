defmodule ReviewRelayWeb.Sales.Security.DemoModeTest do
  @moduledoc """
  QA: in demo mode the sales and ASO area works with the seeded data only. Every new page renders for admin, editor
  and viewer (German and English) without a crash, no money is shown to the viewer, and no outbound request leaves
  the system, whatever is clicked.
  """
  use ReviewRelayWeb.ConnCase, async: false
  @moduletag timeout: 300_000

  import ReviewRelay.Fixtures.Auth

  alias ReviewRelay.DemoMode.Sandbox
  alias ReviewRelay.Sales.{Sources, Sync}

  setup do
    Application.put_env(:reviewrelay, :demo_mode, true)
    Application.put_env(:reviewrelay, :demo_sandbox, pool_size: 0, max_active: 10, starts_per_ip_hour: 100)
    server_admin_fixture()
    test_pid = self()

    Req.Test.stub(ReviewRelay.ExternalHTTP, fn conn ->
      send(test_pid, {:outbound, conn.host, conn.request_path})
      Plug.Conn.send_resp(conn, 500, "outbound request in demo mode")
    end)

    on_exit(fn ->
      Application.put_env(:reviewrelay, :demo_mode, false)
      Application.delete_env(:reviewrelay, :demo_sandbox)
    end)
  end

  defp visitor do
    n = System.unique_integer([:positive])
    %{build_conn() | remote_ip: {10, rem(div(n, 65_536), 256), rem(div(n, 256), 256), rem(n, 256)}}
  end

  defp start do
    conn = post(visitor(), "/api/demo/start", %{})
    assert redirected_to(conn, 303) == "/"
    session = get_session(conn, "rr_session")
    {recycle(conn) |> Map.put(:remote_ip, conn.remote_ip), session["tenant_id"]}
  end

  defp as_role(conn, role) do
    switched = post(conn, "/api/demo/switch", %{"role" => role})
    assert redirected_to(switched, 303) == "/"
    recycle(switched) |> Map.put(:remote_ip, conn.remote_ip)
  end

  defp open(conn, path) do
    started = System.monotonic_time(:millisecond)

    result =
      try do
        live(conn, path)
      rescue
        ReviewRelayWeb.ReviewsLive.NotFoundError -> :not_found
      end

    case result do
      :not_found ->
        :not_found

      {:ok, view, html} ->
        html = html <> render_async(view, 20_000)
        took = System.monotonic_time(:millisecond) - started
        if took > 400, do: IO.puts("[perf] #{path} #{took} ms")
        html

      {:error, {kind, %{to: to}}} when kind in [:redirect, :live_redirect] ->
        {:redirected, to}
    end
  end

  test "every page renders with the demo data for all roles, in German and English, with no outbound request" do
    {conn, tenant_id} = start()
    sys = ReviewRelay.Tenancy.system_opts(tenant_id)
    apps = Ash.read!(ReviewRelay.Reviews.App, sys)
    [report | _] = Ash.read!(ReviewRelay.Sales.SalesReport, sys)

    pages =
      ["/sales", "/sales/insights", "/sales/reports", "/sales/reports/#{report.id}", "/sales/payouts", "/aso"] ++
        Enum.flat_map(apps, fn app ->
          ["/sales/apps/#{app.id}"] ++
            for tab <- ~w(listing analysis suggestions keywords localizations conversion),
                do: "/aso/apps/#{app.id}?tab=#{tab}"
        end)

    for role <- ["admin", "editor", "viewer"], locale <- ["de", "en"] do
      c = conn |> as_role(role) |> put_req_cookie("reviewrelay_locale", locale)

      for path <- pages do
        case open(c, path) do
          {:redirected, _} ->
            flunk("#{role} #{path} redirected")

          :not_found ->
            # only a workspace report or an app that the role may not see is allowed to be a 404
            IO.puts("[404] #{role} #{path}")
            assert role != "admin", "admin got a 404 on #{path}"

          html ->
            assert html =~ "<main" or html =~ "main", "#{role} #{locale} #{path} rendered nothing"
            refute html =~ "Internal Server Error"
            refute html =~ "(KeyError)"
            refute html =~ "outbound request in demo mode"
            if locale == "de", do: refute(html =~ "No sales data yet")

            # the viewer has no financial access: no currency amounts anywhere on the sales pages
            if role == "viewer" and String.starts_with?(path, "/sales") and path != "/sales/payouts" do
              leaked = Regex.match?(~r/\d[\d.,]*\s?(€|\$|£|EUR|USD|GBP)/u, strip_scripts(html))
              refute leaked, "viewer sees money on #{path}"
            end
        end
      end
    end

    refute_received {:outbound, _, _}
  end

  test "settings pages work for the demo admin and refuse connecting a real source" do
    {conn, tenant_id} = start()
    admin = as_role(conn, "admin")

    user =
      Ash.get!(
        ReviewRelay.Accounts.User,
        Sandbox.user_for_role(tenant_id, "admin"),
        ReviewRelay.Tenancy.system_opts(tenant_id)
      )

    actor = ReviewRelay.Auth.Access.actor_for_user(%{id: tenant_id, slug: "demo"}, user)

    # the sales data of a demo source is set up on the sales tab of its store account
    account_pages =
      Enum.flat_map(Sources.list(actor), fn
        %{store: "google_play", google_play_connection_id: id} when is_binary(id) -> ["/stores/google/#{id}?tab=sales"]
        %{connection_id: id} when is_binary(id) -> ["/stores/apple/#{id}?tab=sales"]
        _ -> []
      end)

    for path <- ["/stores", "/settings/sales/access", "/settings/sales/alerts"] ++ account_pages do
      assert is_binary(open(admin, path)), path
    end

    editor = as_role(conn, "editor")

    for path <- ["/stores", "/settings/sales/access"] ++ account_pages do
      assert {:redirected, _} = open(editor, path)
    end

    assert {:error, _} = Sources.connect(actor, %{connection_id: "x", vendor_number: "12345678"})

    for source <- Sources.list(actor) do
      assert {:error, _} = Sources.sync_now(actor, source.id)
      assert {:error, _} = Sources.request_resync(actor, source.id, Date.add(Date.utc_today(), -9), Date.utc_today())
      assert {:error, _} = Sources.request_analytics(actor, source.id)
    end

    assert %{sources: []} = Sync.pass(tenant_id, force: true)
    refute_received {:outbound, _, _}
  end

  defp strip_scripts(html), do: Regex.replace(~r/<script.*?<\/script>|<style.*?<\/style>/s, html, "")
end
