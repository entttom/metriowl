defmodule MetriOwlWeb.Public.MetaControllerTest do
  @moduledoc "`GET /api/v1/meta` (spec mobile/server-compatibility)."
  use MetriOwlWeb.ConnCase, async: false

  setup do
    previous = Enum.map([:mobile_apps, :push_relay_url], &{&1, Application.get_env(:metriowl, &1)})
    limits = Application.get_env(:metriowl, MetriOwlWeb.Plugs.MachineRateLimit)

    on_exit(fn ->
      Enum.each(previous, fn
        {key, nil} -> Application.delete_env(:metriowl, key)
        {key, value} -> Application.put_env(:metriowl, key, value)
      end)

      if limits,
        do: Application.put_env(:metriowl, MetriOwlWeb.Plugs.MachineRateLimit, limits),
        else: Application.delete_env(:metriowl, MetriOwlWeb.Plugs.MachineRateLimit)
    end)

    Application.put_env(:metriowl, :mobile_apps, true)
    Application.put_env(:metriowl, :push_relay_url, "https://push.metriowl.com")
    :ok
  end

  test "answers without a credential with version, API level, capabilities, relay and demo flag", %{conn: conn} do
    conn = get(conn, "/api/v1/meta")
    body = json_response(conn, 200)

    assert %{
             "data" => %{
               "service" => "metriowl",
               "version" => version,
               "apiLevel" => 3,
               "capabilities" => caps,
               "demo" => false,
               "push" => %{"relay" => "https://push.metriowl.com"},
               "supportImages" => %{
                 "formats" => ["image/jpeg", "image/png"],
                 "maxBytes" => 8_000_000,
                 "maxImagesPerReply" => 5
               }
             }
           } = body

    assert is_binary(version)
    assert "device-sign-in" in caps

    for cap <-
          ~w(review-notes rating-distribution usage-read anomaly-acknowledge sales-goal-read support-message-paging
             support-apps insights-app-filter last-day support-reply-images support-github),
        do: assert(cap in caps, cap)

    assert get_resp_header(conn, "cache-control") == ["public, max-age=300"]
  end

  test "a workspace switching mobile apps off changes nothing in the answer", %{conn: conn} do
    before = conn |> get("/api/v1/meta") |> json_response(200)
    tenant = TestTenants.a()

    Ecto.Adapters.SQL.query!(
      MetriOwl.Repo,
      """
      INSERT INTO oauth_tenant_settings (tenant_id, enabled, mobile_enabled, updated_at)
      VALUES ($1, false, false, now()) ON CONFLICT (tenant_id) DO UPDATE SET mobile_enabled = false
      """,
      [tenant.id]
    )

    after_switch = build_conn() |> get("/api/v1/meta") |> json_response(200)
    assert after_switch == before
    text = Jason.encode!(after_switch)
    refute text =~ to_string(tenant.slug)
    refute text =~ tenant.id
  end

  test "is cacheable and limited per origin", %{conn: conn} do
    Application.put_env(:metriowl, MetriOwlWeb.Plugs.MachineRateLimit, ip: 2)
    ip = "203.0.113.#{System.unique_integer([:positive]) |> rem(250)}"
    call = fn -> build_conn() |> Map.put(:remote_ip, ip |> String.to_charlist() |> :inet.parse_address() |> elem(1)) end

    assert call.() |> get("/api/v1/meta") |> json_response(200)
    assert call.() |> get("/api/v1/meta") |> json_response(200)
    limited = call.() |> get("/api/v1/meta")
    assert limited.status == 429
    assert [_seconds] = get_resp_header(limited, "retry-after")
    _ = conn
  end

  test "is described in OpenAPI as an operation without credential", %{conn: conn} do
    doc = conn |> get("/api/v1/openapi.json") |> json_response(200)
    assert %{"security" => [], "operationId" => "meta_get"} = meta = doc["paths"]["/v1/meta"]["get"]

    data = get_in(meta, ["responses", "200", "content", "application/json", "schema", "properties", "data"])

    assert %{"formats" => _, "maxBytes" => _, "maxImagesPerReply" => _} =
             get_in(data, ["properties", "supportImages", "properties"])
  end
end
