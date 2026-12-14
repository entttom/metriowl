defmodule MetriOwl.Public.Meta do
  @moduledoc """
  Public self-description of the instance for the mobile apps (`GET /api/v1/meta`, spec
  `mobile/server-compatibility`): service name, server version, API level, capabilities, push relay and demo mode.

  * `api_level/0` only rises. It is raised when a capability the apps build on is added; a published capability name
    keeps its behaviour (an incompatible change gets a new name).
  * `capabilities/0` lists only what works on this instance: `METRIOWL_MOBILE_APPS=off` removes `device-sign-in`,
    `device-push` and `refresh-signals`; demo mode and a missing relay remove `device-push` and `refresh-signals`.
  * The answer never depends on a tenant, user or a workspace setting (the per-workspace switch is not visible).
  """

  @api_level 1

  # Fixed order; the names are a promise to the apps (design.md section 8).
  @device_sign_in "device-sign-in"
  @device_push "device-push"
  @refresh_signals "refresh-signals"
  @always ~w(support-reply-aids support-reply-images support-read-state support-search home-summary)

  @doc "API level of this server (integer, starts with 1)."
  def api_level, do: @api_level

  @doc "Every capability name a server of this version can offer."
  def all_capabilities, do: [@device_sign_in, @device_push, @refresh_signals | @always]

  @doc "Capabilities usable on this instance right now."
  def capabilities do
    mobile? = mobile_apps_enabled?()
    push? = mobile? and device_push_available?()

    []
    |> add(mobile?, @device_sign_in)
    |> add(push?, @device_push)
    |> add(push?, @refresh_signals)
    |> Enum.reverse()
    |> Kernel.++(@always)
  end

  defp add(list, true, name), do: [name | list]
  defp add(list, _, _), do: list

  @doc "False when the operator switched device sign-in off for the whole server (`METRIOWL_MOBILE_APPS=off`)."
  def mobile_apps_enabled?, do: Application.get_env(:metriowl, :mobile_apps, true) != false

  @doc "The configured push relay (`https://push.metriowl.com` by default) or nil when device push is off."
  def push_relay_url do
    case Application.get_env(:metriowl, :push_relay_url) do
      url when is_binary(url) and url != "" -> String.trim_trailing(url, "/")
      _ -> nil
    end
  end

  @doc "Device push and refresh signals can be sent: a relay is configured and the instance is not a demo."
  def device_push_available?, do: is_binary(push_relay_url()) and not MetriOwl.DemoMode.enabled?()

  @doc "Server version (release version of the application)."
  def version, do: :metriowl |> Application.spec(:vsn) |> to_string()

  @doc "The body of `GET /api/v1/meta`."
  def describe do
    %{
      service: "metriowl",
      version: version(),
      apiLevel: api_level(),
      capabilities: capabilities(),
      demo: MetriOwl.DemoMode.enabled?(),
      push: %{relay: push_relay_url()}
    }
  end
end
