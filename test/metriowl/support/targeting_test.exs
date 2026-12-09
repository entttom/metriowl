defmodule MetriOwl.Support.TargetingTest do
  # Task 7.3: the audience of an announcement (platforms, version range, languages, countries, feature flag).
  use ExUnit.Case, async: true

  alias MetriOwl.Support.Targeting

  defp facts(overrides \\ []) do
    Map.merge(
      %{
        platform: "ios",
        app_version: "2.4.1",
        language: "de",
        country: "AT",
        feature_state: %{"beta" => true, "off" => false}
      },
      Map.new(overrides)
    )
  end

  test "no restriction matches everybody, even an installation the usage analytics do not know" do
    assert Targeting.match?(%{}, facts())
    assert Targeting.match?(nil, %{})
    assert Targeting.match?(%{"platforms" => []}, %{platform: "ios"})
    refute Targeting.needs_usage_facts?(%{})
    refute Targeting.needs_usage_facts?(%{"languages" => ["de"]})
    assert Targeting.needs_usage_facts?(%{"min_version" => "1"})
  end

  test "platforms and languages compare case-insensitively" do
    assert Targeting.match?(%{"platforms" => ["ios", "android"]}, facts(platform: "iOS"))
    refute Targeting.match?(%{"platforms" => ["android"]}, facts())
    assert Targeting.match?(%{"languages" => ["de"]}, facts(language: "DE"))
    refute Targeting.match?(%{"languages" => ["fr"]}, facts())
    refute Targeting.match?(%{"platforms" => ["ios"]}, %{})
  end

  test "versions up to and including 2.3 exclude 2.4 and include 2.3.x" do
    t = %{"max_version" => "2.3"}
    assert Targeting.match?(t, facts(app_version: "2.3"))
    assert Targeting.match?(t, facts(app_version: "2.3.9"))
    assert Targeting.match?(t, facts(app_version: "2.2.7"))
    assert Targeting.match?(t, facts(app_version: "1.0"))
    refute Targeting.match?(t, facts(app_version: "2.4"))
    refute Targeting.match?(t, facts(app_version: "2.4.1"))
    refute Targeting.match?(t, facts(app_version: "3.0"))
  end

  test "versions compare by number, not by text" do
    assert Targeting.match?(%{"min_version" => "2.9"}, facts(app_version: "2.10"))
    refute Targeting.match?(%{"max_version" => "2.9"}, facts(app_version: "2.10"))
    assert Targeting.match?(%{"min_version" => "2.0", "max_version" => "2.5"}, facts(app_version: "2.4.1"))
    refute Targeting.match?(%{"min_version" => "2.5"}, facts(app_version: "2.4.1"))
    assert Targeting.match?(%{"min_version" => "2.4"}, facts(app_version: "2.4.0"))
    assert Targeting.match?(%{"min_version" => "2"}, facts(app_version: "2.0.0-beta1"))
  end

  test "an installation whose version is unknown or malformed is not in a version-limited audience" do
    t = %{"min_version" => "1.0"}
    refute Targeting.match?(t, facts(app_version: ""))
    refute Targeting.match?(t, facts(app_version: "abc"))
    refute Targeting.match?(t, %{platform: "ios"})
  end

  test "countries and the feature flag need a known value" do
    assert Targeting.match?(%{"countries" => ["AT", "DE"]}, facts(country: "at"))
    refute Targeting.match?(%{"countries" => ["DE"]}, facts())
    refute Targeting.match?(%{"countries" => ["DE"]}, facts(country: ""))

    assert Targeting.match?(%{"flag" => "beta"}, facts())
    refute Targeting.match?(%{"flag" => "off"}, facts())
    refute Targeting.match?(%{"flag" => "unknown_flag"}, facts())
    refute Targeting.match?(%{"flag" => "beta"}, %{})
  end

  test "every restriction has to hold" do
    t = %{"platforms" => ["ios"], "max_version" => "2.3", "languages" => ["de"]}
    assert Targeting.match?(t, facts(app_version: "2.3.1"))
    refute Targeting.match?(t, facts(app_version: "2.3.1", language: "en"))
    refute Targeting.match?(t, facts(app_version: "2.3.1", platform: "android"))
  end

  describe "normalize/1" do
    test "cleans lists from text, drops empty values and keeps the rest" do
      assert {:ok, targeting} =
               Targeting.normalize(%{
                 "platforms" => "iOS, android ,ios",
                 "languages" => "DE en",
                 "countries" => "at,de",
                 "min_version" => " 2.0 ",
                 "max_version" => "",
                 "flag" => "new_checkout"
               })

      assert targeting == %{
               "platforms" => ["ios", "android"],
               "languages" => ["de", "en"],
               "countries" => ["AT", "DE"],
               "min_version" => "2.0",
               "flag" => "new_checkout"
             }

      assert {:ok, %{}} = Targeting.normalize(%{})
      assert {:ok, %{}} = Targeting.normalize(nil)
    end

    test "refuses broken values" do
      assert {:error, :invalid_version} = Targeting.normalize(%{"min_version" => "latest"})
      assert {:error, :invalid_range} = Targeting.normalize(%{"min_version" => "3.0", "max_version" => "2.0"})
      assert {:error, :invalid_flag} = Targeting.normalize(%{"flag" => "a b"})
      assert {:error, :invalid_list} = Targeting.normalize(%{"countries" => "Austria"})
      assert {:error, :too_many} = Targeting.normalize(%{"platforms" => Enum.map_join(1..60, ",", &"p#{&1}")})
    end
  end
end
