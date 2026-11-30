defmodule MetriOwl.ProductAnalytics.JSON do
  @moduledoc "camelCase keys for REST and MCP results (like the other `/api/v1` endpoints); dates and event properties stay as they are."

  @doc "Converts map keys (atoms or snake_case strings) to camelCase and tuples to lists (JSON has none), recursively."
  def camelize(%Date{} = v), do: v
  def camelize(%DateTime{} = v), do: v
  def camelize(%NaiveDateTime{} = v), do: v
  def camelize(%_{} = struct), do: struct |> Map.from_struct() |> camelize()

  # Event properties keep the names the app sent.
  def camelize(map) when is_map(map),
    do: Map.new(map, fn {k, v} -> {camel_key(k), if(k in [:props, "props"], do: v, else: camelize(v))} end)

  def camelize(list) when is_list(list), do: Enum.map(list, &camelize/1)
  # Date ranges (`{from, to}`, `Signals.release_usage/4`) become `[from, to]`, like in the sales results.
  def camelize(tuple) when is_tuple(tuple), do: tuple |> Tuple.to_list() |> camelize()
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
