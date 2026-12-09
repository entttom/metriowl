defmodule MetriOwl.Support.PushTest do
  # Tasks 8.2, 8.3, 8.4: push credentials, the APNs and FCM clients, push tokens and the delivery job. All provider
  # traffic is stubbed; the keys are throwaway keys.
  use MetriOwl.DataCase, async: false
  use Oban.Testing, repo: MetriOwl.Repo

  import ExUnit.CaptureLog
  import MetriOwl.SupportFixtures

  alias MetriOwl.Accounts.AuditLog
  alias MetriOwl.Support.{Announcements, Push, PushCredential, PushCredentials, PushToken, Team}
  alias MetriOwl.Support.Push.{APNs, FCM}
  alias MetriOwl.Tenancy
  alias MetriOwl.UserError
  alias MetriOwl.Workers.SupportPush

  require Ash.Query

  @apns_token String.duplicate("ab", 32)
  @fcm_token String.duplicate("f", 60)

  setup do
    tenant = TestTenants.a()
    app = app_fixture(tenant)
    on_exit(fn -> File.rm_rf(MetriOwl.Support.Storage.root(tenant.id)) end)

    %{
      tenant: tenant,
      app: app,
      admin: member_actor(tenant, "admin"),
      editor: member_actor(tenant, "editor"),
      installation: installation_fixture(tenant, app, %{locale: "de", announcement_push_opt_in: true})
    }
  end

  # Stubs both providers; every request is sent to the test process; `fun` decides the answer of the push itself.
  defp stub_providers(fun) do
    test = self()

    Req.Test.stub(MetriOwl.ExternalHTTP, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      send(test, {:request, conn.host, conn.request_path, body, conn.req_headers})

      if conn.host == "oauth2.googleapis.com" do
        Req.Test.json(conn, %{"access_token" => "ya29.test-access-token", "expires_in" => 3600})
      else
        fun.(conn, body)
      end
    end)
  end

  defp ok(conn, _body), do: Plug.Conn.send_resp(conn, 200, "{}")
  defp reason(conn, status, reason), do: conn |> Plug.Conn.send_resp(status, Jason.encode!(%{"reason" => reason}))

  defp credential_params(provider, extra \\ %{})

  defp credential_params("apns", extra),
    do:
      Map.merge(
        %{
          "key_id" => "ABC1234567",
          "team_id" => "TEAM123456",
          "bundle_id" => "com.example.app",
          "environment" => "production",
          "private_key" => ec_private_key_pem()
        },
        extra
      )

  defp credential_params("fcm", extra), do: Map.merge(%{"service_account" => service_account_json()}, extra)

  defp tokens(tenant), do: Ash.read!(PushToken, Tenancy.system_opts(tenant.id))

  defp credential_row(tenant, app, provider) do
    PushCredential
    |> Ash.Query.filter(app_id == ^app.id and provider == ^provider)
    |> Ash.read_one!(Tenancy.system_opts(tenant.id))
  end

  defp events(tenant, event),
    do: AuditLog |> Ash.Query.filter(event == ^event) |> Ash.read!(Tenancy.system_opts(tenant.id))

  describe "credentials (8.2)" do
    test "an Apple key is saved encrypted, shown without its secret, and audited without it", ctx do
      %{tenant: tenant, app: app, admin: admin} = ctx
      params = credential_params("apns")
      assert :ok = PushCredentials.save(admin, app.id, "apns", params)

      row = credential_row(tenant, app, "apns")
      refute row.secret_encrypted =~ "PRIVATE KEY"
      assert String.starts_with?(row.secret_encrypted, "v2t.")

      assert MetriOwl.Crypto.decrypt_secret_or_nil(tenant.id, row.secret_encrypted) ==
               String.trim(params["private_key"])

      view = PushCredentials.list(admin, app.id)
      assert %{"key_id" => "ABC1234567", "bundle_id" => "com.example.app"} = view["apns"].config
      assert view["fcm"] == nil
      refute inspect(view) =~ "PRIVATE KEY"
      refute inspect(view) =~ "v2t."

      assert [entry] = events(tenant, "support.push_credentials_updated")
      refute inspect(entry) =~ "PRIVATE KEY"
      refute inspect(entry) =~ row.secret_encrypted
    end

    test "the secret of the system actor only: an admin cannot read it through Ash", ctx do
      %{tenant: tenant, app: app, admin: admin} = ctx
      :ok = PushCredentials.save(admin, app.id, "apns", credential_params("apns"))

      [row] = Ash.read!(PushCredential, Tenancy.opts(admin))
      assert %Ash.ForbiddenField{} = row.secret_encrypted
      assert is_binary(credential_row(tenant, app, "apns").secret_encrypted)
    end

    test "saving again without a secret keeps the old one; with one, replaces it", ctx do
      %{tenant: tenant, app: app, admin: admin} = ctx
      :ok = PushCredentials.save(admin, app.id, "apns", credential_params("apns"))
      before = credential_row(tenant, app, "apns").secret_encrypted
      secret = MetriOwl.Crypto.decrypt_secret_or_nil(tenant.id, before)

      assert :ok =
               PushCredentials.save(
                 admin,
                 app.id,
                 "apns",
                 credential_params("apns", %{"private_key" => "", "bundle_id" => "com.example.other"})
               )

      row = credential_row(tenant, app, "apns")
      assert MetriOwl.Crypto.decrypt_secret_or_nil(tenant.id, row.secret_encrypted) == secret
      assert row.config["bundle_id"] == "com.example.other"

      assert :ok = PushCredentials.save(admin, app.id, "apns", credential_params("apns"))

      refute MetriOwl.Crypto.decrypt_secret_or_nil(tenant.id, credential_row(tenant, app, "apns").secret_encrypted) ==
               secret
    end

    test "broken input is refused with a message that does not repeat the secret", ctx do
      %{app: app, admin: admin} = ctx

      for {provider, params} <- [
            {"apns",
             credential_params("apns", %{
               "private_key" => "-----BEGIN PRIVATE KEY-----\nnot a key\n-----END PRIVATE KEY-----"
             })},
            {"apns", credential_params("apns", %{"key_id" => "x"})},
            {"apns", credential_params("apns", %{"team_id" => ""})},
            {"apns", credential_params("apns", %{"bundle_id" => "not a bundle"})},
            {"apns", credential_params("apns", %{"environment" => "moon"})},
            {"apns", Map.delete(credential_params("apns"), "private_key")},
            {"fcm", %{"service_account" => "{broken"}},
            {"fcm", %{"service_account" => ""}},
            {"nokia", %{}}
          ] do
        assert {:error, %UserError{de: de, en: en}} = PushCredentials.save(admin, app.id, provider, params)
        refute de =~ "not a key" or en =~ "not a key"
      end

      assert PushCredentials.list(admin, app.id) == %{"apns" => nil, "fcm" => nil}
    end

    test "a Google service account is saved; project and e-mail are shown, the key is not", ctx do
      %{tenant: tenant, app: app, admin: admin} = ctx
      params = credential_params("fcm")
      assert :ok = PushCredentials.save(admin, app.id, "fcm", params)
      view = PushCredentials.list(admin, app.id)["fcm"]
      assert view.config["project_id"] == "demo-project"
      refute inspect(view) =~ "PRIVATE KEY"
      refute credential_row(tenant, app, "fcm").secret_encrypted =~ "PRIVATE KEY"
    end

    test "only admins with access to the app manage credentials", ctx do
      %{tenant: tenant, app: app, admin: admin, editor: editor} = ctx
      assert {:error, %UserError{}} = PushCredentials.save(editor, app.id, "apns", credential_params("apns"))

      :ok = PushCredentials.save(admin, app.id, "apns", credential_params("apns"))
      assert PushCredentials.list(editor, app.id) == %{"apns" => nil, "fcm" => nil}
      assert {:error, %UserError{}} = PushCredentials.remove(editor, app.id, "apns")
      assert {:error, %UserError{}} = PushCredentials.test(editor, app.id, "apns")
      assert PushCredentials.configured?(tenant.id, app.id, "apns")
    end

    test "two tenants never see each other's credentials", ctx do
      %{app: app, admin: admin} = ctx
      b = TestTenants.b()
      app_b = app_fixture(b)
      admin_b = member_actor(b, "admin")
      :ok = PushCredentials.save(admin_b, app_b.id, "apns", credential_params("apns"))

      assert PushCredentials.list(admin, app_b.id) == %{"apns" => nil, "fcm" => nil}
      assert {:error, %UserError{}} = PushCredentials.save(admin, app_b.id, "apns", credential_params("apns"))
      assert PushCredentials.configured?(b.id, app_b.id, "apns")
      refute PushCredentials.configured?(ctx.tenant.id, app.id, "apns")
    end

    test "remove deletes the credential, audited; the test asks the provider and records the outcome", ctx do
      %{tenant: tenant, app: app, admin: admin} = ctx
      :ok = PushCredentials.save(admin, app.id, "apns", credential_params("apns"))

      stub_providers(fn conn, _ -> reason(conn, 400, "BadDeviceToken") end)
      assert :ok = PushCredentials.test(admin, app.id, "apns")
      assert %{verified_at: %DateTime{}, last_error: nil} = PushCredentials.list(admin, app.id)["apns"]

      stub_providers(fn conn, _ -> reason(conn, 403, "InvalidProviderToken") end)
      assert {:error, %UserError{en: en}} = PushCredentials.test(admin, app.id, "apns")
      assert en =~ "rejected"
      assert %{last_error: error} = PushCredentials.list(admin, app.id)["apns"]
      assert error != nil

      stub_providers(fn conn, _ -> Plug.Conn.send_resp(conn, 503, "") end)
      assert {:error, %UserError{}} = PushCredentials.test(admin, app.id, "apns")

      assert length(events(tenant, "support.push_tested")) == 3
      assert :ok = PushCredentials.remove(admin, app.id, "apns")
      assert PushCredentials.list(admin, app.id)["apns"] == nil
      assert [_] = events(tenant, "support.push_credentials_removed")
      assert {:error, %UserError{}} = PushCredentials.test(admin, app.id, "apns")
    end
  end

  describe "APNs client (8.3)" do
    setup %{tenant: tenant, app: app, admin: admin} do
      :ok = PushCredentials.save(admin, app.id, "apns", credential_params("apns"))
      {:ok, credential} = PushCredentials.runtime(tenant.id, app.id, "apns")
      %{credential: credential}
    end

    @notification %{title: "New reply", body: "Hello", data: %{"conversation_id" => "c1"}, badge: 2}

    test "sends over HTTP/2 to the right host with topic, ES256 token and payload", %{credential: credential} do
      stub_providers(&ok/2)
      assert :ok = APNs.deliver(credential, @apns_token, "production", @notification)

      assert_receive {:request, "api.push.apple.com", path, body, headers}
      assert path == "/3/device/#{@apns_token}"
      assert {"apns-topic", "com.example.app"} in headers
      assert {"apns-push-type", "alert"} in headers
      [{_, "bearer " <> jwt}] = Enum.filter(headers, &(elem(&1, 0) == "authorization"))

      assert %{"alg" => "ES256", "kid" => "ABC1234567"} =
               jwt |> String.split(".") |> hd() |> Base.url_decode64!(padding: false) |> Jason.decode!()

      assert %{
               "aps" => %{"alert" => %{"title" => "New reply", "body" => "Hello"}, "badge" => 2},
               "conversation_id" => "c1"
             } =
               Jason.decode!(body)

      assert :ok = APNs.deliver(credential, @apns_token, "sandbox", @notification)
      assert_receive {:request, "api.sandbox.push.apple.com", _, _, _}
    end

    test "the provider token is cached between sends", %{credential: credential} do
      stub_providers(&ok/2)
      :ok = APNs.deliver(credential, @apns_token, "production", @notification)
      :ok = APNs.deliver(credential, @apns_token, "production", @notification)
      assert_receive {:request, _, _, _, h1}
      assert_receive {:request, _, _, _, h2}
      assert List.keyfind(h1, "authorization", 0) == List.keyfind(h2, "authorization", 0)
    end

    test "maps the answers of Apple", %{credential: credential} do
      cases = [
        {410, "Unregistered", :unregistered},
        {400, "BadDeviceToken", :unregistered},
        {400, "DeviceTokenNotForTopic", :unregistered},
        {403, "InvalidProviderToken", :rejected},
        {403, "ExpiredProviderToken", :rejected},
        {429, "TooManyRequests", {:retry, :provider_busy}},
        {500, "InternalServerError", {:retry, :provider_busy}},
        {400, "PayloadTooLarge", :failed}
      ]

      for {status, why, expected} <- cases do
        stub_providers(fn conn, _ -> reason(conn, status, why) end)
        assert APNs.deliver(credential, @apns_token, "production", @notification) == expected, "#{status} #{why}"
      end
    end

    test "an expired provider token is renewed once", %{credential: credential} do
      counter = :counters.new(1, [])

      stub_providers(fn conn, _ ->
        :counters.add(counter, 1, 1)
        if :counters.get(counter, 1) == 1, do: reason(conn, 403, "ExpiredProviderToken"), else: ok(conn, nil)
      end)

      assert :ok = APNs.deliver(credential, @apns_token, "production", @notification)
      assert :counters.get(counter, 1) == 2
    end

    test "a transport error is retried by the job", %{credential: credential} do
      Req.Test.stub(MetriOwl.ExternalHTTP, fn conn -> Req.Test.transport_error(conn, :econnrefused) end)
      assert {:retry, :transport} = APNs.deliver(credential, @apns_token, "production", @notification)
    end

    test "the key and the token never appear in a log line", %{credential: credential} do
      log =
        capture_log(fn ->
          stub_providers(fn conn, _ -> reason(conn, 403, "InvalidProviderToken") end)
          APNs.deliver(credential, @apns_token, "production", @notification)
        end)

      refute log =~ "PRIVATE KEY"
      refute log =~ @apns_token
    end
  end

  describe "FCM client (8.3)" do
    setup %{tenant: tenant, app: app, admin: admin} do
      :ok = PushCredentials.save(admin, app.id, "fcm", credential_params("fcm"))
      {:ok, credential} = PushCredentials.runtime(tenant.id, app.id, "fcm")
      %{credential: credential}
    end

    test "fetches an access token with an RS256 assertion and sends the message", %{credential: credential} do
      stub_providers(&ok/2)
      assert :ok = FCM.deliver(credential, @fcm_token, @notification)

      assert_receive {:request, "oauth2.googleapis.com", _, form, _}
      assert form =~ "grant_type=urn"
      assert_receive {:request, "fcm.googleapis.com", "/v1/projects/demo-project/messages:send", body, headers}
      assert {"authorization", "Bearer ya29.test-access-token"} in headers

      assert %{
               "message" => %{
                 "token" => @fcm_token,
                 "notification" => %{"title" => "New reply"},
                 "data" => %{"conversation_id" => "c1"}
               }
             } =
               Jason.decode!(body)
    end

    test "maps the answers of Google", %{credential: credential} do
      cases = [
        {404, :unregistered},
        {401, :rejected},
        {403, :rejected},
        {429, {:retry, :provider_busy}},
        {503, {:retry, :provider_busy}},
        {400, :failed}
      ]

      for {status, expected} <- cases do
        stub_providers(fn conn, _ -> Plug.Conn.send_resp(conn, status, "{}") end)
        # a 401 is retried once with a new token, then it is a rejection
        assert FCM.deliver(credential, @fcm_token, @notification) == expected, "status #{status}"
      end
    end

    test "a refused OAuth request means rejected credentials", %{credential: credential} do
      Req.Test.stub(MetriOwl.ExternalHTTP, fn conn ->
        Plug.Conn.send_resp(conn, 400, ~s({"error":"invalid_grant"}))
      end)

      MetriOwl.Support.Push.TokenCache.drop({:fcm, credential.tenant_id, credential.app_id})
      assert FCM.deliver(credential, @fcm_token, @notification) == :rejected
    end
  end

  describe "token endpoint logic (8.3)" do
    test "valid tokens are stored encrypted, one per installation, replaced by a new one", ctx do
      %{tenant: tenant, installation: installation} = ctx

      assert {:ok, 200, %{provider: "apns", environment: "production"}} =
               Push.put_token(tenant.id, installation, %{"provider" => "apns", "token" => String.upcase(@apns_token)})

      assert [row] = tokens(tenant)
      refute row.token_encrypted =~ @apns_token
      assert MetriOwl.Crypto.decrypt_secret_or_nil(tenant.id, row.token_encrypted) == @apns_token

      assert {:ok, 200, %{provider: "fcm"}} =
               Push.put_token(tenant.id, installation, %{"provider" => "fcm", "token" => @fcm_token})

      assert [%{provider: "fcm"}] = tokens(tenant)
    end

    test "invalid input is refused", ctx do
      %{tenant: tenant, installation: installation} = ctx

      for params <- [
            %{},
            %{"provider" => "wns", "token" => @fcm_token},
            %{"provider" => "apns", "token" => "short"},
            %{"provider" => "apns", "token" => @apns_token, "environment" => "moon"},
            %{"provider" => "fcm", "token" => "has spaces " <> @fcm_token},
            %{"provider" => "fcm", "token" => 12}
          ] do
        assert {:error, :invalid_push_token} = Push.put_token(tenant.id, installation, params)
      end

      assert tokens(tenant) == []
    end

    test "the opt-in for announcements follows the app, delete removes token and opt-in", ctx do
      %{tenant: tenant, app: app} = ctx
      fresh = installation_fixture(tenant, app)

      assert {:ok, 200, %{announcements: true}} =
               Push.put_token(tenant.id, fresh, %{"provider" => "fcm", "token" => @fcm_token, "announcements" => true})

      reloaded = Ash.get!(MetriOwl.Support.SupportInstallation, fresh.id, Tenancy.system_opts(tenant.id))
      assert reloaded.announcement_push_opt_in
      assert :ok = Push.delete_token(tenant.id, reloaded)
      assert tokens(tenant) |> Enum.filter(&(&1.installation_ref == fresh.id)) == []

      refute Ash.get!(MetriOwl.Support.SupportInstallation, fresh.id, Tenancy.system_opts(tenant.id)).announcement_push_opt_in

      assert :ok = Push.delete_token(tenant.id, reloaded)
    end
  end

  describe "push of a reply (8.4)" do
    setup %{tenant: tenant, app: app, admin: admin, installation: installation} do
      :ok = PushCredentials.save(admin, app.id, "apns", credential_params("apns"))
      push_token_fixture(tenant, installation, %{token: @apns_token})
      conversation = conversation_fixture(tenant, app, installation, %{subject: "Crash"})
      message_fixture(tenant, conversation, %{body: "help"})
      %{conversation: conversation}
    end

    test "a reply of the team queues a job; the job pushes a preview with the conversation id", ctx do
      %{tenant: tenant, admin: admin, conversation: conversation} = ctx
      {:ok, %{message: message}} = Team.reply(admin, conversation.id, %{"body" => "Please update to **2.5**"})

      assert_enqueued(worker: SupportPush, args: %{tenant_id: tenant.id, kind: "reply", message_id: message.id})

      stub_providers(&ok/2)
      assert :ok = perform_job(SupportPush, %{tenant_id: tenant.id, kind: "reply", message_id: message.id})
      assert_receive {:request, "api.push.apple.com", _, body, _}

      assert %{
               "conversation_id" => id,
               "aps" => %{"alert" => %{"title" => "Neue Antwort", "body" => text}, "badge" => 1}
             } = Jason.decode!(body)

      assert id == conversation.id
      assert text =~ "Please update"
    end

    test "the text follows the language of the device", ctx do
      %{tenant: tenant, app: app, admin: admin} = ctx
      english = installation_fixture(tenant, app, %{locale: "en-GB"})
      push_token_fixture(tenant, english, %{token: String.duplicate("cd", 32)})
      conversation = conversation_fixture(tenant, app, english)
      message_fixture(tenant, conversation, %{body: "x"})
      {:ok, %{message: message}} = Team.reply(admin, conversation.id, %{"body" => "Hi"})
      stub_providers(&ok/2)
      perform_job(SupportPush, %{tenant_id: tenant.id, kind: "reply", message_id: message.id})
      assert_receive {:request, _, _, body, _}
      assert %{"aps" => %{"alert" => %{"title" => "New reply"}}} = Jason.decode!(body)
    end

    test "internal notes, apps without credentials and installations without a token push nothing", ctx do
      %{tenant: tenant, app: app, admin: admin, conversation: conversation} = ctx
      {:ok, _} = Team.reply(admin, conversation.id, %{"body" => "Note", "internal" => "true"})
      refute_enqueued(worker: SupportPush)

      bare = installation_fixture(tenant, app)
      other = conversation_fixture(tenant, app, bare)
      message_fixture(tenant, other, %{body: "x"})
      {:ok, _} = Team.reply(admin, other.id, %{"body" => "No token here"})
      refute_enqueued(worker: SupportPush)

      app2 = app_fixture(tenant)
      inst2 = installation_fixture(tenant, app2)
      push_token_fixture(tenant, inst2)
      conv2 = conversation_fixture(tenant, app2, inst2)
      message_fixture(tenant, conv2, %{body: "x"})
      {:ok, _} = Team.reply(admin, conv2.id, %{"body" => "App 2 has no credential"})
      refute_enqueued(worker: SupportPush)
    end

    test "a blocked installation gets no reply push", ctx do
      %{tenant: tenant, app: app} = ctx
      blocked = installation_fixture(tenant, app, %{blocked_at: DateTime.utc_now()})
      push_token_fixture(tenant, blocked, %{token: String.duplicate("ee", 32)})
      conversation = conversation_fixture(tenant, app, blocked, %{hidden: true})
      message = message_fixture(tenant, conversation, %{body: "Hello", author_kind: "team"})
      assert :ok = Push.enqueue_reply(tenant.id, conversation, message)
      refute_enqueued(worker: SupportPush)
    end

    test "Unregistered removes the token; a rejected credential is flagged; a busy provider is retried", ctx do
      %{tenant: tenant, app: app, admin: admin, conversation: conversation} = ctx
      {:ok, %{message: message}} = Team.reply(admin, conversation.id, %{"body" => "Hello"})
      args = %{tenant_id: tenant.id, kind: "reply", message_id: message.id}

      stub_providers(fn conn, _ -> reason(conn, 503, "ServiceUnavailable") end)
      assert {:error, _} = perform_job(SupportPush, args)
      assert length(tokens(tenant)) == 1

      stub_providers(fn conn, _ -> reason(conn, 403, "InvalidProviderToken") end)
      assert :ok = perform_job(SupportPush, args)
      assert %{last_error: error} = PushCredentials.list(admin, app.id)["apns"]
      assert error != nil
      assert length(tokens(tenant)) == 1

      stub_providers(fn conn, _ -> reason(conn, 410, "Unregistered") end)
      assert :ok = perform_job(SupportPush, args)
      assert tokens(tenant) == []
    end

    test "the backoff doubles up to five attempts and the job is unique", ctx do
      assert SupportPush.backoff(%Oban.Job{attempt: 1}) == 30
      assert SupportPush.backoff(%Oban.Job{attempt: 3}) == 120
      assert SupportPush.__opts__()[:max_attempts] == 5

      %{tenant: tenant, conversation: conversation, admin: admin} = ctx
      {:ok, %{message: message}} = Team.reply(admin, conversation.id, %{"body" => "Hello"})
      Push.enqueue_reply(tenant.id, conversation, message)
      assert [_] = all_enqueued(worker: SupportPush)
    end

    test "jobs of a disabled or unknown tenant do nothing", ctx do
      stub_providers(fn _, _ -> flunk("no request expected") end)
      assert {:cancel, _} = perform_job(SupportPush, %{tenant_id: ctx.tenant.id, kind: "nonsense"})
      assert {:cancel, _} = perform_job(SupportPush, %{kind: "reply"})
    end
  end

  describe "push of an announcement (8.4)" do
    setup %{tenant: tenant, app: app, admin: admin, installation: installation} do
      :ok = PushCredentials.save(admin, app.id, "fcm", credential_params("fcm"))
      push_token_fixture(tenant, installation, %{provider: "fcm", token: @fcm_token})
      :ok
    end

    defp announce(ctx, extra \\ %{}) do
      {:ok, a} =
        Announcements.create(
          ctx.admin,
          ctx.app.id,
          Map.merge(
            %{
              "title_en" => "Sale",
              "body_en" => "Everything **half price**",
              "title_de" => "Aktion",
              "body_de" => "Alles halb",
              "push" => "true"
            },
            extra
          )
        )

      a
    end

    test "publishing with the push option queues the fan-out once; without the option nothing", ctx do
      %{tenant: tenant, admin: admin} = ctx
      plain = announce(ctx, %{"push" => "false"})
      {:ok, _} = Announcements.publish(admin, plain.id)
      refute_enqueued(worker: SupportPush)

      a = announce(ctx)
      assert {:ok, _} = Announcements.publish(admin, a.id)
      assert_enqueued(worker: SupportPush, args: %{tenant_id: tenant.id, kind: "announcement", announcement_id: a.id})
    end

    test "the fan-out sends to every opted-in installation of the matching audience, in its language, once", ctx do
      %{tenant: tenant, app: app, admin: admin, installation: installation} = ctx

      opted_out = installation_fixture(tenant, app, %{announcement_push_opt_in: false})
      push_token_fixture(tenant, opted_out, %{token: String.duplicate("aa", 32)})
      no_token = installation_fixture(tenant, app, %{announcement_push_opt_in: true})
      english = installation_fixture(tenant, app, %{announcement_push_opt_in: true, locale: "en"})
      push_token_fixture(tenant, english, %{provider: "fcm", token: String.duplicate("g", 60)})
      blocked = installation_fixture(tenant, app, %{announcement_push_opt_in: true, blocked_at: DateTime.utc_now()})
      push_token_fixture(tenant, blocked, %{provider: "fcm", token: String.duplicate("h", 60)})
      seen = installation_fixture(tenant, app, %{announcement_push_opt_in: true})
      push_token_fixture(tenant, seen, %{provider: "fcm", token: String.duplicate("i", 60)})

      a = announce(ctx)
      {:ok, a} = Announcements.publish(admin, a.id)
      Announcements.receipt(tenant.id, seen, a.id, "shown")

      assert :ok = perform_job(SupportPush, %{tenant_id: tenant.id, kind: "announcement", announcement_id: a.id})

      refs =
        all_enqueued(worker: SupportPush, args: %{kind: "announcement_to"})
        |> Enum.map(& &1.args["installation_ref"])
        |> Enum.sort()

      assert refs == Enum.sort([installation.id, english.id, blocked.id])
      _ = {opted_out, no_token}

      # the same fan-out again changes nothing
      assert :ok = perform_job(SupportPush, %{tenant_id: tenant.id, kind: "announcement", announcement_id: a.id})
      assert length(all_enqueued(worker: SupportPush, args: %{kind: "announcement_to"})) == 3
      assert Ash.get!(MetriOwl.Support.Announcement, a.id, Tenancy.system_opts(tenant.id)).push_sent_at

      stub_providers(&ok/2)

      for ref <- refs,
          do:
            assert(
              :ok =
                perform_job(SupportPush, %{
                  tenant_id: tenant.id,
                  kind: "announcement_to",
                  announcement_id: a.id,
                  installation_ref: ref
                })
            )

      bodies =
        for _ <- 1..3 do
          assert_receive {:request, "fcm.googleapis.com", _, body, _}
          Jason.decode!(body)["message"]["notification"]
        end

      assert %{"title" => "Aktion", "body" => "Alles halb"} in bodies
      assert %{"title" => "Sale", "body" => "Everything half price"} in bodies
    end

    test "an audience limit also limits the push", ctx do
      %{tenant: tenant, admin: admin} = ctx
      a = announce(ctx, %{"platforms" => "android"})
      {:ok, a} = Announcements.publish(admin, a.id)
      assert :ok = perform_job(SupportPush, %{tenant_id: tenant.id, kind: "announcement", announcement_id: a.id})
      assert all_enqueued(worker: SupportPush, args: %{kind: "announcement_to"}) == []
    end

    test "a start in the future delays the fan-out; paused, ended or past-window announcements send nothing", ctx do
      %{tenant: tenant, admin: admin, installation: installation} = ctx
      future = DateTime.utc_now() |> DateTime.add(7200) |> DateTime.to_iso8601()
      a = announce(ctx, %{"starts_at" => future})
      {:ok, a} = Announcements.publish(admin, a.id)

      assert {:snooze, seconds} =
               perform_job(SupportPush, %{tenant_id: tenant.id, kind: "announcement", announcement_id: a.id})

      assert seconds > 3000

      {:ok, _} = Announcements.pause(admin, a.id)
      stub_providers(fn _, _ -> flunk("no request expected") end)

      assert :ok =
               perform_job(SupportPush, %{
                 tenant_id: tenant.id,
                 kind: "announcement_to",
                 announcement_id: a.id,
                 installation_ref: installation.id
               })

      assert :ok = perform_job(SupportPush, %{tenant_id: tenant.id, kind: "announcement", announcement_id: a.id})
    end

    test "an installation that read it meanwhile, or lost its opt-in, is skipped", ctx do
      %{tenant: tenant, admin: admin, installation: installation} = ctx
      a = announce(ctx)
      {:ok, a} = Announcements.publish(admin, a.id)
      stub_providers(fn _, _ -> flunk("no request expected") end)
      Announcements.receipt(tenant.id, installation, a.id, "shown")
      args = %{tenant_id: tenant.id, kind: "announcement_to", announcement_id: a.id, installation_ref: installation.id}
      assert :ok = perform_job(SupportPush, args)

      other = installation_fixture(tenant, ctx.app, %{announcement_push_opt_in: false})
      push_token_fixture(tenant, other, %{provider: "fcm", token: String.duplicate("j", 60)})
      assert :ok = perform_job(SupportPush, %{args | installation_ref: other.id})
    end

    test "rejected Google credentials set a warning and stop nothing else", ctx do
      %{tenant: tenant, app: app, admin: admin, installation: installation} = ctx
      a = announce(ctx)
      {:ok, a} = Announcements.publish(admin, a.id)
      stub_providers(fn conn, _ -> Plug.Conn.send_resp(conn, 403, "{}") end)
      args = %{tenant_id: tenant.id, kind: "announcement_to", announcement_id: a.id, installation_ref: installation.id}
      assert :ok = perform_job(SupportPush, args)
      assert %{last_error: error} = PushCredentials.list(admin, app.id)["fcm"]
      assert error != nil
    end
  end
end
