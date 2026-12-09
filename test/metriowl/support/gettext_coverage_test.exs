defmodule MetriOwl.Support.GettextCoverageTest do
  @moduledoc """
  Every `dgettext("support", "English text")` literal under `lib/` has a non-empty German translation in
  `priv/gettext/de/LC_MESSAGES/support.po`, and the catalogue holds nothing that no code uses.
  """
  use ExUnit.Case, async: true

  defp catalogue do
    "priv/gettext/de/LC_MESSAGES/support.po"
    |> File.read!()
    |> String.split("\n")
    |> Enum.reduce({[], nil, nil}, fn line, {entries, current, mode} ->
      cond do
        String.starts_with?(line, "msgid ") ->
          entries = if current, do: [current | entries], else: entries
          {entries, %{id: unquote_po(line, "msgid "), str: ""}, :id}

        String.starts_with?(line, "msgstr ") ->
          {entries, %{current | str: unquote_po(line, "msgstr ")}, :str}

        String.starts_with?(line, "\"") and mode == :id ->
          {entries, %{current | id: current.id <> unquote_po(line, "")}, mode}

        String.starts_with?(line, "\"") and mode == :str ->
          {entries, %{current | str: current.str <> unquote_po(line, "")}, mode}

        true ->
          {entries, current, mode}
      end
    end)
    |> then(fn {entries, current, _} -> if current, do: [current | entries], else: entries end)
    |> Enum.reject(&(&1.id == ""))
    |> Map.new(&{&1.id, &1.str})
  end

  defp unquote_po(line, prefix) do
    line
    |> String.replace_prefix(prefix, "")
    |> String.trim()
    |> String.trim_leading("\"")
    |> String.trim_trailing("\"")
    |> String.replace("\\\"", "\"")
    |> String.replace("\\n", "\n")
  end

  defp literals do
    regex = ~r/dgettext\(\s*"support"\s*,\s*"((?:[^"\\]|\\.)*)"/s

    "lib/**/*.ex"
    |> Path.wildcard()
    |> Enum.flat_map(fn file ->
      regex |> Regex.scan(File.read!(file), capture: :all_but_first) |> List.flatten()
    end)
    |> Enum.map(&String.replace(&1, "\\\"", "\""))
    |> Enum.uniq()
  end

  test "every literal has a German translation" do
    catalogue = catalogue()
    assert literals() != []

    missing = Enum.reject(literals(), &(String.trim(Map.get(catalogue, &1, "")) != ""))
    assert missing == [], "missing German translations in support.po: #{inspect(missing)}"
  end

  test "the catalogue has no unused entries" do
    unused = Map.keys(catalogue()) -- literals()
    assert unused == [], "unused entries in support.po: #{inspect(unused)}"
  end

  test "placeholders match between English and German" do
    for {id, str} <- catalogue() do
      assert Regex.scan(~r/%\{\w+\}/, id) |> Enum.sort() == Regex.scan(~r/%\{\w+\}/, str) |> Enum.sort(), id
    end
  end
end
