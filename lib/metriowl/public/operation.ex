defmodule MetriOwl.Public.Operation do
  @moduledoc """
  One operation of the public API: the single description from which the REST endpoint under `/api/v1/`, the MCP
  tool and the OpenAPI entry are built (`MetriOwl.Public.Operations`).

  Fields:

    * `name` – MCP tool name, `<area>_<object>_<action>` (lowercase with underscores)
    * `method`, `path` – REST endpoint (`"/v1/apps/:id"`), `nil` for MCP-only tools
    * `permissions` – catalog permissions required (`MetriOwl.Auth.Permissions`), all of them
    * `min_role` – role the user needs at least (`"viewer"`, `"editor"`, `"admin"`)
    * `summary`, `description` – English texts (tool description, OpenAPI)
    * `input` – JSON Schema of the input (path, query and body parameters merged); `writeOnly` marks secrets
    * `output` – optional JSON Schema of the result (`outputSchema`)
    * `read_only?`, `destructive?`, `idempotent?` – MCP annotations
    * `paginated?` – list result, sliced with `limit`/`cursor` unless the operation pages itself
    * `max_body` – request size limit in bytes (default 64 000)
    * `response` – `:json` (default) or `:file` (`run` returns `{:file, type, filename, body}`; REST only unless
      `mcp_image?` is set)
    * `mcp_image?` – a `:file` operation that is also an MCP tool: its JPEG or PNG is returned as an image block
    * `rest_only?` – REST endpoint without an MCP tool (device endpoints, uploads)
    * `etag?` – REST answers carry an `ETag` of the body; `If-None-Match` with the same value gives 304
    * `body` – `:json` (default) or `:binary`: the raw request body is passed as `input["body"]` with its content
      type in `input["contentType"]` (uploads, REST only)
    * `run` – `fn actor, input -> result` with string-keyed `input`. Results: `{:ok, value}`, `{:accepted, value}`
      (202), `{:page, items, next_cursor}`, `{:file, content_type, filename, binary}`, `{:error, %UserError{}}`,
      `{:error, :not_found}`, `{:error, :forbidden}`, `{:error, {:forbidden, %UserError{}}}`,
      `{:error, {:status, code, error, %UserError{}}}`, `{:error, {:validation, %{field => message}}}`
  """

  @enforce_keys [:name, :permissions, :run]
  defstruct name: nil,
            method: nil,
            path: nil,
            permissions: [],
            min_role: "viewer",
            summary: "",
            description: nil,
            input: %{type: "object", properties: %{}},
            output: nil,
            read_only?: true,
            destructive?: false,
            idempotent?: false,
            paginated?: false,
            max_body: 64_000,
            response: :json,
            mcp_image?: false,
            rest_only?: false,
            etag?: false,
            body: :json,
            run: nil

  @type t :: %__MODULE__{}

  @doc """
  Builds an operation. `method` defaults to `:get` for `read_only?` operations with a path; `idempotent?` defaults
  to true for reads.
  """
  def new(opts) when is_list(opts) do
    op = struct!(__MODULE__, opts)
    method = op.method && op.method |> to_string() |> String.upcase()

    %{
      op
      | method: method,
        idempotent?: Keyword.get(opts, :idempotent?, op.read_only?),
        input: normalize_input(op.input)
    }
  end

  defp normalize_input(input) when is_map(input), do: Map.put_new(input, :type, "object")

  @doc "Path segments with `:param` placeholders."
  def segments(%__MODULE__{path: nil}), do: []
  def segments(%__MODULE__{path: path}), do: path |> String.trim_leading("/") |> String.split("/", trim: true)

  @doc "Names of the path parameters."
  def path_params(%__MODULE__{} = op) do
    for ":" <> name <- segments(op), do: name
  end

  @doc "Matches `segments` of a request against the operation; `{:ok, params}` or `:nomatch`."
  def match(%__MODULE__{} = op, method, segments) do
    pattern = segments(op)

    if op.method == method and length(pattern) == length(segments) do
      Enum.zip(pattern, segments)
      |> Enum.reduce_while({:ok, %{}}, fn
        {":" <> name, value}, {:ok, acc} -> {:cont, {:ok, Map.put(acc, name, value)}}
        {same, same}, acc -> {:cont, acc}
        _, _ -> {:halt, :nomatch}
      end)
    else
      :nomatch
    end
  end

  @doc "MCP tool descriptor."
  def tool(%__MODULE__{} = op) do
    tool = %{
      name: op.name,
      description: tool_description(op),
      inputSchema: mcp_input(op),
      annotations: %{
        title: op.summary,
        readOnlyHint: op.read_only?,
        destructiveHint: op.destructive?,
        idempotentHint: op.idempotent?,
        openWorldHint: false
      }
    }

    if op.output, do: Map.put(tool, :outputSchema, op.output), else: tool
  end

  defp tool_description(op) do
    base = op.description || op.summary

    perms =
      case op.permissions do
        [] -> ""
        list -> " Requires #{Enum.join(list, " and ")}."
      end

    base <> perms
  end

  defp mcp_input(%__MODULE__{paginated?: true} = op) do
    op.input
    |> Map.update(:properties, %{}, fn props ->
      props
      |> Map.put_new(:limit, %{type: "integer", minimum: 1, maximum: 200, description: "Page size (default 50)"})
      |> Map.put_new(:cursor, %{type: "string", description: "nextCursor of the previous page"})
    end)
  end

  defp mcp_input(op), do: op.input
end
