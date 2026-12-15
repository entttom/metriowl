defmodule MetriOwlWeb.Public.MobileContractTest do
  @moduledoc """
  The shared contract between the server and the MetriOwl apps in `docs/mobile/` (`add-mobile-apps`, group 2):

  * `design/colors.json` holds the colours of the web interface (`assets/css/tokens.css`) for light and dark; the
    test fails when the file no longer matches the stylesheet. Regenerate with
    `METRIOWL_WRITE_MOBILE_CONTRACT=1 mix test test/metriowl_web/public/mobile_contract_test.exs`.
  * The owl drawings the apps use keep the geometry of the web icon.
  * `operations.txt` lists the API operations both apps generate their client from; every one must exist in the
    OpenAPI description and must not need a manage permission (device sessions never get one).
  """
  use ExUnit.Case, async: true

  @root Path.expand("../../..", __DIR__)
  @tokens Path.join(@root, "assets/css/tokens.css")
  @colors Path.join(@root, "docs/mobile/design/colors.json")

  # Tokens the apps use, in the order of the file. Everything else in tokens.css is web-only (sidebar, inputs,
  # shadows, focus halos).
  @color_tokens ~w(bg panel panel2 panel3 line line-strong text text-secondary muted accent accent-solid on-accent
                   accent-soft accent-line success success-bg warning warning-bg danger danger-bg info info-bg
                   neutral-bg star)
  @chart_tokens Enum.map(1..8, &"chart-#{&1}")
  @brand "#4361ee"

  describe "design/colors.json" do
    test "matches assets/css/tokens.css" do
      content = Jason.encode!(colors(), pretty: true) <> "\n"

      if System.get_env("METRIOWL_WRITE_MOBILE_CONTRACT") == "1", do: File.write!(@colors, content)

      assert File.read!(@colors) == content,
             "docs/mobile/design/colors.json is out of date; regenerate with METRIOWL_WRITE_MOBILE_CONTRACT=1"
    end

    test "every colour is a hex value in both modes" do
      %{light: light, dark: dark} = colors()

      for mode <- [light, dark], {name, value} <- mode do
        assert value =~ ~r/\A#[0-9a-f]{6}\z/, "#{name}: #{value}"
      end

      assert Map.keys(light) == Map.keys(dark)
    end
  end

  test "the owl drawings keep the geometry and colour of the web icon" do
    icon = File.read!(Path.join(@root, "priv/static/icon.svg"))

    for file <- ~w(owl.svg owl-launch.svg) do
      svg = File.read!(Path.join(@root, "docs/mobile/design/#{file}"))
      assert svg =~ @brand

      for shape <- [~s(cx="190" cy="274" r="60"), ~s(cx="322" cy="274" r="60"), "M234 334 L256 374 L278 334 Z"] do
        assert icon =~ shape
        assert svg =~ shape, "#{file} lacks #{shape}"
      end
    end
  end

  describe "operations.txt" do
    test "every listed operation is in the OpenAPI description" do
      ids = openapi_operations() |> Map.keys() |> MapSet.new()
      listed = listed_operations()

      assert length(listed) == length(Enum.uniq(listed)), "operations.txt names an operation twice"
      assert listed != []
      assert Enum.reject(listed, &MapSet.member?(ids, &1)) == []
    end

    test "mock routes match OpenAPI paths and methods" do
      listed = listed_operations()
      file = Path.join(@root, "docs/mobile/mock/routes.json")

      routes =
        for {path, verbs} <- MetriOwl.Public.OpenAPI.document().paths,
            {verb, %{operationId: id}} <- verbs,
            id in listed,
            into: %{},
            do: {id, String.upcase(verb) <> " /api" <> path}

      if System.get_env("METRIOWL_WRITE_MOBILE_CONTRACT") == "1" do
        File.write!(file, Jason.encode!(routes, pretty: true) <> "\n")
      end

      assert file |> File.read!() |> Jason.decode!() == routes
    end

    test "no listed operation needs a manage permission" do
      ops = openapi_operations()

      needs_manage =
        for id <- listed_operations(),
            perm <- ops |> Map.fetch!(id) |> Map.get(:"x-metriowl-permissions", []),
            String.ends_with?(perm, ":manage"),
            do: {id, perm}

      assert needs_manage == []
    end
  end

  defp listed_operations do
    Path.join(@root, "docs/mobile/operations.txt")
    |> File.read!()
    |> String.split("\n")
    |> Enum.map(&(&1 |> String.split("#", parts: 2) |> hd() |> String.trim()))
    |> Enum.reject(&(&1 == ""))
  end

  defp openapi_operations do
    for {_path, verbs} <- MetriOwl.Public.OpenAPI.document().paths,
        {_verb, op} <- verbs,
        id = Map.get(op, :operationId),
        into: %{},
        do: {id, op}
  end

  defp colors do
    css = File.read!(@tokens)
    light = block(css, ~s(html[data-theme="light"]{))
    dark = block(css, ~s(html[data-theme="dark"]{))
    chart_light = block(css, ~s(html[data-theme="light"]{\n  --chart-1))
    chart_dark = block(css, ~s(html[data-theme="dark"]{\n  --chart-1))

    pick = fn vars, chart ->
      Map.merge(
        Map.new(@color_tokens, &{&1, Map.fetch!(vars, &1)}),
        Map.new(@chart_tokens, &{&1, Map.fetch!(chart, &1)})
      )
    end

    %{
      description:
        "Colours of the MetriOwl web interface for the apps (openspec change add-mobile-apps, task 2.4). Generated " <>
          "from assets/css/tokens.css by test/metriowl_web/public/mobile_contract_test.exs; do not edit by hand. " <>
          "Meaning of each token: docs/mobile/design/README.md.",
      brand: @brand,
      light: pick.(light, chart_light),
      dark: pick.(dark, chart_dark)
    }
  end

  # Custom properties of the first block that starts with `opening` (the text after it up to the closing brace).
  defp block(css, opening) do
    [_, rest] = String.split(css, opening, parts: 2)
    body = opening |> String.split("{") |> List.last() |> Kernel.<>(rest |> String.split("}", parts: 2) |> hd())

    ~r/--([a-z0-9-]+):\s*(#[0-9a-fA-F]{6})\b/
    |> Regex.scan(body)
    |> Map.new(fn [_, name, value] -> {name, String.downcase(value)} end)
  end
end
