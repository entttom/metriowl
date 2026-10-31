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

  defp check_relative({:ok, %URI{scheme: nil, host: nil} = uri}), do: {:ok, uri}
  defp check_relative(_), do: :error

  defp render(%URI{path: path, query: query, fragment: fragment}) do
    (path || "/") <> if(query, do: "?" <> query, else: "") <> if(fragment, do: "#" <> fragment, else: "")
  end
end
