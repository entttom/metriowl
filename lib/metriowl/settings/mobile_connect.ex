defmodule MetriOwl.Settings.MobileConnect do
  @moduledoc """
  Data of the page "Connect mobile app" (`/mobile`, change `add-mobile-apps`, spec `mobile/app-connection`): the
  address the apps connect to, the link in the QR code and whether signing in is possible right now.

  The link is `https://metriowl.com/connect#<address>`. The address stands behind the `#`, so a browser never sends it
  to metriowl.com; it holds no secret, and signing in still happens in the browser on this instance.
  """

  alias MetriOwl.Actor
  alias MetriOwl.Auth.OAuth
  alias MetriOwl.Auth.OAuth.{Config, Devices}
  alias MetriOwl.Public.Meta

  @connect_url "https://metriowl.com/connect"

  @type state :: :ready | :server_off | :workspace_off | :address_unusable | :device_limit

  @doc "Address the apps sign in to: the issuer of the OAuth server, the only one their tokens are valid for."
  def address, do: Config.issuer()

  @doc "Link for the QR code; an installed app opens it, otherwise metriowl.com shows the stores."
  def link(address \\ address()), do: @connect_url <> "#" <> address

  @doc """
  Can a phone reach this address? Both apps only accept https without user, query or fragment; `localhost` and names
  without a dot only exist on the computer or in its own network.
  """
  def usable_address?(address) when is_binary(address) do
    case URI.parse(address) do
      %URI{scheme: "https", host: host, userinfo: nil, query: nil, fragment: nil} when is_binary(host) ->
        (String.contains?(host, ".") or String.contains?(host, ":")) and not loopback?(host)

      _ ->
        false
    end
  end

  def usable_address?(_), do: false

  defp loopback?(host) do
    host = String.downcase(host)
    host == "::1" or String.starts_with?(host, "127.") or String.ends_with?(host, ".localhost")
  end

  @doc "Own signed-in devices of the person."
  def devices(%Actor{} = actor), do: Devices.list(actor)

  @doc "Most devices one person can sign in."
  def max_devices, do: Config.get(:max_devices_per_user)

  @doc "What the page shows: `:ready` or the reason why no device can sign in."
  @spec state(Actor.t(), [map()], String.t()) :: state()
  def state(%Actor{tenant_id: tenant_id}, devices, address \\ address()) do
    cond do
      not Meta.mobile_apps_enabled?() -> :server_off
      not OAuth.mobile_enabled?(tenant_id) -> :workspace_off
      not usable_address?(address) -> :address_unusable
      length(devices) >= max_devices() -> :device_limit
      true -> :ready
    end
  end

  @doc """
  Store pages `%{ios: url | nil, android: url | nil}` (`config :metriowl, :mobile_store_urls`). nil until the app is
  published; the page then says "coming soon" instead of linking to nothing.
  """
  def store_urls do
    urls = Application.get_env(:metriowl, :mobile_store_urls, [])
    %{ios: urls[:ios], android: urls[:android]}
  end
end
