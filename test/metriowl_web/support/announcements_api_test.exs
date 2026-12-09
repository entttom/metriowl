defmodule MetriOwlWeb.Support.AnnouncementsApiTest do
  # Tasks 7.3 and 7.4 over HTTP: `GET /state` carries the due announcement (ETag/304), receipts, images; every scenario
  # of `specs/support/announcements`.
  use MetriOwlWeb.ConnCase, async: false

  import MetriOwl.ProductAnalyticsFixtures, only: [admin_actor: 1, key_fixture: 2]
  import MetriOwl.SupportAPI
  import MetriOwl.SupportFixtures

  alias MetriOwl.Support.{Announcements, Installations, RateLimit, Storage}
  alias MetriOwl.Tenancy

  @state "/api/v0/support/state"

  setup do
    tenant = TestTenants.a()
    app = app_fixture(tenant)
    key = key_fixture(tenant, app).key
    on_exit(fn -> File.rm_rf(Storage.root(tenant.id)) end)

    %{
      tenant: tenant,
      app: app,
      key: key,
      creds: register(key),
      admin: member_actor(tenant, "admin")
    }
  end

  defp etag(conn), do: conn |> get_resp_header("etag") |> hd()
  defp state(creds, headers \\ []), do: call(:get, @state, creds, nil, headers)

  defp receipt(creds, id, kind), do: call(:post, "/api/v0/support/announcements/#{id}/receipt", creds, %{kind: kind})

  defp publish!(admin, app, extra \\ %{}) do
    {:ok, a} =
      Announcements.create(admin, app.id, Map.merge(%{"title_en" => "Hello", "body_en" => "**New** thing"}, extra))

    {:ok, a} = Announcements.publish(admin, a.id)
    a
  end

  test "the state carries the published announcement in the device language", ctx do
    %{creds: creds, admin: admin, app: app} = ctx
    assert %{"announcements" => []} = json_response(state(creds), 200)

    a =
      publish!(admin, app, %{
        "title_de" => "Hallo",
        "body_de" => "Eine neue Sache",
        "cta_label" => "Open",
        "cta_url" => "myapp://x"
      })

    assert %{
             "announcements" => [
               %{
                 "id" => id,
                 "language" => "en",
                 "title" => "Hello",
                 "body" => "**New** thing",
                 "cta" => %{"label" => "Open", "url" => "myapp://x"},
                 "image_path" => nil,
                 "published_at" => _
               }
             ]
           } = json_response(state(creds, [{"accept-language", "en"}]), 200)

    assert id == a.id

    assert %{"announcements" => [%{"title" => "Hallo", "body" => "Eine neue Sache", "language" => "de"}]} =
             json_response(state(creds, [{"accept-language", "de-AT,de;q=0.9"}]), 200)

    # French device, no French text: English
    assert %{"announcements" => [%{"title" => "Hello", "language" => "en"}]} =
             json_response(state(creds, [{"accept-language", "fr-FR"}]), 200)
  end

  test "drafts are not delivered; publishing and pausing change the ETag", ctx do
    %{creds: creds, admin: admin, app: app} = ctx
    first = state(creds)
    tag = etag(first)

    {:ok, a} = Announcements.create(admin, app.id, %{"title_en" => "Hi", "body_en" => "Body"})
    draft = state(creds, [{"if-none-match", tag}])
    assert draft.status == 304

    {:ok, _} = Announcements.publish(admin, a.id)
    published = state(creds, [{"if-none-match", tag}])
    assert published.status == 200
    assert [%{"id" => id}] = json_response(published, 200)["announcements"]
    assert id == a.id
    assert etag(published) != tag
    assert state(creds, [{"if-none-match", etag(published)}]).status == 304

    {:ok, _} = Announcements.pause(admin, a.id)
    paused = state(creds, [{"if-none-match", etag(published)}])
    assert paused.status == 200
    assert %{"announcements" => []} = json_response(paused, 200)
    assert etag(paused) == tag
  end

  test "a changed announcement changes the ETag", ctx do
    %{creds: creds, admin: admin, app: app} = ctx
    a = publish!(admin, app)
    tag = etag(state(creds))
    {:ok, _} = Announcements.update(admin, a.id, %{"title_en" => "Other title", "body_en" => "Body"})
    changed = state(creds, [{"if-none-match", tag}])
    assert changed.status == 200
    assert [%{"title" => "Other title"}] = json_response(changed, 200)["announcements"]
  end

  test "a scheduled start in the future delivers nothing yet, one in the past does", ctx do
    %{creds: creds, admin: admin, app: app} = ctx
    future = DateTime.utc_now() |> DateTime.add(7200) |> DateTime.to_iso8601()
    past = DateTime.utc_now() |> DateTime.add(-7200) |> DateTime.to_iso8601()

    publish!(admin, app, %{"starts_at" => future})
    assert %{"announcements" => []} = json_response(state(creds), 200)

    due = publish!(admin, app, %{"starts_at" => past})
    assert [%{"id" => id}] = json_response(state(creds), 200)["announcements"]
    assert id == due.id
  end

  test "the app reports the display: no later state has the announcement; two due ones come one after the other", ctx do
    %{creds: creds, admin: admin, app: app} = ctx
    first = publish!(admin, app, %{"title_en" => "First"})
    Process.sleep(5)
    second = publish!(admin, app, %{"title_en" => "Second"})

    assert [%{"id" => id1}] = json_response(state(creds), 200)["announcements"]
    assert id1 == first.id

    shown = receipt(creds, first.id, "shown")
    assert %{"id" => _, "kind" => "shown", "recorded" => true} = json_response(shown, 200)

    next = state(creds)
    assert [%{"id" => id2, "title" => "Second"}] = json_response(next, 200)["announcements"]
    assert id2 == second.id

    receipt(creds, second.id, "shown")
    assert %{"announcements" => []} = json_response(state(creds), 200)
    # and it stays gone
    assert %{"announcements" => []} = json_response(state(creds), 200)
  end

  test "a blocked installation gets announcements like everybody else", ctx do
    %{tenant: tenant, app: app, key: key, admin: admin} = ctx
    blocked = register(key)

    tenant.id
    |> Installations.find(app.id, blocked.id)
    |> Ash.Changeset.for_update(:block, %{}, Tenancy.opts(admin_actor(tenant)))
    |> Ash.update!()

    a = publish!(admin, app)
    assert [%{"id" => id}] = json_response(state(blocked), 200)["announcements"]
    assert id == a.id
    assert %{"recorded" => true} = json_response(receipt(blocked, a.id, "shown"), 200)
    assert %{"announcements" => []} = json_response(state(blocked), 200)
  end

  test "announcements of another app or tenant never reach the installation", ctx do
    %{tenant: tenant, creds: creds} = ctx
    announcement_fixture(tenant, app_fixture(tenant))
    other = TestTenants.b()
    announcement_fixture(other, app_fixture(other))
    assert %{"announcements" => []} = json_response(state(creds), 200)
  end

  describe "receipts" do
    test "each kind counts once however often the app reports it; the web shows the counts", ctx do
      %{creds: creds, admin: admin, app: app} = ctx
      a = publish!(admin, app)

      assert %{"recorded" => true} = json_response(receipt(creds, a.id, "shown"), 200)
      assert %{"recorded" => true} = json_response(receipt(creds, a.id, "clicked"), 200)
      assert %{"recorded" => false} = json_response(receipt(creds, a.id, "clicked"), 200)
      assert %{"recorded" => false} = json_response(receipt(creds, a.id, "shown"), 200)
      assert %{"recorded" => true} = json_response(receipt(creds, a.id, "dismissed"), 200)

      assert [%{shown_count: 1, dismissed_count: 1, clicked_count: 1}] = Announcements.list(admin, app.id)
    end

    test "invalid kinds are 422, unknown, draft and foreign announcements 404, and the secret is required", ctx do
      %{tenant: tenant, creds: creds, admin: admin, app: app, key: key} = ctx
      a = publish!(admin, app)

      assert %{"error" => "invalid_receipt"} = json_response(receipt(creds, a.id, "seen"), 422)

      assert %{"error" => "invalid_receipt"} =
               json_response(call(:post, "/api/v0/support/announcements/#{a.id}/receipt", creds, %{}), 422)

      assert %{"error" => "not_found"} = json_response(receipt(creds, Ash.UUID.generate(), "shown"), 404)

      {:ok, draft} = Announcements.create(admin, app.id, %{"title_en" => "D", "body_en" => "D"})
      assert json_response(receipt(creds, draft.id, "shown"), 404)

      foreign = announcement_fixture(tenant, app_fixture(tenant))
      assert json_response(receipt(creds, foreign.id, "shown"), 404)

      assert json_response(receipt(%{creds | secret: "wrong"}, a.id, "shown"), 401)
      assert json_response(receipt(%{key: key}, a.id, "shown"), 401)
      assert json_response(receipt(%{creds | key: "nope"}, a.id, "shown"), 401)
    end

    test "the receipts are rate limited per installation", ctx do
      %{creds: creds, admin: admin, app: app} = ctx
      a = publish!(admin, app)
      previous = Application.get_env(:metriowl, RateLimit)
      Application.put_env(:metriowl, RateLimit, receipts: {2, 60_000})

      on_exit(fn ->
        if previous,
          do: Application.put_env(:metriowl, RateLimit, previous),
          else: Application.delete_env(:metriowl, RateLimit)
      end)

      assert receipt(creds, a.id, "shown").status == 200
      assert receipt(creds, a.id, "shown").status == 200
      conn = receipt(creds, a.id, "shown")
      assert %{"error" => "rate_limited"} = json_response(conn, 429)
      assert [_] = get_resp_header(conn, "retry-after")
    end
  end

  describe "image" do
    test "the image is served to installations of the app with safe headers; nobody else gets it", ctx do
      %{tenant: tenant, creds: creds, admin: admin, app: app, key: key} = ctx

      {:ok, a} =
        Announcements.create(admin, app.id, %{"title_en" => "Pic", "body_en" => "Body"}, %{data: jpeg_fixture()})

      {:ok, a} = Announcements.publish(admin, a.id)
      path = "/api/v0/support/announcements/#{a.id}/image"

      assert [%{"image_path" => ^path}] = json_response(state(creds), 200)["announcements"]

      conn = call(:get, path, creds)
      assert conn.status == 200
      assert get_resp_header(conn, "content-type") |> hd() =~ "image/jpeg"
      assert get_resp_header(conn, "x-content-type-options") == ["nosniff"]
      assert get_resp_header(conn, "content-security-policy") |> hd() =~ "default-src 'none'"
      refute conn.resp_body =~ "secret"

      assert call(:get, path, %{creds | secret: "wrong"}).status == 401
      assert call(:get, "/api/v0/support/announcements/#{Ash.UUID.generate()}/image", creds).status == 404

      other_app = app_fixture(tenant)
      other_key = key_fixture(tenant, other_app).key
      assert call(:get, path, register(other_key)).status == 404
      _ = key

      {:ok, no_image} = Announcements.create(admin, app.id, %{"title_en" => "No", "body_en" => "Image"})
      {:ok, no_image} = Announcements.publish(admin, no_image.id)
      assert call(:get, "/api/v0/support/announcements/#{no_image.id}/image", creds).status == 404
    end

    test "the image of a draft is not served to the app", ctx do
      %{creds: creds, admin: admin, app: app} = ctx

      {:ok, draft} =
        Announcements.create(admin, app.id, %{"title_en" => "Pic", "body_en" => "Body"}, %{data: png_fixture()})

      assert call(:get, "/api/v0/support/announcements/#{draft.id}/image", creds).status == 404
    end
  end
end
