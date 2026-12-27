defmodule MetriOwlWeb.Support.AnonymousAnnouncementsTest do
  # Change `add-anonymous-announcements`: announcements for apps that create no installation id.
  use MetriOwlWeb.ConnCase, async: false

  import MetriOwl.ProductAnalyticsFixtures, only: [key_fixture: 2]
  import MetriOwl.SupportAPI
  import MetriOwl.SupportFixtures

  alias MetriOwl.Insights.SQL
  alias MetriOwl.Support.{Announcements, RateLimit, Storage}

  @base "/api/v0/support/anonymous/announcements"

  setup do
    tenant = TestTenants.a()
    app = app_fixture(tenant)
    on_exit(fn -> File.rm_rf(Storage.root(tenant.id)) end)
    %{tenant: tenant, app: app, key: key_fixture(tenant, app).key, admin: member_actor(tenant, "admin")}
  end

  defp publish!(admin, app, extra \\ %{}, image \\ nil) do
    params = Map.merge(%{"title_en" => "Hello", "body_en" => "New thing"}, extra)
    {:ok, a} = Announcements.create(admin, app.id, params, image)
    {:ok, a} = Announcements.publish(admin, a.id)
    a
  end

  defp list(key, query \\ "?platform=ios&app_version=1.2.0", language \\ "en") do
    conn = call(:get, @base <> query, %{key: key}, nil, [{"accept-language", language}])
    json_response(conn, 200)["announcements"]
  end

  defp ids(announcements), do: Enum.map(announcements, & &1["id"])
  defp receipt(key, id, kind), do: call(:post, "#{@base}/#{id}/receipt", %{key: key}, %{kind: kind})

  defp installations(tenant) do
    SQL.run(tenant.id, fn -> MetriOwl.Repo.query!("SELECT count(*) FROM support_installations") |> SQL.scalar() end)
  end

  test "lists every published announcement, oldest first, in the device language", ctx do
    %{key: key, admin: admin, app: app} = ctx
    assert list(key) == []

    first = publish!(admin, app, %{"title_de" => "Hallo", "body_de" => "Neu"})
    Process.sleep(5)
    second = publish!(admin, app, %{"cta_label" => "Open", "cta_url" => "myapp://x"})
    {:ok, _draft} = Announcements.create(admin, app.id, %{"title_en" => "Draft", "body_en" => "Draft"})

    assert [%{"title" => "Hello", "language" => "en", "image_path" => nil, "cta" => nil}, %{"cta" => cta}] =
             found = list(key)

    assert ids(found) == [first.id, second.id]
    assert cta == %{"label" => "Open", "url" => "myapp://x"}
    assert [%{"title" => "Hallo", "language" => "de"}, %{"language" => "en"}] = list(key, "", "de-AT")
  end

  test "platform, version and language restrict; an unknown fact does not match", ctx do
    %{key: key, admin: admin, app: app} = ctx
    a = publish!(admin, app, %{"platforms" => "ios", "min_version" => "1.2", "max_version" => "1.2"})

    assert ids(list(key)) == [a.id]
    assert ids(list(key, "?platform=iOS&app_version=1.2.9")) == [a.id]
    assert list(key, "?platform=android&app_version=1.2") == []
    assert list(key, "?platform=ios&app_version=1.1.0") == []
    assert list(key, "?platform=ios&app_version=1.3") == []
    assert list(key, "") == []
    assert list(key, "?platform[]=ios&app_version[a]=1.2") == []

    german = publish!(admin, app, %{"languages" => "de"})
    assert ids(list(key)) == [a.id]
    assert german.id in ids(list(key, "", "de"))
  end

  test "announcements restricted by country or feature flag are never listed", ctx do
    %{key: key, admin: admin, app: app} = ctx
    publish!(admin, app, %{"countries" => "AT"})
    publish!(admin, app, %{"flag" => "new_checkout"})
    assert list(key, "?platform=ios&app_version=1.2&country=AT&new_checkout=true") == []
  end

  test "the time window, pausing and ending apply", ctx do
    %{key: key, admin: admin, app: app} = ctx
    at = fn seconds -> DateTime.utc_now() |> DateTime.add(seconds) |> DateTime.to_iso8601() end
    publish!(admin, app, %{"starts_at" => at.(3600)})
    a = publish!(admin, app, %{"starts_at" => at.(-3600), "ends_at" => at.(3600)})
    assert ids(list(key)) == [a.id]

    {:ok, _} = Announcements.pause(admin, a.id)
    assert list(key) == []
    {:ok, _} = Announcements.publish(admin, a.id)
    assert ids(list(key)) == [a.id]
    {:ok, _} = Announcements.finish(admin, a.id)
    assert list(key) == []
  end

  test "with more than 20 the newest stay reachable", ctx do
    %{tenant: tenant, key: key, app: app} = ctx
    now = DateTime.utc_now()

    all =
      for n <- 22..1//-1, do: announcement_fixture(tenant, app, %{published_at: DateTime.add(now, -n, :second)}).id

    assert ids(list(key)) == Enum.drop(all, 2)
  end

  test "only the app of the key; an unknown and a missing key are 401", ctx do
    %{tenant: tenant, key: key, admin: admin, app: app} = ctx
    announcement_fixture(tenant, app_fixture(tenant))
    other = TestTenants.b()
    announcement_fixture(other, app_fixture(other))
    assert list(key) == []

    a = publish!(admin, app)

    for creds <- [%{}, %{key: "A-SH-UNKNOWN"}] do
      assert call(:get, @base, creds).status == 401
      assert call(:get, "#{@base}/#{a.id}/image", creds).status == 401
      assert call(:post, "#{@base}/#{a.id}/receipt", creds, %{kind: "shown"}).status == 401
    end
  end

  test "reports raise a sum next to the installations and store nothing about the device", ctx do
    %{tenant: tenant, key: key, admin: admin, app: app} = ctx
    a = publish!(admin, app)
    before = installations(tenant)

    for kind <- ~w(shown shown dismissed clicked) do
      assert json_response(receipt(key, a.id, kind), 200) == %{"id" => a.id, "kind" => kind}
    end

    list(key)
    assert installations(tenant) == before

    receipts =
      SQL.run(tenant.id, fn ->
        MetriOwl.Repo.query!("SELECT count(*) FROM support_announcement_receipts WHERE announcement_id = $1", [a.id])
        |> SQL.scalar()
      end)

    assert receipts == 0

    creds = register(key)
    assert call(:post, "/api/v0/support/announcements/#{a.id}/receipt", creds, %{kind: "clicked"}).status == 200

    assert [%{shown_count: 3, dismissed_count: 1, clicked_count: 2, updated_at: updated_at}] =
             Announcements.list(admin, app.id)

    assert updated_at == a.updated_at
  end

  test "invalid kinds are 422; unknown, draft and foreign announcements 404", ctx do
    %{tenant: tenant, key: key, admin: admin, app: app} = ctx
    a = publish!(admin, app)
    assert %{"error" => "invalid_receipt"} = json_response(receipt(key, a.id, "seen"), 422)
    assert %{"error" => "invalid_receipt"} = json_response(receipt(key, a.id, ["shown"]), 422)
    assert %{"error" => "not_found"} = json_response(receipt(key, Ash.UUID.generate(), "shown"), 404)

    {:ok, draft} = Announcements.create(admin, app.id, %{"title_en" => "D", "body_en" => "D"})
    assert receipt(key, draft.id, "shown").status == 404
    foreign = announcement_fixture(tenant, app_fixture(tenant))
    assert receipt(key, foreign.id, "shown").status == 404
  end

  test "reports are rate limited per app key", ctx do
    %{key: key, admin: admin, app: app} = ctx
    a = publish!(admin, app)
    previous = Application.get_env(:metriowl, RateLimit)
    Application.put_env(:metriowl, RateLimit, anonymous_receipts: {1, 60_000})

    on_exit(fn ->
      if previous,
        do: Application.put_env(:metriowl, RateLimit, previous),
        else: Application.delete_env(:metriowl, RateLimit)
    end)

    assert receipt(key, a.id, "shown").status == 200
    conn = receipt(key, a.id, "shown")
    assert %{"error" => "rate_limited"} = json_response(conn, 429)
    assert [_] = get_resp_header(conn, "retry-after")
  end

  test "the image needs only the app key and carries safe headers; a draft has none", ctx do
    %{tenant: tenant, key: key, admin: admin, app: app} = ctx
    a = publish!(admin, app, %{}, %{data: jpeg_fixture()})
    path = "#{@base}/#{a.id}/image"
    assert [%{"image_path" => ^path}] = list(key)

    conn = call(:get, path, %{key: key})
    assert conn.status == 200
    assert get_resp_header(conn, "content-type") |> hd() =~ "image/jpeg"
    assert get_resp_header(conn, "x-content-type-options") == ["nosniff"]
    assert get_resp_header(conn, "content-security-policy") |> hd() =~ "default-src 'none'"

    assert call(:get, path, %{key: key_fixture(tenant, app_fixture(tenant)).key}).status == 404

    {:ok, draft} =
      Announcements.create(admin, app.id, %{"title_en" => "D", "body_en" => "D"}, %{data: png_fixture()})

    assert call(:get, "#{@base}/#{draft.id}/image", %{key: key}).status == 404
    # The image with an installation still needs the secret.
    assert call(:get, "/api/v0/support/announcements/#{a.id}/image", %{key: key}).status == 401
  end
end
