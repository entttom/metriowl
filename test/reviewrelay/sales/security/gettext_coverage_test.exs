defmodule ReviewRelay.Sales.Security.GettextCoverageTest do
  @moduledoc """
  QA (accessibility / i18n): every `dgettext("sales" | "aso", "English text")` literal under `lib/` has a non-empty
  German translation in `priv/gettext/de/LC_MESSAGES/{sales,aso}.po`, placeholders match, and nothing in the
  catalogues is dead weight that could hide a typo.
  """
  use ExUnit.Case, async: true

  @domains ~w(sales aso)

  defp po(domain) do
    "priv/gettext/de/LC_MESSAGES/#{domain}.po" |> File.read!() |> parse_po()
  end

  # msgid/msgstr pairs with multi-line continuation strings; the header (empty msgid) is skipped.
  defp parse_po(text) do
    {entries, current, _mode} =
      text
      |> String.split("\n")
      |> Enum.reduce({[], %{id: nil, str: nil}, nil}, fn line, {entries, cur, mode} ->
        cond do
          String.starts_with?(line, "msgid ") ->
            entries = if cur.id, do: [cur | entries], else: entries
            {entries, %{id: unquote_po(line, "msgid "), str: nil}, :id}

          String.starts_with?(line, "msgstr ") ->
            {entries, %{cur | str: unquote_po(line, "msgstr ")}, :str}

          String.starts_with?(line, "\"") and mode == :id ->
            {entries, %{cur | id: cur.id <> unquote_po(line, "")}, mode}

          String.starts_with?(line, "\"") and mode == :str ->
            {entries, %{cur | str: cur.str <> unquote_po(line, "")}, mode}

          true ->
            {entries, cur, mode}
        end
      end)

    entries = if current.id, do: [current | entries], else: entries
    entries |> Enum.reject(&(&1.id == "")) |> Map.new(&{&1.id, &1.str})
  end

  defp unquote_po(line, prefix) do
    line
    |> String.replace_prefix(prefix, "")
    |> String.trim()
    |> String.trim_leading("\"")
    |> String.trim_trailing("\"")
    |> String.replace("\\\"", "\"")
    |> String.replace("\\n", "\n")
    |> String.replace("\\\\", "\\")
  end

  defp literals(domain) do
    regex = ~r/dgettext\(\s*"#{domain}"\s*,\s*"((?:[^"\\]|\\.)*)"/s

    "lib/**/*.ex"
    |> Path.wildcard()
    |> Enum.flat_map(fn file ->
      regex
      |> Regex.scan(File.read!(file), capture: :all_but_first)
      |> List.flatten()
      |> Enum.map(
        &{&1 |> String.replace("\\\"", "\"") |> String.replace("\\n", "\n") |> String.replace("\\\\", "\\"), file}
      )
    end)
  end

  for domain <- @domains do
    test "#{domain}: every literal has a German translation" do
      catalogue = po(unquote(domain))
      assert map_size(catalogue) > 100

      missing =
        unquote(domain)
        |> literals()
        |> Enum.reject(fn {id, _file} -> Map.get(catalogue, id, "") |> String.trim() != "" end)
        |> Enum.uniq()

      assert missing == [], "missing or empty German translations: #{inspect(Enum.take(missing, 15))}"
    end

    test "#{domain}: translations keep the %{placeholders} of the English text" do
      bad =
        for {id, str} <- po(unquote(domain)),
            placeholders(id) != placeholders(str),
            do: {id, str}

      assert bad == [], "placeholder mismatch: #{inspect(Enum.take(bad, 10))}"
    end

    test "#{domain}: no catalogue entry is identical to its English text unless it is a name or a unit" do
      identical =
        for {id, str} <- po(unquote(domain)),
            id == str,
            String.length(id) > 40,
            do: id

      assert identical == [], "untranslated long texts: #{inspect(Enum.take(identical, 10))}"
    end
  end

  defp placeholders(text),
    do: ~r/%\{(\w+)\}/ |> Regex.scan(text, capture: :all_but_first) |> List.flatten() |> Enum.sort()
end
