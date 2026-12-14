defmodule MetriOwlWeb.API.V1.OperationController do
  @moduledoc """
  Every REST endpoint under `/api/v1/` that is described by `MetriOwl.Public.Operations` (all except the earlier
  hand-written v1 controllers, which keep their routes and formats).

  Order: find the operation (404, or 405 with `Allow` when only the method is wrong), authenticate the bearer token
  with `X-MetriOwl-Tenant` (401), check content type (415) and size (413) of a non-empty body, parse it (400), then
  `MetriOwl.Public.Executor` (permissions 403, role 403, validation 422, the operation). `POST` honours
  `Idempotency-Key`. `detail` follows `Accept-Language` (German for `de`, else English).
  """
  use MetriOwlWeb, :controller

  import MetriOwlWeb.Public.APIHelpers

  alias MetriOwl.Public.{Executor, Idempotency, Operations}

  def dispatch(conn, %{"path" => rest}) do
    segments = ["v1" | rest]
    method = conn.method
    locale = locale(conn)

    case Operations.route(method, segments) do
      {op, path_params} ->
        with {:auth, {:ok, actor}} <- {:auth, authenticate_any(conn)},
             {:body, {:ok, body, conn}} <- {:body, read_input(conn, method, op)} do
          input = conn.query_params |> Map.merge(body) |> Map.merge(path_params)
          respond(conn, op, actor, input, locale)
        else
          {:auth, _} ->
            unauthorized(conn, Enum.join(op.permissions, " "))

          {:body, {:error, status, code, conn}} ->
            json_resp(conn, status, %{error: code})
        end

      nil ->
        if Operations.path_exists?(segments) do
          conn |> put_resp_header("allow", allowed(segments)) |> json_resp(405, %{error: "method_not_allowed"})
        else
          json_resp(conn, 404, %{error: "not_found"})
        end
    end
  end

  # A raw body (image upload) is not valid JSON text: it enters the fingerprint as its hash.
  defp fingerprint_input(%{body: :binary}, %{"body" => body} = input) when is_binary(body),
    do: Map.put(input, "body", :crypto.hash(:sha256, body) |> Base.encode16(case: :lower))

  defp fingerprint_input(_op, input), do: input

  defp respond(conn, op, actor, input, locale) do
    run = fn -> answer(Executor.run(op, actor, input, locale)) end

    case {conn.method, get_req_header(conn, "idempotency-key")} do
      {"POST", [key | _]} when byte_size(key) in 1..200 and op.response == :json ->
        fingerprint = op.name <> "\n" <> Jason.encode!(fingerprint_input(op, input))

        case Idempotency.run(actor.tenant_id, actor.token_id || "", key, fingerprint, fn ->
               case run.() do
                 {:json, status, body} -> {status, body}
               end
             end) do
          {:run, status, body} -> json_resp(conn, status, body)
          {:replay, status, body} -> conn |> put_resp_header("idempotent-replayed", "true") |> json_resp(status, body)
          {:conflict, code} -> json_resp(conn, 409, %{error: code})
        end

      _ ->
        case run.() do
          {:json, 200, body} when op.etag? and conn.method == "GET" -> etag_resp(conn, body)
          {:json, status, body} -> json_resp(conn, status, body)
          {:file, type, filename, body} -> send_file_resp(conn, type, filename, body)
        end
    end
  end

  defp answer({:ok, status, body}), do: {:json, status, body}
  defp answer({:file, type, filename, body}), do: {:file, type, filename, body}

  defp answer({:error, status, code, detail, extra}),
    do: {:json, status, Map.merge(%{error: code, detail: detail}, extra)}

  # Operations with `etag?`: the tag is a hash of the answer without its creation time (`generatedAt`), so an
  # unchanged state keeps its tag; a matching `If-None-Match` gives 304 without a body.
  defp etag_resp(conn, body) do
    tag = etag(body)
    conn = conn |> no_store() |> put_resp_header("etag", tag)

    if none_match?(conn, tag),
      do: send_resp(conn, 304, ""),
      else: conn |> put_status(200) |> json(body)
  end

  @doc false
  def etag(%{data: data} = body) when is_map(data), do: hash_tag(%{body | data: Map.delete(data, "generatedAt")})
  def etag(body), do: hash_tag(body)

  defp hash_tag(body) do
    hash = :crypto.hash(:sha256, :erlang.term_to_binary(body, [:deterministic]))
    ~s("#{Base.url_encode64(binary_part(hash, 0, 18), padding: false)}")
  end

  defp none_match?(conn, tag) do
    conn
    |> get_req_header("if-none-match")
    |> Enum.flat_map(&String.split(&1, ","))
    |> Enum.map(&(&1 |> String.trim() |> String.replace_prefix("W/", "")))
    |> Enum.any?(&(&1 == tag or &1 == "*"))
  end

  # Always a download (attachment, nosniff), never rendered by the browser.
  defp send_file_resp(conn, type, filename, body) do
    conn
    |> no_store()
    |> put_resp_header("x-content-type-options", "nosniff")
    |> send_download({:binary, body}, filename: filename, content_type: type, disposition: :attachment)
  end

  defp authenticate_any(conn), do: MetriOwl.Auth.ApiTokens.authenticate(conn.req_headers)

  defp read_input(conn, "GET", _op), do: {:ok, %{}, conn}

  defp read_input(conn, method, %{body: :binary} = op) when method in ["POST", "PUT"],
    do: binary_body(conn, op.max_body)

  defp read_input(conn, _method, op), do: maybe_body(conn, op.max_body)

  # Uploads (`body: :binary`): the raw bytes as `input["body"]` and the content type without parameters as
  # `input["contentType"]`; no JSON check, the operation validates the type. Over `max` it is 413.
  defp binary_body(conn, max) do
    if content_length(conn) > max do
      {:error, 413, "payload_too_large", conn}
    else
      case raw_body(conn, max) do
        {:ok, body, conn} ->
          type = conn |> content_type() |> String.split(";") |> List.first() |> String.trim()
          {:ok, %{"body" => body, "contentType" => type}, conn}

        {:error, :too_large, conn} ->
          {:error, 413, "payload_too_large", conn}

        {:error, _, conn} ->
          {:error, 400, "invalid_body", conn}
      end
    end
  end

  defp maybe_body(conn, max) do
    if content_length(conn) > max do
      {:error, 413, "payload_too_large", conn}
    else
      case raw_body(conn, max) do
        {:ok, "", conn} ->
          {:ok, %{}, conn}

        {:ok, body, conn} ->
          cond do
            String.trim(body) == "" ->
              {:ok, %{}, conn}

            not String.contains?(content_type(conn), "application/json") ->
              {:error, 415, "content_type_required", conn}

            true ->
              decode(body, conn)
          end

        {:error, :too_large, conn} ->
          {:error, 413, "payload_too_large", conn}

        {:error, _, conn} ->
          {:error, 400, "invalid_json", conn}
      end
    end
  end

  defp decode(body, conn) do
    case Jason.decode(body) do
      {:ok, map} when is_map(map) -> {:ok, map, conn}
      {:ok, _} -> {:error, 400, "json_object_required", conn}
      _ -> {:error, 400, "invalid_json", conn}
    end
  end

  defp allowed(segments) do
    ~w(GET POST PUT PATCH DELETE)
    |> Enum.filter(&Operations.route(&1, segments))
    |> Enum.join(", ")
  end

  @doc false
  def locale(conn) do
    case get_req_header(conn, "accept-language") do
      [value | _] -> if value |> String.downcase() |> String.trim() |> String.starts_with?("de"), do: "de", else: "en"
      _ -> "en"
    end
  end
end
