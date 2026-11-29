defmodule MetriOwl.Public.Schema do
  @moduledoc """
  Validates operation input against the subset of JSON Schema the operations use: `type` (`object`, `string`,
  `integer`, `number`, `boolean`, `array`, or a list of them), `properties`, `required`, `enum`, `minimum`/`maximum`,
  `minLength`/`maxLength`, `maxItems`, `items`, `format` (`date`, `date-time`, `uuid`, `email`, `uri`) and
  `additionalProperties: false` (unknown keys are dropped, not rejected, so clients can send extra fields).

  Query strings arrive as text, so strings are coerced to integers, numbers and booleans, and a comma-separated
  string to an array of strings. Returns `{:ok, input}` with string keys or `{:error, %{"field.path" => message}}`.
  """

  @uuid ~r/^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$/

  def validate(schema, input) do
    errors = %{}
    {value, errors} = check(schema, stringify(input || %{}), "", errors)
    if errors == %{}, do: {:ok, value}, else: {:error, errors}
  end

  defp check(schema, value, path, errors) do
    types = schema |> get(:type) |> List.wrap() |> Enum.map(&to_string/1)

    cond do
      is_nil(value) ->
        {nil, errors}

      types == [] ->
        {value, errors}

      true ->
        case Enum.find_value(types, &coerce(&1, value)) do
          {:ok, coerced} -> constraints(schema, coerced, path, errors)
          nil -> {value, Map.put(errors, field(path), "must be of type #{Enum.join(types, " or ")}")}
        end
    end
  end

  defp coerce("object", value) when is_map(value), do: {:ok, value}
  defp coerce("string", value) when is_binary(value), do: {:ok, value}
  defp coerce("integer", value) when is_integer(value), do: {:ok, value}
  defp coerce("integer", value) when is_float(value) and value == trunc(value), do: {:ok, trunc(value)}

  defp coerce("integer", value) when is_binary(value) do
    case Integer.parse(String.trim(value)) do
      {n, ""} -> {:ok, n}
      _ -> nil
    end
  end

  defp coerce("number", value) when is_number(value), do: {:ok, value}

  defp coerce("number", value) when is_binary(value) do
    case Float.parse(String.trim(value)) do
      {n, ""} -> {:ok, if(n == trunc(n) and not String.contains?(value, "."), do: trunc(n), else: n)}
      _ -> nil
    end
  end

  defp coerce("boolean", value) when is_boolean(value), do: {:ok, value}
  defp coerce("boolean", value) when value in ["true", "1"], do: {:ok, true}
  defp coerce("boolean", value) when value in ["false", "0"], do: {:ok, false}
  defp coerce("array", value) when is_list(value), do: {:ok, value}

  defp coerce("array", value) when is_binary(value),
    do: {:ok, value |> String.split(",", trim: true) |> Enum.map(&String.trim/1)}

  defp coerce(_, _), do: nil

  defp constraints(schema, value, path, errors) when is_map(value) do
    props = schema |> get(:properties) |> stringify_keys()
    required = schema |> get(:required) |> List.wrap() |> Enum.map(&to_string/1)
    closed? = get(schema, :additionalProperties) == false

    errors =
      Enum.reduce(required, errors, fn key, acc ->
        if blank?(Map.get(value, key)), do: Map.put(acc, field(join(path, key)), "is required"), else: acc
      end)

    Enum.reduce(value, {%{}, errors}, fn {key, item}, {acc, errs} ->
      case Map.fetch(props, key) do
        {:ok, sub} ->
          {checked, errs} = check(sub, item, join(path, key), errs)
          {Map.put(acc, key, checked), errs}

        :error when closed? ->
          {acc, errs}

        :error ->
          {Map.put(acc, key, item), errs}
      end
    end)
  end

  defp constraints(schema, value, path, errors) when is_list(value) do
    errors =
      case get(schema, :maxItems) do
        max when is_integer(max) and length(value) > max ->
          Map.put(errors, field(path), "must have at most #{max} items")

        _ ->
          errors
      end

    case get(schema, :items) do
      nil ->
        {value, errors}

      items ->
        {list, errs} =
          value
          |> Enum.with_index()
          |> Enum.reduce({[], errors}, fn {item, i}, {acc, errs} ->
            {checked, errs} = check(items, item, "#{path}[#{i}]", errs)
            {[checked | acc], errs}
          end)

        {Enum.reverse(list), errs}
    end
  end

  defp constraints(schema, value, path, errors) do
    checks = [
      fn -> enum(schema, value) end,
      fn -> range(schema, value) end,
      fn -> length_check(schema, value) end,
      fn -> format(get(schema, :format), value) end
    ]

    case Enum.find_value(checks, & &1.()) do
      nil -> {value, errors}
      message -> {value, Map.put(errors, field(path), message)}
    end
  end

  defp enum(schema, value) do
    case get(schema, :enum) do
      nil -> nil
      list -> if value in list, do: nil, else: "must be one of #{Enum.map_join(list, ", ", &to_string/1)}"
    end
  end

  defp range(schema, value) when is_number(value) do
    min = get(schema, :minimum)
    max = get(schema, :maximum)

    cond do
      is_number(min) and value < min -> "must be at least #{min}"
      is_number(max) and value > max -> "must be at most #{max}"
      true -> nil
    end
  end

  defp range(_, _), do: nil

  defp length_check(schema, value) when is_binary(value) do
    min = get(schema, :minLength)
    max = get(schema, :maxLength)
    len = String.length(value)

    cond do
      is_integer(min) and len < min -> "must have at least #{min} characters"
      is_integer(max) and len > max -> "must have at most #{max} characters"
      true -> nil
    end
  end

  defp length_check(_, _), do: nil

  defp format(nil, _), do: nil
  defp format(_, ""), do: nil

  defp format("date", v) when is_binary(v),
    do: if(match?({:ok, _}, Date.from_iso8601(v)), do: nil, else: "must be a date (YYYY-MM-DD)")

  defp format("date-time", v) when is_binary(v),
    do: if(match?({:ok, _, _}, DateTime.from_iso8601(v)), do: nil, else: "must be an ISO 8601 date-time")

  defp format("uuid", v) when is_binary(v), do: if(Regex.match?(@uuid, v), do: nil, else: "must be a UUID")
  defp format("email", v) when is_binary(v), do: if(String.contains?(v, "@"), do: nil, else: "must be an email address")

  defp format("uri", v) when is_binary(v) do
    case URI.parse(v) do
      %URI{scheme: s, host: h} when s in ["http", "https"] and is_binary(h) and h != "" -> nil
      _ -> "must be an http(s) URL"
    end
  end

  defp format(_, _), do: nil

  defp blank?(nil), do: true
  defp blank?(""), do: true
  defp blank?(_), do: false

  defp join("", key), do: key
  defp join(path, key), do: path <> "." <> key
  defp field(""), do: "input"
  defp field(path), do: path

  defp get(map, key) when is_map(map), do: Map.get(map, key, Map.get(map, to_string(key)))
  defp get(_, _), do: nil

  defp stringify_keys(nil), do: %{}
  defp stringify_keys(map) when is_map(map), do: Map.new(map, fn {k, v} -> {to_string(k), v} end)

  @doc "Deep-converts atom keys to strings."
  def stringify(map) when is_map(map) and not is_struct(map),
    do: Map.new(map, fn {k, v} -> {to_string(k), stringify(v)} end)

  def stringify(list) when is_list(list), do: Enum.map(list, &stringify/1)
  def stringify(value), do: value
end
