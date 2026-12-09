defmodule MetriOwlWeb.Support.Body do
  @moduledoc """
  Request bodies of the app endpoints, read **after** the app key and the installation secret were verified (the
  endpoint parsers skip these paths, see `MetriOwlWeb.LimitedMultipart`): JSON objects (at most 64 KB) or
  `multipart/form-data` (at most 10 MB in total, the endpoint limit). Returns the parameters as a map; files are
  `%Plug.Upload{}` values (temporary files that Plug removes with the request).
  """
  import Plug.Conn

  import MetriOwlWeb.Public.APIHelpers, only: [content_type: 1, content_length: 1, json_body: 2]

  @max_json 64_000
  @max_multipart 10_000_000

  @spec read(Plug.Conn.t()) :: {:ok, map(), Plug.Conn.t()} | {:error, atom()}
  def read(conn) do
    type = content_type(conn)

    cond do
      String.starts_with?(type, "multipart/form-data") -> multipart(conn)
      String.contains?(type, "application/json") -> json(conn)
      type == "" and content_length(conn) == 0 -> {:ok, %{}, conn}
      true -> {:error, :unsupported_media_type}
    end
  end

  defp json(conn) do
    case json_body(conn, @max_json) do
      {:ok, %{} = params, conn} -> {:ok, params, conn}
      {:ok, _other, _conn} -> {:error, :invalid_body}
      {:error, :too_large, _conn} -> {:error, :payload_too_large}
      {:error, _reason, _conn} -> {:error, :invalid_body}
    end
  end

  defp multipart(conn) do
    opts = Plug.Parsers.MULTIPART.init(length: @max_multipart)

    case Plug.Parsers.MULTIPART.parse(conn, "multipart", "form-data", %{}, opts) do
      {:ok, params, conn} -> {:ok, params, conn}
      _ -> {:error, :invalid_body}
    end
  rescue
    Plug.Parsers.RequestTooLargeError -> {:error, :payload_too_large}
    _ -> {:error, :invalid_body}
  end

  @doc "All uploaded files of the parameters (any field name; lists of files included)."
  @spec uploads(map()) :: [Plug.Upload.t()]
  def uploads(params) when is_map(params) do
    params |> Map.values() |> List.flatten() |> Enum.filter(&match?(%Plug.Upload{}, &1))
  end

  @doc "First value of a request header or nil."
  def header(conn, name), do: conn |> get_req_header(name) |> List.first()
end
