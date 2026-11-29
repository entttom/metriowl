defmodule MetriOwl.Public.APIJSON do
  @moduledoc """
  Turns operation results into JSON-safe data for REST and MCP: snake_case keys become camelCase, dates become ISO
  8601, decimals numbers, Ash records maps of their attributes, and fields that hold secrets are removed (a safety
  net; operations should not return them in the first place, see `MetriOwl.Public.Operation`).
  """

  @secret ~r/(password|secret|token_hash|_hash$|encrypted|private_key|api_key$|^key$|key_json|key_pem|credentials|refresh_token|access_token|vapid_private|totp|recovery_codes|webhook_url_enc)/i
  @drop [:__meta__, :__metadata__, :__lateral_join_source__, :__order__, :aggregates, :calculations]

  def clean(%DateTime{} = v), do: DateTime.to_iso8601(v)
  def clean(%NaiveDateTime{} = v), do: v |> DateTime.from_naive!("Etc/UTC") |> DateTime.to_iso8601()
  def clean(%Date{} = v), do: Date.to_iso8601(v)
  def clean(%Time{} = v), do: Time.to_iso8601(v)
  def clean(%Decimal{} = v), do: Decimal.to_float(v)
  def clean(%MapSet{} = v), do: v |> MapSet.to_list() |> clean()
  def clean(%Ash.NotLoaded{}), do: nil
  def clean(%Ash.ForbiddenField{}), do: nil

  def clean(%{__struct__: _} = struct) do
    struct |> Map.from_struct() |> Map.drop(@drop) |> clean()
  end

  def clean(map) when is_map(map) do
    map
    |> Enum.reject(fn {k, _} -> secret_key?(k) or k in @drop end)
    |> Map.new(fn {k, v} -> {camel(k), clean(v)} end)
  end

  def clean(list) when is_list(list) do
    if list != [] and Keyword.keyword?(list), do: list |> Map.new() |> clean(), else: Enum.map(list, &clean/1)
  end

  def clean(tuple) when is_tuple(tuple), do: tuple |> Tuple.to_list() |> clean()
  def clean(value) when is_atom(value) and value not in [nil, true, false], do: to_string(value)
  def clean(value), do: value

  @doc "True for keys that hold secrets (never part of an API answer)."
  def secret_key?(key) do
    text = to_string(key)

    Regex.match?(@secret, text) and
      not String.ends_with?(text, ["Configured", "_configured", "_set", "Prefix", "_prefix", "_hint", "Hint"])
  end

  @doc "snake_case → camelCase (strings and atoms); other keys unchanged."
  def camel(key) when is_atom(key), do: key |> Atom.to_string() |> camel()

  def camel(key) when is_binary(key) do
    case String.split(key, "_") do
      [single] -> single
      [first | rest] -> first <> Enum.map_join(rest, &String.capitalize/1)
    end
  end

  def camel(key), do: key
end
