defmodule MetriOwl.SupportFixtures do
  @moduledoc """
  Fixtures of the support area: installations, conversations, messages, attachments and settings, written as the
  system actor. `restricted_actor/3` gives a member who only reaches the listed apps.
  """

  alias MetriOwl.Accounts.UserAppAccess

  alias MetriOwl.Support.{
    Announcement,
    AnnouncementReceipt,
    Attachment,
    Conversation,
    GithubRepo,
    Message,
    PushCredential,
    PushToken,
    SupportInstallation,
    SupportSetting
  }

  import MetriOwl.Fixtures

  def installation_fixture(tenant, app, attrs \\ %{}) do
    n = unique()

    create!(
      tenant,
      SupportInstallation,
      Map.merge(
        %{
          app_id: app.id,
          installation_id: "inst-#{String.pad_leading(Integer.to_string(n), 10, "0")}",
          secret_hash: MetriOwl.Crypto.sha256_hex("secret-#{n}"),
          platform: "ios",
          locale: "de"
        },
        Map.new(attrs)
      )
    )
  end

  def conversation_fixture(tenant, app, installation, attrs \\ %{}) do
    create!(
      tenant,
      Conversation,
      Map.merge(
        %{
          app_id: app.id,
          installation_ref: installation.id,
          category: "bug",
          subject: "Subject #{unique()}"
        },
        Map.new(attrs)
      )
    )
  end

  @doc "A GitHub conversation (channel `github`, no installation) of `app`; `attrs` override the issue columns."
  def github_conversation_fixture(tenant, app, attrs \\ %{}) do
    n = unique()

    create!(
      tenant,
      Conversation,
      Map.merge(
        %{
          app_id: app.id,
          channel: "github",
          category: "problem",
          subject: "Issue #{n}",
          github_repo: "acme/app-public",
          github_issue_id: 900_000 + n,
          github_issue_number: n,
          github_state: "open",
          github_author: "octo-user",
          github_updated_at: DateTime.utc_now()
        },
        Map.new(attrs)
      )
    )
  end

  @doc "A repository switched on for the inbox (`support_github_repos`)."
  def github_repo_fixture(tenant, app, attrs \\ %{}) do
    create!(tenant, GithubRepo, Map.merge(%{app_id: app.id, repo: "acme/app-public"}, Map.new(attrs)))
  end

  def message_fixture(tenant, conversation, attrs \\ %{}) do
    create!(
      tenant,
      Message,
      Map.merge(
        %{
          app_id: conversation.app_id,
          conversation_id: conversation.id,
          author_kind: "user",
          body: "Message #{unique()}"
        },
        Map.new(attrs)
      )
    )
  end

  def attachment_fixture(tenant, message, attrs \\ %{}) do
    create!(
      tenant,
      Attachment,
      Map.merge(
        %{
          app_id: message.app_id,
          message_id: message.id,
          path: "support/#{message.app_id}/#{Ash.UUID.generate()}.jpg",
          content_type: "image/jpeg",
          bytes: 1234,
          hidden: message.hidden
        },
        Map.new(attrs)
      )
    )
  end

  def setting_fixture(tenant, app, attrs \\ %{}) do
    create!(tenant, SupportSetting, Map.merge(%{app_id: app && app.id}, Map.new(attrs)))
  end

  def announcement_fixture(tenant, app, attrs \\ %{}) do
    create!(
      tenant,
      Announcement,
      Map.merge(
        %{
          app_id: app.id,
          status: "published",
          published_at: DateTime.add(DateTime.utc_now(), -60, :second),
          translations: %{"en" => %{"title" => "News #{unique()}", "body" => "Something **new**."}}
        },
        Map.new(attrs)
      )
    )
  end

  def receipt_fixture(tenant, announcement, installation, attrs \\ %{}) do
    create!(
      tenant,
      AnnouncementReceipt,
      Map.merge(
        %{
          app_id: announcement.app_id,
          announcement_id: announcement.id,
          installation_ref: installation.id,
          shown_at: DateTime.utc_now()
        },
        Map.new(attrs)
      )
    )
  end

  @doc "A push token row (the token itself is encrypted like the endpoint does); `attrs`: `:token`, `:provider`, `:environment`."
  def push_token_fixture(tenant, installation, attrs \\ %{}) do
    attrs = Map.new(attrs)

    create!(tenant, PushToken, %{
      app_id: installation.app_id,
      installation_ref: installation.id,
      provider: Map.get(attrs, :provider, "apns"),
      environment: Map.get(attrs, :environment, "production"),
      token_encrypted: MetriOwl.Crypto.encrypt_secret(tenant.id, Map.get(attrs, :token, String.duplicate("ab", 32)))
    })
  end

  @doc "A push credential with a throwaway key (`provider` `apns` or `fcm`), the secret encrypted like the settings page does."
  def push_credential_fixture(tenant, app, provider, attrs \\ %{}) do
    {config, secret} =
      case provider do
        "apns" ->
          {%{
             "key_id" => "ABC1234567",
             "team_id" => "TEAM123456",
             "bundle_id" => "com.example.app",
             "environment" => "production"
           }, ec_private_key_pem()}

        "fcm" ->
          {%{"project_id" => "demo-project", "client_email" => "svc@demo-project.iam.example.test"},
           service_account_json()}
      end

    create!(
      tenant,
      PushCredential,
      Map.merge(
        %{
          app_id: app.id,
          provider: provider,
          config: config,
          secret_encrypted: MetriOwl.Crypto.encrypt_secret(tenant.id, secret)
        },
        Map.new(attrs)
      )
    )
  end

  @doc "A throwaway EC P-256 private key (PEM) for the ES256 token of APNs."
  def ec_private_key_pem, do: JOSE.JWK.generate_key({:ec, :secp256r1}) |> JOSE.JWK.to_pem() |> elem(1)

  @doc "A throwaway service account file (JSON text) for FCM, with a fresh RSA key."
  def service_account_json do
    Jason.encode!(%{
      "type" => "service_account",
      "project_id" => "demo-project",
      "client_email" => "svc@demo-project.iam.example.test",
      "private_key" => JOSE.JWK.generate_key({:rsa, 2048}) |> JOSE.JWK.to_pem() |> elem(1),
      "token_uri" => "https://oauth2.googleapis.com/token"
    })
  end

  @doc "Actor of a new user with the given role who reaches only `apps`."
  def restricted_actor(tenant, role, apps) do
    user = user_fixture(tenant, %{role: role, access_all_apps: false})
    for app <- apps, do: create!(tenant, UserAppAccess, %{user_id: user.id, app_id: app.id})
    actor(tenant, user)
  end

  @doc "Actor of a new user with the given role who reaches every app."
  def member_actor(tenant, role), do: actor(tenant, user_fixture(tenant, %{role: role}))

  # ------------------------------------------------------------------------------------------------ images

  @doc """
  A JPEG (32 x 16 px, structure only, no decodable pixels) with metadata that must disappear: EXIF with GPS, XMP, a
  comment and an Adobe segment (marker texts all contain `secret`), plus bytes after the end-of-image marker.
  """
  def jpeg_fixture(opts \\ []) do
    {width, height} = Keyword.get(opts, :size, {32, 16})
    exif = "Exif" <> <<0, 0>> <> "MM" <> <<0, 42>> <> "GPSLatitude=48.2082N GPSLongitude=16.3738E secret-exif"
    xmp = "http://ns.adobe.com/xap/1.0/" <> <<0>> <> "<x:xmpmeta>secret-xmp</x:xmpmeta>"

    # Entropy-coded data with a stuffed 0xFF00 and a restart marker, which must be kept.
    entropy = <<0x12, 0xFF, 0x00, 0x34, 0xFF, 0xD0, 0x56, 0x78>>

    <<0xFF, 0xD8>> <>
      jpeg_segment(0xE0, "JFIF" <> <<0, 1, 1, 0, 0, 1, 0, 1, 0, 0>>) <>
      jpeg_segment(0xE1, exif) <>
      jpeg_segment(0xE1, xmp) <>
      jpeg_segment(0xEE, "Adobe secret-adobe") <>
      jpeg_segment(0xFE, "secret-comment") <>
      jpeg_segment(0xDB, <<0>> <> :binary.copy(<<8>>, 64)) <>
      jpeg_segment(0xC0, <<8, height::16, width::16, 1, 1, 0x11, 0>>) <>
      jpeg_segment(0xDA, <<1, 1, 0, 0, 63, 0>>) <>
      entropy <> <<0xFF, 0xD9>> <> "trailing-secret-bytes"
  end

  defp jpeg_segment(marker, payload), do: <<0xFF, marker, byte_size(payload) + 2::16>> <> payload

  @doc """
  A PNG (32 x 16 px) with text chunks that must disappear (`tEXt`, `zTXt`, `iTXt`, `eXIf`, `tIME`, all containing
  `secret`), a harmless `pHYs` chunk that stays, and bytes after `IEND`.
  """
  def png_fixture(opts \\ []) do
    {width, height} = Keyword.get(opts, :size, {32, 16})
    row = <<0>> <> :binary.copy(<<255, 0, 0>>, width)

    <<0x89, "PNG", 0x0D, 0x0A, 0x1A, 0x0A>> <>
      png_chunk("IHDR", <<width::32, height::32, 8, 2, 0, 0, 0>>) <>
      png_chunk("tEXt", "Author" <> <<0>> <> "secret-author GPS 48.2 16.3") <>
      png_chunk("eXIf", "MM" <> <<0, 42>> <> "secret-exif") <>
      png_chunk("tIME", <<2026::16, 12, 8, 10, 0, 0>>) <>
      png_chunk("iTXt", "XML:com.adobe.xmp" <> <<0, 0, 0, 0, 0>> <> "secret-xmp") <>
      png_chunk("zTXt", "Comment" <> <<0, 0>> <> :zlib.compress("secret-ztxt")) <>
      png_chunk("pHYs", <<2835::32, 2835::32, 1>>) <>
      png_chunk("IDAT", :zlib.compress(:binary.copy(row, height))) <>
      png_chunk("IEND", "") <> "trailing-secret-bytes"
  end

  @doc "A PNG chunk with a correct CRC."
  def png_chunk(type, data), do: <<byte_size(data)::32>> <> type <> data <> <<:erlang.crc32([type, data])::32>>

  @doc "`{content_type, body}` of a `multipart/form-data` request: `fields` (`%{name => value}`), `files` (`[{name, filename, claimed_type, bytes}]`)."
  def multipart_body(fields, files \\ []) do
    boundary = "----metriowl#{unique()}"

    field_parts =
      for {name, value} <- fields,
          do: ~s(--#{boundary}\r\nContent-Disposition: form-data; name="#{name}"\r\n\r\n#{value}\r\n)

    file_parts =
      for {name, filename, type, bytes} <- files do
        disposition = ~s(Content-Disposition: form-data; name="#{name}"; filename="#{filename}")
        "--#{boundary}\r\n#{disposition}\r\nContent-Type: #{type}\r\n\r\n" <> bytes <> "\r\n"
      end

    {"multipart/form-data; boundary=#{boundary}",
     IO.iodata_to_binary(field_parts ++ file_parts ++ ["--#{boundary}--\r\n"])}
  end
end

defmodule MetriOwl.SupportAPI do
  @moduledoc """
  HTTP helpers for the tests of the app endpoints (`/api/v0/support/*`): requests with the headers of the SDK and a
  registered installation (`creds`: `%{key:, id:, secret:}`; missing parts are simply not sent).
  """
  import Phoenix.ConnTest, only: [build_conn: 0, dispatch: 5]
  import Plug.Conn

  @endpoint MetriOwlWeb.Endpoint

  @doc """
  One request. `body`: nil, a map (JSON) or `{content_type, binary}` (e.g. from `MetriOwl.SupportFixtures.multipart_body/2`).
  `headers`: extra request headers.
  """
  def call(method, path, creds, body \\ nil, headers \\ []) do
    {conn, payload} =
      case body do
        nil -> {build_conn(), nil}
        {type, binary} when is_binary(type) -> {put_req_header(build_conn(), "content-type", type), binary}
        map -> {put_req_header(build_conn(), "content-type", "application/json"), Jason.encode!(map)}
      end

    conn =
      Enum.reduce(
        [{"app-key", creds[:key]}, {"x-installation-id", creds[:id]}, {"x-installation-secret", creds[:secret]}] ++
          headers,
        conn,
        fn
          {_name, nil}, conn -> conn
          {name, value}, conn -> put_req_header(conn, name, value)
        end
      )

    dispatch(conn, @endpoint, method, path, payload)
  end

  @doc "Registers a new installation (or `id`) and returns the credentials map."
  def register(key, id \\ nil) do
    id = id || "inst-#{String.pad_leading(Integer.to_string(MetriOwl.Fixtures.unique()), 10, "0")}"
    conn = call(:post, "/api/v0/support/register", %{key: key}, %{installation_id: id, platform: "ios", locale: "de"})
    %{"secret" => secret, "installation_id" => id} = Phoenix.ConnTest.json_response(conn, 201)
    %{key: key, id: id, secret: secret}
  end

  @doc "Creates a conversation as the installation and returns its JSON."
  def create_conversation(creds, attrs \\ %{}) do
    body = Map.merge(%{category: "bug", subject: "Subject", body: "Something is broken"}, attrs)
    Phoenix.ConnTest.json_response(call(:post, "/api/v0/support/conversations", creds, body), 201)
  end
end
