defmodule MetriOwlWeb.Support.StateTest do
  # Task 5.1: GET /api/v0/support/state - unread count, preview, response time, away text, ETag and 304.
  use MetriOwlWeb.ConnCase, async: false

  import MetriOwl.ProductAnalyticsFixtures, only: [admin_actor: 1, key_fixture: 2]
  import MetriOwl.SupportAPI
  import MetriOwl.SupportFixtures

  alias MetriOwl.Support.{Settings, Storage, Team}

  @state "/api/v0/support/state"

  setup do
    tenant = TestTenants.a()
    app = app_fixture(tenant)
    key = key_fixture(tenant, app).key
    on_exit(fn -> File.rm_rf(Storage.root(tenant.id)) end)
    %{tenant: tenant, app: app, key: key, creds: register(key), editor: member_actor(tenant, "editor")}
  end

  defp etag(conn), do: conn |> get_resp_header("etag") |> hd()

  test "an empty state has the defaults and an ETag", %{creds: creds} do
    conn = call(:get, @state, creds, nil, [{"accept-language", "en"}])

    assert %{
             "unread" => 0,
             "conversations" => [],
             "expected_response" => _,
             "settings" => %{"shake_enabled" => _, "screenshot_enabled" => _, "crash_prompt_enabled" => _},
             "announcements" => []
           } = json_response(conn, 200)

    assert etag(conn) =~ ~r/^"[A-Za-z0-9_-]{22}"$/
  end

  test "a matching If-None-Match gives 304 without a body; a change gives a new tag", ctx do
    %{creds: creds, editor: editor} = ctx
    first = call(:get, @state, creds)
    tag = etag(first)

    again = call(:get, @state, creds, nil, [{"if-none-match", tag}])
    assert again.status == 304 and again.resp_body == ""
    assert etag(again) == tag

    %{"id" => id} = create_conversation(creds)
    created = call(:get, @state, creds, nil, [{"if-none-match", tag}])
    assert created.status == 200
    new_tag = etag(created)
    assert new_tag != tag

    {:ok, _} = Team.reply(editor, id, %{"body" => "We are looking into it"})
    replied = call(:get, @state, creds, nil, [{"if-none-match", new_tag}])
    assert replied.status == 200

    assert %{"unread" => 1, "conversations" => [%{"id" => ^id, "unread" => 1, "preview" => "We are looking into it"}]} =
             json_response(replied, 200)

    # reading marks the reply as read and changes the tag again
    assert call(:post, "/api/v0/support/conversations/#{id}/read", creds).status == 200
    read = call(:get, @state, creds, nil, [{"if-none-match", etag(replied)}])
    assert read.status == 200
    assert %{"unread" => 0, "conversations" => []} = json_response(read, 200)
  end

  test "internal notes are never unread; other installations see nothing of it", ctx do
    %{creds: creds, editor: editor, key: key} = ctx
    %{"id" => id} = create_conversation(creds)
    {:ok, _} = Team.reply(editor, id, %{"body" => "private", "internal" => "true"})
    assert %{"unread" => 0} = call(:get, @state, creds) |> json_response(200)

    {:ok, _} = Team.reply(editor, id, %{"body" => "public"})
    stranger = register(key)
    assert %{"unread" => 0, "conversations" => []} = call(:get, @state, stranger) |> json_response(200)
  end

  test "response time and away text follow settings and language", ctx do
    %{app: app, tenant: tenant, creds: creds} = ctx
    admin = member_actor(tenant, "admin")

    assert :ok =
             Settings.update(admin, app.id, %{
               "expected_response" => "few_hours",
               "away_text_de" => "Wir sind im Urlaub",
               "away_text_en" => "We are on holiday",
               "shake_enabled" => "false"
             })

    de = call(:get, @state, creds, nil, [{"accept-language", "de-AT"}]) |> json_response(200)
    en = call(:get, @state, creds, nil, [{"accept-language", "en-US"}]) |> json_response(200)
    assert de["away_text"] == "Wir sind im Urlaub" and en["away_text"] == "We are on holiday"
    assert de["expected_response"] == "few_hours" and de["expected_response_text"] =~ "Stunden"
    assert en["expected_response_text"] =~ "hours"
    assert %{"settings" => %{"shake_enabled" => false}} = de

    # a settings change moves the tag
    tag = etag(call(:get, @state, creds, nil, [{"accept-language", "en"}]))
    assert :ok = Settings.update(admin, app.id, %{"away_text_en" => "Back soon"})
    assert call(:get, @state, creds, nil, [{"accept-language", "en"}, {"if-none-match", tag}]).status == 200
  end

  test "the state bucket answers 429 with Retry-After, 304 counts too", %{creds: creds} do
    previous = Application.get_env(:metriowl, MetriOwl.Support.RateLimit)
    Application.put_env(:metriowl, MetriOwl.Support.RateLimit, state: {2, 3_600_000})

    on_exit(fn ->
      if previous,
        do: Application.put_env(:metriowl, MetriOwl.Support.RateLimit, previous),
        else: Application.delete_env(:metriowl, MetriOwl.Support.RateLimit)
    end)

    tag = etag(call(:get, @state, creds))
    assert call(:get, @state, creds, nil, [{"if-none-match", tag}]).status == 304
    limited = call(:get, @state, creds)
    assert %{"error" => "rate_limited"} = json_response(limited, 429)
    assert [_] = get_resp_header(limited, "retry-after")
  end

  test "credentials are required", %{creds: creds} do
    assert call(:get, @state, Map.put(creds, :secret, "wrong")).status == 401
    assert call(:get, @state, Map.delete(creds, :id)).status in [400, 401]
    assert call(:get, @state, %{}).status in [400, 401]
  end

  test "hidden content of a blocked installation looks like any other state", ctx do
    %{creds: creds, tenant: tenant} = ctx
    id = create_conversation(creds)["id"]
    admin = admin_actor(tenant)

    {:ok, _} =
      Team.block(admin, hd(Ash.read!(MetriOwl.Support.SupportInstallation, MetriOwl.Tenancy.system_opts(tenant.id))).id)

    assert %{"unread" => 0, "conversations" => []} = call(:get, @state, creds) |> json_response(200)
    assert id
  end
end
