defmodule MetriOwl.Reviews.GooglePlayDeviceTest do
  @moduledoc "The reviewer's device from Google Play's userComment (shown in the review detail of the apps)."
  use ExUnit.Case, async: true

  alias MetriOwl.Reviews.GooglePlay

  test "maker, model and Android release" do
    assert GooglePlay.device(%{
             "androidOsVersion" => 34,
             "deviceMetadata" => %{"manufacturer" => "Samsung", "productName" => "Galaxy S23"}
           }) == "Samsung Galaxy S23 · Android 14"
  end

  test "a model that already names the maker is not doubled" do
    assert GooglePlay.device(%{"deviceMetadata" => %{"manufacturer" => "Google", "productName" => "Google Pixel 7"}}) ==
             "Google Pixel 7"
  end

  test "codename, unknown API level and nothing usable" do
    assert GooglePlay.device(%{"device" => "panther", "androidOsVersion" => 99}) == "panther · Android API 99"
    assert GooglePlay.device(%{"androidOsVersion" => 0, "deviceMetadata" => %{"productName" => " "}}) == nil
    assert GooglePlay.device(%{}) == nil
    assert GooglePlay.device(nil) == nil
  end
end
