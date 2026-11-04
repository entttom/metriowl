defmodule ReviewRelay.ASO.Diff do
  @moduledoc """
  Word-level text diff for listing comparisons. **Owner: ASO agent (4).** Pure.

  Segments are `{:eq | :del | :ins, text}`; whitespace stays attached to the words so that joining all `:eq` and
  `:del` segments gives the old text and all `:eq` and `:ins` segments the new one.
  """

  @type segment :: {:eq | :del | :ins, String.t()}

  @doc """
  Diff of two texts (`nil` counts as the empty text).

      iex> ReviewRelay.ASO.Diff.words("Foo", "Foo Pro")
      [eq: "Foo", ins: " Pro"]
      iex> ReviewRelay.ASO.Diff.words("a b c", "a x c")
      [eq: "a ", del: "b", ins: "x", eq: " c"]
      iex> ReviewRelay.ASO.Diff.words(nil, "neu")
      [ins: "neu"]
      iex> ReviewRelay.ASO.Diff.words("same", "same")
      [eq: "same"]
  """
  @spec words(String.t() | nil, String.t() | nil) :: [segment()]
  def words(old, new) do
    old = old || ""
    new = new || ""

    cond do
      old == new and old == "" -> []
      old == new -> [eq: old]
      true -> do_diff(old, new)
    end
  end

  defp do_diff(old, new) do
    old
    |> tokens()
    |> List.myers_difference(tokens(new))
    |> Enum.map(fn {op, parts} -> {op, IO.iodata_to_binary(parts)} end)
    |> Enum.reject(fn {_op, text} -> text == "" end)
    |> merge_adjacent()
    |> collapse()
  end

  # Changes separated only by whitespace form one block: one deletion followed by one insertion.
  defp collapse([]), do: []
  defp collapse([{:eq, _} = segment | rest]), do: [segment | collapse(rest)]

  defp collapse(list) do
    {{deleted, inserted}, rest} = take_block(list, {"", ""})

    block =
      Enum.reject([{:del, deleted}, {:ins, inserted}], fn {_op, text} -> text == "" end)

    block ++ collapse(rest)
  end

  defp take_block([{:del, text} | rest], {deleted, inserted}), do: take_block(rest, {deleted <> text, inserted})
  defp take_block([{:ins, text} | rest], {deleted, inserted}), do: take_block(rest, {deleted, inserted <> text})

  defp take_block([{:eq, text}, {op, _} | _] = list, {deleted, inserted}) when op in [:del, :ins] do
    if String.trim(text) == "" do
      [_ | rest] = list
      take_block(rest, {deleted <> text, inserted <> text})
    else
      {{deleted, inserted}, list}
    end
  end

  defp take_block(rest, acc), do: {acc, rest}

  # words and the whitespace/punctuation between them are separate tokens
  defp tokens(text), do: Regex.split(~r/(\s+)/u, text, include_captures: true, trim: true)

  defp merge_adjacent(segments) do
    segments
    |> Enum.reduce([], fn
      {op, text}, [{op, previous} | rest] -> [{op, previous <> text} | rest]
      segment, acc -> [segment | acc]
    end)
    |> Enum.reverse()
  end
end
