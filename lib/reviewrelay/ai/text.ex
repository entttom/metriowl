defmodule ReviewRelay.AI.Text do
  @moduledoc "Small text helpers shared by the AI modules (token sets, similarity, lenient JSON)."

  @memory_stop MapSet.new(~w(der die das und oder ein eine ist sind war mit für von auf zu ich wir sie es nicht
    the a an and or is are was with for from to i we you it not))

  @doc """
  Token set of `response-memory.ts`: lowercase, NFC, non `[a-z0-9äöüß]` → space, words ≥3 chars without stop words,
  first 80 tokens.
  """
  def memory_tokens(value) do
    value
    |> split_words()
    |> Enum.filter(&(String.length(&1) >= 3 and not MapSet.member?(@memory_stop, &1)))
    |> Enum.take(80)
    |> MapSet.new()
  end

  @doc "Token set of `review-enrichment.ts` (words ≥3 chars, no stop words)."
  def enrichment_tokens(value) do
    value |> split_words() |> Enum.filter(&(String.length(&1) >= 3)) |> MapSet.new()
  end

  defp split_words(value) do
    value
    |> to_string()
    |> String.downcase()
    |> :unicode.characters_to_nfc_binary()
    |> String.replace(~r/[^a-z0-9äöüß]+/iu, " ")
    |> String.split(~r/\s+/u, trim: true)
  end

  @doc "Cosine similarity of two token sets (`n / sqrt(|a|·|b|)`)."
  def cosine(a, b) do
    if MapSet.size(a) == 0 or MapSet.size(b) == 0 do
      0.0
    else
      MapSet.size(MapSet.intersection(a, b)) / :math.sqrt(MapSet.size(a) * MapSet.size(b))
    end
  end

  @doc "Jaccard similarity of two token sets."
  def jaccard(a, b) do
    if MapSet.size(a) == 0 or MapSet.size(b) == 0 do
      0.0
    else
      n = MapSet.size(MapSet.intersection(a, b))
      n / (MapSet.size(a) + MapSet.size(b) - n)
    end
  end

  @doc "Strips a ```json fence and surrounding whitespace."
  def unfence(raw) do
    raw
    |> to_string()
    |> String.trim()
    |> String.replace(~r/^```(?:json)?\s*/i, "")
    |> String.replace(~r/\s*```$/, "")
    |> String.trim()
  end

  @doc "Lenient JSON parse: whole text, else the first `open`…last `close` slice. Returns `{:ok, term}` or `:error`."
  def lenient_json(raw, open, close) do
    text = unfence(raw)

    case Jason.decode(text) do
      {:ok, value} ->
        {:ok, value}

      _ ->
        with {start, _} <- :binary.match(text, open),
             [_ | _] = ends <- :binary.matches(text, close),
             {stop, _} = List.last(ends),
             true <- stop > start,
             {:ok, value} <- Jason.decode(binary_part(text, start, stop - start + 1)) do
          {:ok, value}
        else
          _ -> :error
        end
    end
  end

  @doc "UTF-16-free character slice (`String.slice/3`)."
  def clip(nil, _max), do: ""
  def clip(value, max), do: String.slice(to_string(value), 0, max)
end
