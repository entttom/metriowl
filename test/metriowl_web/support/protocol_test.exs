defmodule MetriOwlWeb.Support.ProtocolTest do
  @moduledoc """
  Task 10.1: `docs/SUPPORT_PROTOCOL.md` and its recorded examples. Every JSON file in
  `test/support/fixtures/support_protocol/` holds one request of the app protocol (`/api/v0/support/*`) and the answer
  the server gave; the Swift and Kotlin SDKs run their parsers against the same files. This test sends each request to
  the real endpoint and checks the real answer against the recorded one:

    * the status code and the headers named in the file (`"<present>"` = any value),
    * the body by shape: the same keys at every level and the same JSON types; ids, timestamps and texts are ignored.
      A `null` in the file stands for a field that may be absent of a value (any type is accepted); an empty list stands
      for a list of anything; a list with entries pins the shape of every entry to the first one.

  A fixture file has `name`, `description`, `request` (`method`, `path`, `headers`, and `body` or `multipart`) and
  `response` (`status`, `headers`, `body`). Placeholders in `{braces}` in the request are filled per test (app key,
  installation id and secret, conversation id, …). To re-record the answers after a protocol change:
  `RECORD_SUPPORT_PROTOCOL=1 mix test test/metriowl_web/support/protocol_test.exs`, then review the diff.

  It also checks that the document names every route and every error code of the protocol and every fixture.
  """
  use MetriOwlWeb.ConnCase, async: false

  import MetriOwl.ProductAnalyticsFixtures, only: [key_fixture: 2]
  import MetriOwl.SupportAPI, only: [create_conversation: 1, register: 1]
  import MetriOwl.SupportFixtures, only: [jpeg_fixture: 0, member_actor: 2, multipart_body: 2]

  alias MetriOwl.Support.{Announcements, AppErrors, RateLimit, Storage, Team}

  @dir Path.expand("../../support/fixtures/support_protocol", __DIR__)
  @doc_file Path.expand("../../../docs/SUPPORT_PROTOCOL.md", __DIR__)
  @files @dir |> Path.join("*.json") |> Path.wildcard() |> Enum.sort()

  for file <- @files, do: @external_resource(file)

  @uuid ~r/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/
  @iso ~r/^\d{4}-\d\d-\d\dT[\d:.]+Z$/
  @sample_time "2026-12-09T10:00:00.000000Z"
  @sample_secret "EXAMPLE-INSTALLATION-SECRET-0123456789ab"
  @apns_token String.duplicate("ab", 32)

  setup do
    tenant = TestTenants.a()
    app = app_fixture(tenant)
    key = key_fixture(tenant, app).key
    previous = Application.get_env(:metriowl, RateLimit)
    on_exit(fn -> restore(previous) end)
    on_exit(fn -> File.rm_rf(Storage.root(tenant.id)) end)

    %{
      tenant: tenant,
      app: app,
      key: key,
      editor: member_actor(tenant, "editor"),
      admin: member_actor(tenant, "admin")
    }
  end

  defp restore(nil), do: Application.delete_env(:metriowl, RateLimit)
  defp restore(value), do: Application.put_env(:metriowl, RateLimit, value)

  for file <- @files do
    name = file |> Path.basename(".json") |> String.replace(~r/^\d+_/, "")

    test "fixture #{name} matches the real answer", ctx do
      path = unquote(file)
      fixture = path |> File.read!() |> Jason.decode!()
      bindings = prepare(unquote(name), ctx)
      conn = send_request(fixture["request"], bindings)
      actual = actual(conn)

      if System.get_env("RECORD_SUPPORT_PROTOCOL") == "1" do
        record(path, fixture, actual)
      else
        compare(fixture["response"] || flunk("#{unquote(name)} has no recorded response"), actual)
      end
    end
  end

  # ------------------------------------------------------------------------------------------------ scenarios

  defp creds(%{key: key}) do
    creds = register(key)
    %{"app_key" => key, "installation_id" => creds.id, "installation_secret" => creds.secret, creds: creds}
  end

  defp prepare("register", %{key: key}), do: %{"app_key" => key, "installation_id" => "sdk-demo-installation-01"}
  defp prepare("error_missing_app_key", _ctx), do: %{}
  defp prepare("error_invalid_app_key", _ctx), do: %{}

  defp prepare("anonymous_announcements", %{key: key} = ctx) do
    publish_announcement(ctx)
    %{"app_key" => key}
  end

  defp prepare("anonymous_announcement_receipt", %{key: key} = ctx),
    do: %{"app_key" => key, "announcement_id" => publish_announcement(ctx).id}

  defp prepare("push_token_put", ctx), do: ctx |> creds() |> Map.put("apns_token", @apns_token)

  defp prepare("state_with_unread_and_announcement", ctx) do
    bindings = creds(ctx)
    conversation = create_conversation(bindings.creds)
    {:ok, _} = Team.reply(ctx.editor, conversation["id"], %{"body" => "We are looking into it."})
    publish_announcement(ctx)

    :ok =
      MetriOwl.Support.Settings.update(ctx.admin, ctx.app.id, %{
        "expected_response" => "few_hours",
        "away_text_en" => "We are away until Monday.",
        "away_text_de" => "Wir sind bis Montag nicht da."
      })

    bindings
  end

  defp prepare("state_not_modified", ctx) do
    bindings = creds(ctx)
    conn = get_state(bindings.creds)
    Map.put(bindings, "etag", conn |> get_resp_header("etag") |> hd())
  end

  defp prepare("announcement_receipt", ctx) do
    announcement = publish_announcement(ctx)
    ctx |> creds() |> Map.put("announcement_id", announcement.id)
  end

  defp prepare("conversation_list", ctx), do: with_conversation(ctx, reply: true)
  defp prepare("conversation_read", ctx), do: with_conversation(ctx, reply: true)
  defp prepare("conversation_get", ctx), do: with_conversation(ctx, reply: true, image: true)
  defp prepare("conversation_rating", ctx), do: with_conversation(ctx, resolved: true)

  defp prepare("error_rate_limited", ctx) do
    bindings = with_conversation(ctx, [])

    Application.put_env(
      :metriowl,
      RateLimit,
      Keyword.put(Application.get_env(:metriowl, RateLimit, []), :messages, {1, 3_600_000})
    )

    conn =
      MetriOwl.SupportAPI.call(
        :post,
        "/api/v0/support/conversations/#{bindings["conversation_id"]}/messages",
        bindings.creds,
        %{body: "First message"}
      )

    201 = conn.status
    bindings
  end

  defp prepare(name, ctx) when name in ["message_send", "error_rating_not_allowed"], do: with_conversation(ctx, [])
  defp prepare(_name, ctx), do: creds(ctx)

  defp with_conversation(ctx, opts) do
    bindings = creds(ctx)
    conversation = create_conversation(bindings.creds)
    id = conversation["id"]

    if opts[:reply] || opts[:image] do
      uploads = if opts[:image], do: [%{data: jpeg_fixture()}], else: []
      {:ok, _} = Team.reply(ctx.editor, id, %{"body" => "We are looking into it."}, uploads)
    end

    if opts[:resolved], do: {:ok, _} = Team.set_status(ctx.editor, id, "resolved")
    Map.put(bindings, "conversation_id", id)
  end

  defp publish_announcement(%{admin: admin, app: app}) do
    {:ok, announcement} =
      Announcements.create(
        admin,
        app.id,
        %{
          "title_en" => "Dark mode is here",
          "body_en" => "Switch it on in the settings.",
          "title_de" => "Der dunkle Modus ist da",
          "body_de" => "Schalte ihn in den Einstellungen ein.",
          "cta_label" => "Open settings",
          "cta_url" => "https://example.com/settings"
        },
        %{data: jpeg_fixture()}
      )

    {:ok, announcement} = Announcements.publish(admin, announcement.id)
    announcement
  end

  defp get_state(creds), do: MetriOwl.SupportAPI.call(:get, "/api/v0/support/state", creds)

  # ------------------------------------------------------------------------------------------------ request

  defp send_request(request, bindings) do
    request = substitute(request, bindings)

    headers =
      for {name, value} <- request["headers"] || %{}, do: {String.downcase(name), value}

    {headers, payload} =
      cond do
        is_map(request["multipart"]) ->
          {type, body} = multipart(request["multipart"])
          {List.keystore(headers, "content-type", 0, {"content-type", type}), body}

        is_map(request["body"]) ->
          {headers, Jason.encode!(request["body"])}

        true ->
          {headers, nil}
      end

    conn = Enum.reduce(headers, build_conn(), fn {name, value}, conn -> put_req_header(conn, name, value) end)
    dispatch(conn, MetriOwlWeb.Endpoint, request["method"], request["path"], payload)
  end

  defp multipart(%{"fields" => fields, "files" => files}) do
    files = for file <- files, do: {file["field"], file["filename"], file["content_type"], content(file["content"])}
    multipart_body(fields, files)
  end

  defp content("jpeg"), do: jpeg_fixture()

  defp substitute(value, bindings) when is_binary(value) do
    Regex.replace(~r/\{([a-z_]+)\}/, value, fn whole, name ->
      case Map.get(bindings, name) do
        text when is_binary(text) -> text
        _ -> whole
      end
    end)
  end

  defp substitute(value, bindings) when is_map(value), do: Map.new(value, fn {k, v} -> {k, substitute(v, bindings)} end)
  defp substitute(value, bindings) when is_list(value), do: Enum.map(value, &substitute(&1, bindings))
  defp substitute(value, _bindings), do: value

  # ------------------------------------------------------------------------------------------------ answer

  @kept_headers ~w(cache-control content-type etag retry-after)

  defp actual(conn) do
    headers =
      for name <- @kept_headers, value = conn |> get_resp_header(name) |> List.first(), into: %{} do
        {name, if(name in ["etag", "retry-after"], do: "<present>", else: value)}
      end

    body =
      case conn.resp_body do
        "" -> nil
        text -> Jason.decode!(text)
      end

    %{"status" => conn.status, "headers" => headers, "body" => body}
  end

  defp compare(expected, actual) do
    assert actual["status"] == expected["status"], "status #{actual["status"]}, recorded #{expected["status"]}"

    for {name, value} <- expected["headers"] || %{} do
      assert Map.has_key?(actual["headers"], name), "header #{name} is missing"
      if value != "<present>", do: assert(actual["headers"][name] == value, "header #{name}")
    end

    # Headers the recording did not know must not appear unannounced either.
    assert Enum.sort(Map.keys(actual["headers"])) == Enum.sort(Map.keys(expected["headers"] || %{}))

    case {expected["body"], actual["body"]} do
      {nil, nil} -> :ok
      {nil, body} -> flunk("unexpected body #{inspect(body)}")
      {_, nil} -> flunk("the answer has no body")
      {recorded, body} -> assert_shape(recorded, body, "$")
    end
  end

  defp assert_shape(nil, _actual, _path), do: :ok

  defp assert_shape(%{} = expected, %{} = actual, path) do
    assert Enum.sort(Map.keys(expected)) == Enum.sort(Map.keys(actual)), "keys differ at #{path}"
    for {key, value} <- expected, do: assert_shape(value, actual[key], "#{path}.#{key}")
  end

  defp assert_shape([], actual, path), do: assert(is_list(actual), "#{path} is no list")

  defp assert_shape([first | _], actual, path) when is_list(actual),
    do: for({item, i} <- Enum.with_index(actual), do: assert_shape(first, item, "#{path}[#{i}]"))

  defp assert_shape(expected, actual, path), do: assert(type(expected) == type(actual), "type differs at #{path}")

  defp type(value) when is_binary(value), do: :string
  defp type(value) when is_number(value), do: :number
  defp type(value) when is_boolean(value), do: :boolean
  defp type(nil), do: :null
  defp type(value) when is_map(value), do: :object
  defp type(value) when is_list(value), do: :array

  # ------------------------------------------------------------------------------------------------ recording

  defp record(path, fixture, actual) do
    Process.put(:ids, %{})
    response = actual |> normalize() |> Map.update!("headers", &Map.new(&1))
    response = if response["body"] == nil, do: Map.delete(response, "body"), else: response
    File.write!(path, Jason.encode!(Map.put(fixture, "response", response), pretty: true) <> "\n")
  end

  defp normalize(%{} = map), do: Map.new(map, fn {k, v} -> {k, normalize(k, v)} end)
  defp normalize(list) when is_list(list), do: Enum.map(list, &normalize/1)
  defp normalize(value), do: normalize(nil, value)

  defp normalize("secret", value) when is_binary(value), do: @sample_secret
  defp normalize(_key, %{} = map), do: normalize(map)
  defp normalize(_key, list) when is_list(list), do: normalize(list)

  defp normalize(_key, value) when is_binary(value) do
    if Regex.match?(@iso, value), do: @sample_time, else: Regex.replace(@uuid, value, &sample_id/1)
  end

  defp normalize(_key, value), do: value

  defp sample_id(uuid) do
    ids = Process.get(:ids, %{})

    case ids do
      %{^uuid => sample} ->
        sample

      _ ->
        sample = "00000000-0000-4000-8000-" <> String.pad_leading(Integer.to_string(map_size(ids) + 1), 12, "0")
        Process.put(:ids, Map.put(ids, uuid, sample))
        sample
    end
  end

  # ------------------------------------------------------------------------------------------------ document

  describe "docs/SUPPORT_PROTOCOL.md" do
    setup do
      %{doc: File.read!(@doc_file)}
    end

    test "names every route of the app protocol", %{doc: doc} do
      routes =
        for route <- MetriOwlWeb.Router.__routes__(), String.starts_with?(route.path, "/api/v0/support/") do
          {String.upcase(to_string(route.verb)), route.path}
        end

      assert length(routes) >= 14

      for {verb, path} <- routes do
        assert doc =~ "#{verb} #{path}", "#{verb} #{path} is not documented"
      end
    end

    test "names every error code with its status", %{doc: doc} do
      for code <- AppErrors.codes() do
        assert doc =~ "`#{code}`", "#{code} is not documented"
        assert doc =~ ~r/`#{code}`[^\n]*#{AppErrors.status(code)}|#{AppErrors.status(code)}[^\n]*`#{code}`/
      end
    end

    test "names every fixture and every limit", %{doc: doc} do
      for file <- @files, do: assert(doc =~ Path.basename(file), "#{Path.basename(file)} is not mentioned")

      for {bucket, text} <- [
            conversations: "5 pro Tag",
            messages: "30 pro Stunde",
            attachments: "20 pro Tag",
            register: "600 pro Minute",
            state: "120 pro Stunde",
            push_token: "30 pro Stunde",
            receipts: "120 pro Stunde",
            anonymous_receipts: "1200 pro Minute"
          ] do
        {limit, window} = RateLimit.limit(bucket)
        unit = %{60_000 => "Minute", 3_600_000 => "Stunde", 86_400_000 => "Tag"}[window]
        assert text == "#{limit} pro #{unit}", "#{bucket}: the code says #{limit} per #{unit}"
        assert doc =~ text, "#{bucket}: #{text} is not documented"
      end

      assert doc =~ "#{RateLimit.max_images()} Bilder"
      assert doc =~ "8 MB"
    end
  end
end
