defmodule ReviewRelay.ProductAnalytics.JSON do
  @moduledoc "camelCase keys for REST and MCP results (like the other `/api/v1` endpoints); dates stay as they are."

  @doc "Converts map keys (atoms or snake_case strings) to camelCase, recursively."
  def camelize(%Date{} = v), do: v
  def camelize(%DateTime{} = v), do: v
  def camelize(%NaiveDateTime{} = v), do: v
  def camelize(%_{} = struct), do: struct |> Map.from_struct() |> camelize()

  def camelize(map) when is_map(map),
    do: Map.new(map, fn {k, v} -> {camel_key(k), camelize(v)} end)

  def camelize(list) when is_list(list), do: Enum.map(list, &camelize/1)
  def camelize(value), do: value

  defp camel_key(key) when is_atom(key), do: key |> Atom.to_string() |> camel_key()

  defp camel_key(key) when is_binary(key) do
    case String.split(key, "_") do
      [one] -> one
      [first | rest] -> first <> Enum.map_join(rest, &String.capitalize/1)
    end
  end

  defp camel_key(key), do: key
end
