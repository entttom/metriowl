defmodule ReviewRelay.ASO.AIClient do
  @moduledoc """
  The AI access of the ASO area (operations `aso_suggest`, `aso_localize`, `aso_keywords`). **Owner: ASO agent (4).**

  A thin indirection over `ReviewRelay.AI.OpenAI` so that tests can install a fake client
  (`Application.put_env(:reviewrelay, :aso_ai_client, FakeModule)`; the fake implements `configured?/1` and
  `respond/4`). In demo mode `OpenAI.respond/4` answers through `AI.DemoResponder` and sends no request.

  The model answers are untrusted text: `parse_json/1` extracts JSON leniently (code fences, text before and after),
  and every caller validates what it gets (limits, whitelists, `ASO.Rules`).
  """

  alias ReviewRelay.AI.OpenAI

  @doc "The client module (the real one unless a test installed another)."
  @spec client() :: module()
  def client, do: Application.get_env(:reviewrelay, :aso_ai_client, OpenAI)

  @doc "True when the tenant has AI access (own provider, server access or the demo AI)."
  @spec configured?(String.t()) :: boolean()
  def configured?(tenant_id), do: client().configured?(tenant_id)

  @doc "`{:ok, %{text, model, usage}}` or `{:error, %UserError{}}` (budget and provider errors are user errors)."
  @spec respond(String.t(), String.t(), map(), keyword()) :: {:ok, map()} | {:error, term()}
  def respond(tenant_id, operation, params, opts), do: client().respond(tenant_id, operation, params, opts)

  @doc """
  Parses the first JSON object or array of a model answer.

      iex> ReviewRelay.ASO.AIClient.parse_json(~s(Here you go:\\n```json\\n{"a": [1, 2]}\\n```))
      {:ok, %{"a" => [1, 2]}}
      iex> ReviewRelay.ASO.AIClient.parse_json("no json at all")
      :error
      iex> ReviewRelay.ASO.AIClient.parse_json(~s([{"x": 1}] trailing text))
      {:ok, [%{"x" => 1}]}
  """
  @spec parse_json(String.t() | nil) :: {:ok, term()} | :error
  def parse_json(nil), do: :error

  def parse_json(text) do
    text = text |> String.replace(~r/```(?:json)?/i, "") |> String.trim()

    case Jason.decode(text) do
      {:ok, value} when is_map(value) or is_list(value) -> {:ok, value}
      _ -> extract(text)
    end
  end

  defp extract(text) do
    [{"{", "}"}, {"[", "]"}]
    |> Enum.sort_by(fn {open, _close} -> index_of(text, open) end)
    |> Enum.find_value(:error, fn {open, close} ->
      with start when start != nil <- index_of(text, open),
           stop when stop != nil <- last_index_of(text, close),
           true <- stop > start,
           {:ok, value} <- Jason.decode(binary_part(text, start, stop - start + 1)) do
        {:ok, value}
      else
        _ -> nil
      end
    end)
  end

  defp index_of(text, needle) do
    case :binary.match(text, needle) do
      {index, _} -> index
      :nomatch -> nil
    end
  end

  defp last_index_of(text, needle) do
    case :binary.matches(text, needle) do
      [] -> nil
      matches -> matches |> List.last() |> elem(0)
    end
  end
end
