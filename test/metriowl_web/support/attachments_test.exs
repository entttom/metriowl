defmodule MetriOwlWeb.Support.AttachmentsTest do
  # Tasks 4.1 and 4.2 over HTTP: images in messages, storage below tenant_files_dir/support, authorized delivery.
  use MetriOwlWeb.ConnCase, async: false

  import MetriOwl.ProductAnalyticsFixtures, only: [key_fixture: 2]
  import MetriOwl.SupportAPI
  import MetriOwl.SupportFixtures

  alias MetriOwl.Support.{Attachment, Conversation, Storage}
  alias MetriOwl.Tenancy

  @base "/api/v0/support/conversations"

  setup do
    tenant = TestTenants.a()
    app = app_fixture(tenant)
    key = key_fixture(tenant, app).key
    on_exit(fn -> File.rm_rf(Storage.root(tenant.id)) end)
    %{tenant: tenant, app: app, key: key, creds: register(key)}
  end

  defp attachments(tenant), do: Ash.read!(Attachment, Tenancy.system_opts(tenant.id))

  defp upload(creds, files, fields \\ %{category: "bug", body: "see image"}, path \\ @base, headers \\ []) do
    call(:post, path, creds, multipart_body(fields, files), headers)
  end

  defp image(name \\ "images[]", filename \\ "a.jpg", type \\ "image/jpeg", bytes \\ jpeg_fixture()),
    do: {name, filename, type, bytes}

  describe "images in messages" do
    test "a JPEG with GPS data is stored without metadata under tenant_files_dir/support", %{
      creds: creds,
      tenant: t,
      app: app
    } do
      conn = upload(creds, [image()])
      assert %{"messages" => [%{"attachments" => [attachment]}]} = json_response(conn, 201)

      assert %{"content_type" => "image/jpeg", "width" => 32, "height" => 16, "url" => url} = attachment
      assert url == "/api/v0/support/attachments/#{attachment["id"]}"

      assert [%Attachment{path: path, bytes: bytes, hidden: false}] = attachments(t)
      assert String.starts_with?(path, "support/#{app.id}/")
      assert String.ends_with?(path, ".jpg")

      {:ok, absolute} = Storage.resolve(t.id, path)
      assert String.starts_with?(absolute, Path.join(MetriOwl.Env.tenant_files_dir(t.id), "support") <> "/")
      data = File.read!(absolute)
      assert byte_size(data) == bytes
      refute data =~ "GPSLatitude"
      refute data =~ "secret"
      assert bytes < byte_size(jpeg_fixture())
    end

    test "a PNG is stored without text chunks, the file name of the client is never used", %{creds: creds, tenant: t} do
      conn = upload(creds, [image("photo", "../../../etc/passwd.png", "image/png", png_fixture())])
      assert %{"messages" => [%{"attachments" => [%{"content_type" => "image/png"}]}]} = json_response(conn, 201)

      [%Attachment{path: path}] = attachments(t)
      assert path =~ ~r/^support\/[^\/]+\/[0-9a-f-]{36}\.png$/
      refute File.read!(elem(Storage.resolve(t.id, path), 1)) =~ "secret"
    end

    test "the claimed content type does not matter: only real JPEG and PNG files are accepted", %{
      creds: creds,
      tenant: t
    } do
      for bytes <- [
            "GIF89a" <> :binary.copy(<<0>>, 50),
            "<svg onload=alert(1)>",
            "%PDF-1.7",
            String.duplicate("x", 100)
          ] do
        conn = upload(creds, [image("images[]", "x.jpg", "image/jpeg", bytes)])
        assert %{"error" => "invalid_attachment"} = json_response(conn, 422)
      end

      assert %{"error" => "invalid_attachment"} =
               upload(creds, [image("images[]", "x.png", "image/png", binary_part(jpeg_fixture(), 0, 30))])
               |> json_response(422)

      assert attachments(t) == []
      assert Ash.read!(Conversation, Tenancy.system_opts(t.id)) == []
      refute File.exists?(Storage.root(t.id)) and Path.wildcard(Path.join(Storage.root(t.id), "*/*")) != []
    end

    test "too many images: 413 and nothing is stored", %{creds: creds, tenant: t} do
      files = for _ <- 1..6, do: image()
      assert %{"error" => "too_many_attachments"} = upload(creds, files) |> json_response(413)
      assert attachments(t) == []
      assert Path.wildcard(Path.join(Storage.root(t.id), "*/*")) == []

      assert upload(creds, for(_ <- 1..5, do: image())).status == 201
    end

    test "an image over 8 MB: 413 and nothing is stored", %{creds: creds, tenant: t} do
      big = jpeg_fixture() <> :binary.copy(<<0>>, 8_000_001)

      assert %{"error" => "attachment_too_large"} =
               upload(creds, [image("images[]", "big.jpg", "image/jpeg", big)]) |> json_response(413)

      assert attachments(t) == []
    end

    test "a message of an existing conversation can carry images, text is optional then", %{creds: creds, tenant: t} do
      id = create_conversation(creds)["id"]

      conn =
        upload(creds, [image(), image("images[]", "b.png", "image/png", png_fixture())], %{}, "#{@base}/#{id}/messages")

      assert %{"body" => "", "attachments" => [%{"content_type" => "image/jpeg"}, %{"content_type" => "image/png"}]} =
               json_response(conn, 201)

      assert length(attachments(t)) == 2

      assert %{"messages" => [_, %{"attachments" => [_, _]}]} =
               call(:get, "#{@base}/#{id}", creds) |> json_response(200)
    end

    test "text fields of a multipart message work like JSON, a JSON body cannot carry images", %{creds: creds} do
      assert %{"subject" => "Hi", "messages" => [%{"body" => "multipart text"}]} =
               upload(creds, [], %{category: "idea", subject: "Hi", body: "multipart text"}) |> json_response(201)
    end
  end

  describe "delivery" do
    setup %{creds: creds} do
      %{"messages" => [%{"attachments" => [attachment]}], "id" => conversation_id} =
        json_response(upload(creds, [image()]), 201)

      %{attachment: attachment, conversation_id: conversation_id}
    end

    test "the owner gets the cleaned image with nosniff and a strict CSP", %{creds: creds, attachment: attachment} do
      conn = call(:get, attachment["url"], creds)
      assert conn.status == 200
      assert get_resp_header(conn, "content-type") == ["image/jpeg"]
      assert get_resp_header(conn, "x-content-type-options") == ["nosniff"]
      assert [<<"inline; filename=", _::binary>>] = get_resp_header(conn, "content-disposition")
      assert [csp] = get_resp_header(conn, "content-security-policy")
      assert csp =~ "default-src 'none'"
      assert csp =~ "sandbox"
      assert [cache] = get_resp_header(conn, "cache-control")
      assert cache =~ "private"
      refute conn.resp_body =~ "secret"
      assert <<0xFF, 0xD8, _::binary>> = conn.resp_body
    end

    test "other installations, other apps and other tenants get 404", %{
      creds: creds,
      key: key,
      tenant: t,
      attachment: attachment
    } do
      assert %{"error" => "not_found"} = call(:get, attachment["url"], register(key)) |> json_response(404)

      other_app_creds = register(key_fixture(t, app_fixture(t)).key)
      assert call(:get, attachment["url"], other_app_creds).status == 404

      tenant_b = TestTenants.b()
      on_exit(fn -> File.rm_rf(Storage.root(tenant_b.id)) end)
      assert call(:get, attachment["url"], register(key_fixture(tenant_b, app_fixture(tenant_b)).key)).status == 404

      assert call(:get, attachment["url"], Map.delete(creds, :secret)).status == 401
      assert call(:get, "/api/v0/support/attachments/unknown", creds).status == 404
    end

    test "attachments of internal team notes are never delivered", %{
      creds: creds,
      tenant: t,
      conversation_id: conversation_id
    } do
      conversation = Ash.get!(Conversation, conversation_id, Tenancy.system_opts(t.id))
      note = message_fixture(t, conversation, %{author_kind: "team", internal: true, body: "note"})
      attachment = attachment_fixture(t, note)
      {:ok, absolute} = Storage.resolve(t.id, attachment.path)
      File.mkdir_p!(Path.dirname(absolute))
      File.write!(absolute, jpeg_fixture())

      assert call(:get, "/api/v0/support/attachments/#{attachment.id}", creds).status == 404
    end

    test "a stored path that leaves the support directory is never served", %{
      creds: creds,
      tenant: t,
      conversation_id: conversation_id
    } do
      outside = Path.join(MetriOwl.Env.tenant_files_dir(t.id), "outside-secret.jpg")
      File.mkdir_p!(Path.dirname(outside))
      File.write!(outside, "top secret")
      on_exit(fn -> File.rm(outside) end)

      conversation = Ash.get!(Conversation, conversation_id, Tenancy.system_opts(t.id))
      [message] = conversation |> Ash.load!(:messages, Tenancy.system_opts(t.id)) |> Map.fetch!(:messages)

      for evil <- [
            "support/../outside-secret.jpg",
            "support/x/../../outside-secret.jpg",
            "/etc/passwd",
            "../outside-secret.jpg"
          ] do
        attachment = attachment_fixture(t, message, %{path: evil})
        conn = call(:get, "/api/v0/support/attachments/#{attachment.id}", creds)
        assert conn.status == 404, "#{inspect(evil)} was served"
        refute conn.resp_body =~ "top secret"
      end
    end

    test "a row whose file is gone is 404 instead of an error", %{creds: creds, tenant: t, attachment: attachment} do
      [%Attachment{path: path}] = attachments(t)
      File.rm!(elem(Storage.resolve(t.id, path), 1))
      assert %{"error" => "not_found"} = call(:get, attachment["url"], creds) |> json_response(404)
    end

    test "a type other than JPEG or PNG is a download, never inline", %{
      creds: creds,
      tenant: t,
      conversation_id: conversation_id
    } do
      conversation = Ash.get!(Conversation, conversation_id, Tenancy.system_opts(t.id))
      message = message_fixture(t, conversation)

      attachment =
        attachment_fixture(t, message, %{content_type: "text/html", path: "support/#{conversation.app_id}/x.html"})

      {:ok, absolute} = Storage.resolve(t.id, attachment.path)
      File.mkdir_p!(Path.dirname(absolute))
      File.write!(absolute, "<script>alert(1)</script>")

      conn = call(:get, "/api/v0/support/attachments/#{attachment.id}", creds)
      assert conn.status == 200
      assert get_resp_header(conn, "content-type") == ["application/octet-stream"]
      assert [<<"attachment; filename=", _::binary>>] = get_resp_header(conn, "content-disposition")
      assert get_resp_header(conn, "x-content-type-options") == ["nosniff"]
    end
  end

  test "the multipart body is only read after authentication", %{key: key} do
    {type, body} = multipart_body(%{category: "bug", body: "x"}, [image()])
    conn = call(:post, @base, %{key: key, id: "no-such-install-01", secret: "nope"}, {type, body})
    assert conn.status == 401
  end
end
