defmodule MetriOwl.Fixtures.AuthDevices do
  @moduledoc """
  Test helpers for device sessions of the MetriOwl apps (`add-mobile-app-foundation`): a device signs in through the
  real OAuth flow of `MetriOwl.Auth.OAuth` (authorize with the fixed app client, approve as the signed-in user,
  exchange the code), so tests see the same grant, device row and tokens as production.
  """

  alias MetriOwl.Auth.OAuth
  alias MetriOwl.Auth.OAuth.Config

  @redirect "com.metriowl.app:/oauth/callback"
  @ip "198.51.100.20"

  def redirect_uri, do: @redirect

  def pkce do
    verifier = Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)
    {verifier, Base.url_encode64(:crypto.hash(:sha256, verifier), padding: false)}
  end

  @doc "Query of `GET /oauth/authorize` for an app client (`opts`: `:client_id`, `:name`, extra params)."
  def authorize_query(challenge, opts \\ []) do
    Map.merge(
      %{
        "response_type" => "code",
        "client_id" => Keyword.get(opts, :client_id, "metriowl-ios"),
        "redirect_uri" => @redirect,
        "code_challenge" => challenge,
        "code_challenge_method" => "S256",
        "state" => "st-app",
        "resource" => Config.device_resource(),
        "device_name" => Keyword.get(opts, :name, "Toms iPhone"),
        "device_platform" => Keyword.get(opts, :platform, "ios"),
        "device_model" => "iPhone 17",
        "app_version" => "1.0.0",
        "os_version" => "iOS 26.1",
        "locale" => "de"
      },
      Map.new(Keyword.get(opts, :extra, %{}))
    )
  end

  @doc "The `code` of an app callback URL."
  def code_from(url) do
    %URI{scheme: "com.metriowl.app", query: query} = URI.parse(url)
    URI.decode_query(query)["code"]
  end

  @doc """
  Signs a device in for `user` of `tenant`. Returns `%{access_token, refresh_token, device_id, actor}`; the actor is
  what the REST API sees for the access token.
  """
  def sign_in_device(tenant, user, opts \\ []) do
    {verifier, challenge} = pkce()
    {:consent, request_id} = OAuth.start_authorization(authorize_query(challenge, opts), @ip)
    {web_actor, session} = MetriOwl.Fixtures.Auth.session_actor(tenant, user)
    {:ok, url} = OAuth.approve(request_id, web_actor, session, %{}, @ip)

    {:ok, body} =
      OAuth.exchange_code(
        %{
          "grant_type" => "authorization_code",
          "code" => code_from(url),
          "code_verifier" => verifier,
          "client_id" => Keyword.get(opts, :client_id, "metriowl-ios"),
          "redirect_uri" => @redirect
        },
        @ip
      )

    {:ok, actor} = OAuth.verify_device_token(body["access_token"] || body[:access_token], @ip)

    %{
      access_token: body["access_token"] || body[:access_token],
      refresh_token: body["refresh_token"] || body[:refresh_token],
      device_id: MetriOwl.Auth.OAuth.Devices.device_id(actor),
      actor: actor
    }
  end

  @doc "Bearer header for a device access token (no tenant header: the session fixes the tenant)."
  def device_headers(conn, access_token),
    do: Plug.Conn.put_req_header(conn, "authorization", "Bearer " <> access_token)
end
