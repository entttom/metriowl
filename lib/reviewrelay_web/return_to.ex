defmodule ReviewRelayWeb.ReturnTo do
  @moduledoc """
  Open-redirect guard (`src/lib/return-to.ts`). Only same-origin relative paths are accepted; absolute or
  protocol-relative URLs, backslashes and control characters fall back.
  """

  @doc "Any same-origin relative path (login return_to)."
  def safe(value, default \\ "/") do
    case parse(value) do
      {:ok, uri} -> if String.starts_with?(uri.path || "/", "/api/"), do: default, else: render(uri)
      :error -> default
    end
  end

  @doc "Like `safeReturnPath(value, fallback, allowedPrefixes)`: the path must be one of the prefixes or below."
  def safe(value, fallback, allowed_prefixes) when is_list(allowed_prefixes) do
    with {:ok, uri} <- parse(value),
         path = uri.path || "/",
         true <-
           Enum.any?(allowed_prefixes, fn prefix ->
             path == prefix or String.starts_with?(path, String.trim_trailing(prefix, "/") <> "/")
           end) do
      render(uri)
    else
      _ -> fallback
    end
  end

  defp parse(value) when is_binary(value) do
    raw = String.trim(value)

    cond do
      raw == "" or byte_size(raw) > 500 -> :error
      not String.starts_with?(raw, "/") or String.starts_with?(raw, "//") -> :error
      Regex.match?(~r/[\\\x{0000}-\x{001f}\x{007f}]/u, raw) -> :error
      true -> {:ok, URI.parse(raw)} |> check_relative()
    end
  end

  defp parse(_), do: :error

  # The path is normalized like the WHATWG URL parser of the TS version (`new URL(raw, base).pathname`): dot segments
  # (also percent-encoded `%2e`) are resolved before the prefix check, so `/feedback/../users` becomes `/users`.
  defp check_relative({:ok, %URI{scheme: nil, host: nil} = uri}), do: {:ok, %{uri | path: normalize(uri.path || "/")}}
  defp check_relative(_), do: :error

  @doc false
  def normalize("/" <> rest) do
    {segments, trailing?} =
      rest
      |> String.split("/")
      |> Enum.reduce({[], false}, fn segment, {acc, _} ->
        case dot_segment(segment) do
          :current -> {acc, true}
          :parent -> {Enum.drop(acc, 1), true}
          nil -> {[segment | acc], false}
        end
      end)

    path = "/" <> (segments |> Enum.reverse() |> Enum.join("/"))
    if trailing? and segments != [], do: path <> "/", else: path
  end

  def normalize(path), do: path

  defp dot_segment(segment) do
    case String.downcase(segment) do
      s when s in [".", "%2e"] -> :current
      s when s in ["..", ".%2e", "%2e.", "%2e%2e"] -> :parent
      _ -> nil
    end
  end

  defp render(%URI{path: path, query: query, fragment: fragment}) do
    (path || "/") <> if(query, do: "?" <> query, else: "") <> if(fragment, do: "#" <> fragment, else: "")
  end
end
