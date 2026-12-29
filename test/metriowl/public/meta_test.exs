defmodule MetriOwl.Public.MetaTest do
  @moduledoc "Capabilities and API level of the instance (`MetriOwl.Public.Meta`, spec mobile/server-compatibility)."
  use ExUnit.Case, async: false

  alias MetriOwl.Public.Meta

  setup do
    previous = Enum.map([:mobile_apps, :push_relay_url, :demo_mode], &{&1, Application.get_env(:metriowl, &1)})

    on_exit(fn ->
      Enum.each(previous, fn
        {key, nil} -> Application.delete_env(:metriowl, key)
        {key, value} -> Application.put_env(:metriowl, key, value)
      end)
    end)

    Application.put_env(:metriowl, :mobile_apps, true)
    Application.put_env(:metriowl, :push_relay_url, "https://push.metriowl.com/")
    Application.put_env(:metriowl, :demo_mode, false)
    :ok
  end

  test "normal instance: every capability, API level 3, relay without trailing slash" do
    assert Meta.api_level() == 3
    assert Meta.capabilities() == Meta.all_capabilities()

    assert Meta.capabilities() ==
             ~w(device-sign-in device-push refresh-signals support-reply-aids support-reply-images
                support-read-state support-search home-summary review-notes rating-distribution usage-read
                anomaly-acknowledge sales-goal-read support-message-paging support-apps
                insights-app-filter last-day support-github)

    assert %{service: "metriowl", apiLevel: 3, demo: false, push: %{relay: "https://push.metriowl.com"}} =
             Meta.describe()

    assert is_binary(Meta.describe().version)
  end

  test "a new instance names every capability of the apps 1.0, also without device sign-in" do
    apps_1_0 =
      ~w(review-notes rating-distribution usage-read anomaly-acknowledge sales-goal-read support-message-paging
         support-apps insights-app-filter last-day)

    assert apps_1_0 -- Meta.capabilities() == []
    Application.put_env(:metriowl, :mobile_apps, false)
    assert apps_1_0 -- Meta.capabilities() == []
  end

  test "supportImages names the limits of the support upload code with support-reply-images" do
    assert "support-reply-images" in Meta.capabilities()

    assert Meta.describe().supportImages == %{
             formats: ["image/jpeg", "image/png"],
             maxBytes: 8_000_000,
             maxImagesPerReply: 5
           }

    assert Meta.support_images().maxBytes == MetriOwl.Support.RateLimit.max_image_bytes()
    assert Meta.support_images().maxImagesPerReply == MetriOwl.Support.RateLimit.max_images()
    assert Meta.support_images().formats == Enum.sort(MetriOwl.Support.Uploads.content_types())
  end

  test "without support-reply-images there is no supportImages" do
    body = Meta.describe(Meta.capabilities() -- ["support-reply-images"])
    refute Map.has_key?(body, :supportImages)
    assert Map.has_key?(Meta.describe(Meta.capabilities()), :supportImages)
  end

  test "demo mode: no device push and no refresh signals, but device sign-in" do
    Application.put_env(:metriowl, :demo_mode, true)
    caps = Meta.capabilities()
    assert "device-sign-in" in caps
    refute "device-push" in caps
    refute "refresh-signals" in caps
    refute "support-github" in caps
    assert Meta.describe().demo == true
  end

  test "support-github (level 3) outside demo mode, also without device sign-in" do
    assert "support-github" in Meta.capabilities()
    Application.put_env(:metriowl, :mobile_apps, false)
    assert "support-github" in Meta.capabilities()
    Application.put_env(:metriowl, :demo_mode, true)
    refute "support-github" in Meta.capabilities()
    assert "support-github" in Meta.all_capabilities()
  end

  test "device sign-in switched off for the whole server (METRIOWL_MOBILE_APPS=off)" do
    Application.put_env(:metriowl, :mobile_apps, false)
    caps = Meta.capabilities()
    refute "device-sign-in" in caps
    refute "device-push" in caps
    refute "refresh-signals" in caps
    assert "support-search" in caps
  end

  test "without a relay there is no device push" do
    Application.put_env(:metriowl, :push_relay_url, "")
    caps = Meta.capabilities()
    assert "device-sign-in" in caps
    refute "device-push" in caps
    assert Meta.describe().push.relay == nil
  end

  test "names of a published API level stay (only additions)" do
    # API level 1 promised these names; they must never disappear from the list of possible capabilities.
    level_1 =
      ~w(device-sign-in device-push refresh-signals support-reply-aids support-reply-images support-read-state
         support-search home-summary)

    assert level_1 -- Meta.all_capabilities() == []

    level_2 =
      ~w(review-notes rating-distribution usage-read anomaly-acknowledge sales-goal-read support-message-paging
         support-apps insights-app-filter last-day)

    assert level_2 -- Meta.all_capabilities() == []
    assert ["support-github"] -- Meta.all_capabilities() == []
    assert Meta.api_level() >= 3
  end
end
