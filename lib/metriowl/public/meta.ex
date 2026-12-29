defmodule MetriOwl.Public.Meta do
  @moduledoc """
  Public self-description of the instance for the mobile apps (`GET /api/v1/meta`, spec
  `mobile/server-compatibility`): service name, server version, API level, capabilities, push relay and demo mode.

  * `api_level/0` only rises. It is raised when a capability the apps build on is added; a published capability name
    keeps its behaviour (an incompatible change gets a new name).
  * `capabilities/0` lists only what works on this instance: `METRIOWL_MOBILE_APPS=off` removes `device-sign-in`,
    `device-push` and `refresh-signals`; demo mode and a missing relay remove `device-push` and `refresh-signals`.
  * Level 2 (apps 1.0) added `review-notes`, `rating-distribution`, `usage-read`, `anomaly-acknowledge`,
    `sales-goal-read`, `support-message-paging` and `support-apps` (spec `mobile/server-compatibility`).
    `insights-app-filter` (the ratings overview for one app) came later within level 2; the apps ask for the name.
  * `last-day` (within level 3): the figures of one day, the last report day of the stores (`period=1` of the sales and
    ratings reads, `range=last_day` of the usage reads).
  * With `support-reply-images` the answer carries `supportImages`: formats, the largest file in bytes and the most
    images per reply, the limits of `MetriOwl.Support.Uploads` and `MetriOwl.Support.RateLimit`.
  * `support-github` (change `add-github-issues-inbox`, level 3): support conversations carry `channel` and `github`,
    replies there go to GitHub under the member's own account (`me_github_connection_get`). Not in demo mode.
  * The answer never depends on a tenant, user or a workspace setting (the per-workspace switch is not visible).
  """

  @api_level 3

  # Fixed order; the names are a promise to the apps (design.md section 8).
  @device_sign_in "device-sign-in"
  @device_push "device-push"
  @refresh_signals "refresh-signals"
  @support_images "support-reply-images"
  @support_github "support-github"
  @always ~w(support-reply-aids support-reply-images support-read-state support-search home-summary) ++
            ~w(review-notes rating-distribution usage-read anomaly-acknowledge sales-goal-read support-message-paging
               support-apps insights-app-filter last-day)

  @doc "API level of this server (integer, starts with 1)."
  def api_level, do: @api_level

  @doc "Every capability name a server of this version can offer."
  def all_capabilities, do: [@device_sign_in, @device_push, @refresh_signals | @always] ++ [@support_github]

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
    |> add_last(not MetriOwl.DemoMode.enabled?(), @support_github)
  end

  defp add_last(list, true, name), do: list ++ [name]
  defp add_last(list, _, _), do: list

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

  @doc "Limits of images in support replies (`supportImages`)."
  def support_images do
    %{
      formats: Enum.sort(MetriOwl.Support.Uploads.content_types()),
      maxBytes: MetriOwl.Support.RateLimit.max_image_bytes(),
      maxImagesPerReply: MetriOwl.Support.RateLimit.max_images()
    }
  end

  @doc "The body of `GET /api/v1/meta`."
  def describe, do: describe(capabilities())

  @doc false
  # The body for a given list of capabilities (`supportImages` only with `support-reply-images`).
  def describe(capabilities) when is_list(capabilities) do
    body = %{
      service: "metriowl",
      version: version(),
      apiLevel: api_level(),
      capabilities: capabilities,
      demo: MetriOwl.DemoMode.enabled?(),
      push: %{relay: push_relay_url()}
    }

    if @support_images in capabilities, do: Map.put(body, :supportImages, support_images()), else: body
  end
end
