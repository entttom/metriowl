defmodule ReviewRelay.ProductAnalyticsFixtures do
  @moduledoc """
  Fixtures of the product analytics area: app keys and realistic event payloads of the official Aptabase SDKs.

  `swift_event/2` reproduces `aptabase-swift` 0.4.0 (`Event.swift`, encoded by `JSONEncoder` with the date format
  `yyyy-MM-dd'T'HH:mm:ss'Z'`, numeric session id = epoch seconds × 10⁸ + random, `osName` `iOS`/`iPadOS`/`macOS`).
  `kotlin_event/2` reproduces `aptabase-kotlin` 0.1.0 (`Aptabase.kt`: `JSONObject` of a map, lower-case UUID session
  id, `osName` always `Android`, `sdkVersion` `aptabase-kotlin@0.1.0`).
  """

  alias ReviewRelay.ProductAnalytics.Keys

  def admin_actor(tenant) do
    ReviewRelay.Fixtures.actor(tenant, ReviewRelay.TestTenants.admin(tenant))
  end

  def key_fixture(tenant, app, attrs \\ %{}) do
    {:ok, key} =
      Keys.create(admin_actor(tenant), Map.merge(%{app_id: app.id, platform: "ios"}, Map.new(attrs)))

    key
  end

  def ts(%DateTime{} = at), do: at |> DateTime.truncate(:second) |> Calendar.strftime("%Y-%m-%dT%H:%M:%SZ")

  def swift_session_id(at \\ DateTime.utc_now()),
    do: Integer.to_string(DateTime.to_unix(at) * 100_000_000 + :rand.uniform(99_999_999))

  def swift_event(name, opts \\ []) do
    at = Keyword.get(opts, :at, DateTime.utc_now())

    %{
      "timestamp" => ts(at),
      "sessionId" => Keyword.get_lazy(opts, :session_id, fn -> swift_session_id(at) end),
      "eventName" => name,
      "systemProps" => %{
        "isDebug" => Keyword.get(opts, :debug, false),
        "locale" => "de",
        "osName" => Keyword.get(opts, :os, "iOS"),
        "osVersion" => Keyword.get(opts, :os_version, "26.1"),
        "appVersion" => Keyword.get(opts, :version, "2.4.0"),
        "appBuildNumber" => Keyword.get(opts, :build, "240"),
        "sdkVersion" => "aptabase-swift@0.4.0",
        "deviceModel" => Keyword.get(opts, :device, "iPhone17,3")
      },
      "props" => Keyword.get(opts, :props, %{})
    }
  end

  def kotlin_event(name, opts \\ []) do
    at = Keyword.get(opts, :at, DateTime.utc_now())

    %{
      "timestamp" => ts(at),
      "sessionId" => Keyword.get_lazy(opts, :session_id, fn -> Ecto.UUID.generate() end),
      "eventName" => name,
      "systemProps" => %{
        "isDebug" => Keyword.get(opts, :debug, false),
        "osName" => "Android",
        "osVersion" => Keyword.get(opts, :os_version, "16"),
        "locale" => "en",
        "appVersion" => Keyword.get(opts, :version, "2.4.0"),
        "appBuildNumber" => Keyword.get(opts, :build, "20400"),
        "sdkVersion" => "aptabase-kotlin@0.1.0",
        "deviceModel" => Keyword.get(opts, :device, "Pixel 9")
      },
      "props" => Keyword.get(opts, :props, %{})
    }
  end

  @doc "Ingests events directly (bypassing HTTP)."
  def ingest!(key, events, opts \\ []) do
    {:ok, result} = ReviewRelay.ProductAnalytics.Ingest.ingest(key.key, events, opts)
    result
  end

  def installation_id, do: Ecto.UUID.generate() |> String.upcase()
end
