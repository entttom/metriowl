defmodule ReviewRelay.Sales.ProductKindsTest do
  use ExUnit.Case, async: true

  alias ReviewRelay.Sales.ProductKinds

  doctest ReviewRelay.Sales.ProductKinds

  @download ~w(1 1F 1T F1 1E 1EP 1EU 1-B F1-B)
  @redownload ~w(3 3F)
  @update ~w(7 7F 7T F7)
  @iap ~w(IA1 IA1-M FI1 IA3 IA9 IA9-M)
  @subscription ~w(IAY IAY-M)

  test "every identifier of the mapping table is classified as documented" do
    for {ids, kind} <- [
          {@download, "download"},
          {@redownload, "redownload"},
          {@update, "update"},
          {@iap, "iap"},
          {@subscription, "subscription"}
        ],
        id <- ids do
      assert ProductKinds.classify(id) == kind, "#{id} should be #{kind}"
    end
  end

  test "unknown identifiers, blanks and non-strings are other" do
    for value <- ["", "  ", "C1", "IAC", "2", nil, 1, :x] do
      assert ProductKinds.classify(value) == "other", inspect(value)
    end
  end

  test "identifiers are trimmed and case-insensitive" do
    assert ProductKinds.classify(" ia9-m ") == "iap"
    assert ProductKinds.classify("f1-b") == "download"
  end

  test "downloads are first-time and re-downloads, never updates or purchases" do
    assert ProductKinds.download_kind?("download")
    assert ProductKinds.download_kind?("redownload")
    refute ProductKinds.download_kind?("update")
    refute ProductKinds.download_kind?("iap")
  end

  test "units sold: IAP, subscriptions and paid downloads only" do
    assert ProductKinds.unit_sold?("download", Decimal.new("0.99"))
    refute ProductKinds.unit_sold?("download", Decimal.new(0))
    refute ProductKinds.unit_sold?("download", nil)
    refute ProductKinds.unit_sold?("redownload", "1.00")
    assert ProductKinds.unit_sold?("subscription", nil)
    assert ProductKinds.unit_sold?("iap", "0")
    refute ProductKinds.unit_sold?("other", "5")
  end

  test "platform from supported platforms" do
    assert ProductKinds.platform("iOS", nil) == "ios"
    assert ProductKinds.platform("iPadOS", nil) == "ios"
    assert ProductKinds.platform("macOS", "iPhone") == "macos"
    assert ProductKinds.platform("tvOS", nil) == "tvos"
    assert ProductKinds.platform("visionOS", nil) == "visionos"
    assert ProductKinds.platform("iOS,iOS", nil) == "ios"
  end

  test "several supported platforms are resolved by the device, never guessed" do
    assert ProductKinds.platform("iOS macOS", "iPhone") == "ios"
    assert ProductKinds.platform("iOS macOS", "Desktop") == "macos"
    assert ProductKinds.platform("iOS macOS", nil) == "other"
    assert ProductKinds.platform("iOS macOS", "Toaster") == "other"
  end

  test "platform from device only" do
    assert ProductKinds.platform(nil, "iPhone") == "ios"
    assert ProductKinds.platform("", "iPad") == "ios"
    assert ProductKinds.platform(nil, "iPod Touch") == "ios"
    assert ProductKinds.platform(nil, "Desktop") == "macos"
    assert ProductKinds.platform(nil, "Apple TV") == "tvos"
    assert ProductKinds.platform(nil, "Apple Vision Pro") == "visionos"
    assert ProductKinds.platform(nil, "Apple Watch") == "other"
    assert ProductKinds.platform(nil, nil) == "other"
  end
end
