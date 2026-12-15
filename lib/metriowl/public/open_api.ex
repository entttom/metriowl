defmodule MetriOwl.Public.OpenAPI do
  @moduledoc """
  OpenAPI 3.1 document of the REST API (`GET /api/v1/openapi.json`), generated from `MetriOwl.Public.Operations`
  plus the earlier hand-written v1 endpoints. Contains no tenant data; every operation lists its permissions in
  `x-metriowl-permissions` and in the description.
  """

  alias MetriOwl.Public.{Operation, Operations}

  @errors %{
    "400" => "Invalid JSON or cursor",
    "401" => "Missing or invalid token / X-MetriOwl-Tenant",
    "403" => "missing_permission, permission_disabled or forbidden",
    "404" => "Not found",
    "409" => "Idempotency conflict",
    "413" => "Payload too large",
    "415" => "Content-Type application/json required",
    "422" => "Validation failed or the action was refused",
    "429" => "Rate limited"
  }

  def document(server_url \\ nil) do
    ops = Enum.filter(Operations.all(), & &1.path)

    paths =
      ops
      |> Enum.group_by(&openapi_path/1)
      |> Map.new(fn {path, list} -> {path, Map.new(list, &{String.downcase(&1.method), operation(&1)})} end)
      |> Map.merge(legacy_paths())
      |> Map.merge(public_paths())

    %{
      openapi: "3.1.0",
      info: %{
        title: "MetriOwl API",
        version: :metriowl |> Application.spec(:vsn) |> to_string(),
        description:
          "REST API of MetriOwl. Authenticate with `Authorization: Bearer mo_…` and `X-MetriOwl-Tenant: <slug>`. " <>
            "What a token may do is limited by its permissions and the workspace's permission matrix."
      },
      servers: if(server_url, do: [%{url: server_url <> "/api"}], else: [%{url: "/api"}]),
      components: %{
        securitySchemes: %{
          bearer: %{type: "http", scheme: "bearer"},
          tenant: %{type: "apiKey", in: "header", name: "X-MetriOwl-Tenant"}
        },
        schemas: %{
          Error: %{
            type: "object",
            properties: %{
              error: %{type: "string"},
              detail: %{type: "string"},
              requiredPermissions: %{type: "array", items: %{type: "string"}},
              missingPermissions: %{type: "array", items: %{type: "string"}},
              fields: %{type: "object", additionalProperties: %{type: "string"}}
            },
            required: ["error"]
          }
        }
      },
      security: [%{bearer: [], tenant: []}],
      paths: paths
    }
  end

  defp openapi_path(%Operation{path: path}) do
    "/" <>
      (path
       |> String.trim_leading("/")
       |> String.split("/")
       |> Enum.map_join("/", fn
         ":" <> name -> "{#{name}}"
         seg -> seg
       end))
  end

  defp operation(%Operation{} = op) do
    path_params = Operation.path_params(op)
    props = op.input |> get(:properties) |> Kernel.||(%{}) |> Map.new(fn {k, v} -> {to_string(k), v} end)
    required = op.input |> get(:required) |> List.wrap() |> Enum.map(&to_string/1)

    params =
      Enum.map(path_params, fn name ->
        %{name: name, in: "path", required: true, schema: Map.get(props, name, %{type: "string"})}
      end)

    body_props = Map.drop(props, path_params)

    params =
      if op.method in ["GET", "DELETE"] do
        query =
          Enum.map(body_props, fn {name, schema} ->
            %{name: name, in: "query", required: name in required, schema: schema}
          end)

        paging =
          if op.paginated?,
            do: [
              %{name: "limit", in: "query", schema: %{type: "integer", minimum: 1, maximum: 200, default: 50}},
              %{name: "cursor", in: "query", schema: %{type: "string"}}
            ],
            else: []

        params ++ query ++ paging
      else
        params
      end

    base = %{
      operationId: op.name,
      summary: op.summary,
      description: (op.description || op.summary) <> permissions_text(op),
      tags: [op.name |> String.split("_") |> hd()],
      parameters: params,
      "x-metriowl-permissions": op.permissions,
      "x-metriowl-min-role": op.min_role,
      responses: responses(op)
    }

    if op.method in ["POST", "PUT", "PATCH"] and body_props != %{} do
      Map.put(base, :requestBody, %{
        required: Enum.any?(required, &(&1 not in path_params)),
        content: %{
          "application/json" => %{
            schema: %{
              type: "object",
              properties: body_props,
              required: Enum.reject(required, &(&1 in path_params))
            }
          }
        }
      })
    else
      base
    end
  end

  defp responses(op) do
    data = op.output || %{}

    ok =
      if op.response == :file,
        do: %{description: "File", content: %{"application/octet-stream" => %{schema: %{type: "string"}}}},
        else: %{
          description: "OK",
          content: %{
            "application/json" => %{
              schema: %{
                type: "object",
                properties:
                  if(op.paginated?,
                    do: %{data: %{type: "array", items: data}, nextCursor: %{type: ["string", "null"]}},
                    else: %{data: data}
                  )
              }
            }
          }
        }

    errors =
      Map.new(@errors, fn {code, text} ->
        {code,
         %{description: text, content: %{"application/json" => %{schema: %{"$ref" => "#/components/schemas/Error"}}}}}
      end)

    Map.put(errors, "200", ok)
  end

  defp permissions_text(%Operation{permissions: []}), do: ""
  defp permissions_text(%Operation{permissions: p}), do: "\n\nRequires: " <> Enum.join(p, ", ")

  # The hand-written v1 endpoints that existed before the operation directory.
  defp legacy_paths do
    get = fn summary, perm ->
      %{
        "get" => %{
          summary: summary,
          "x-metriowl-permissions": [perm],
          responses: %{"200" => %{description: "OK"}, "401" => %{description: "Unauthorized"}}
        }
      }
    end

    post = fn summary, perm ->
      %{
        "post" => %{
          summary: summary,
          "x-metriowl-permissions": [perm],
          responses: %{"201" => %{description: "Created"}, "401" => %{description: "Unauthorized"}}
        }
      }
    end

    usage =
      for name <- ~w(apps overview daily events features versions retention live breakdown series sessions errors),
          into: %{},
          do: {"/v1/usage/#{name}", get.("Product analytics: #{name}", "usage:read")}

    Map.merge(usage, %{
      "/v1/reviews" => get.("Reviews (newest first, nextBefore paging)", "reviews:read"),
      "/v1/analytics" => get.("Analytics per app", "analytics:read"),
      "/v1/incidents" => get.("Active incidents", "incidents:read"),
      "/v1/reviews/{id}/notes" => post.("Add an internal note", "notes:write"),
      "/v1/reviews/{id}/responses" => post.("Publish a response (admin)", "reviews:publish"),
      "/v1/usage/sessions/{app_id}/{session_id}" => get.("Product analytics: one session", "usage:read"),
      "/v1/usage/errors/{app_id}/{id}" => get.("Product analytics: one error group", "usage:read")
    })
  end

  # Endpoints without any credential (`security: []`).
  defp public_paths do
    %{
      "/v1/meta" => %{
        "get" => %{
          operationId: "meta_get",
          summary: "Version, API level and capabilities of this server (no credential)",
          description:
            "Public, cacheable for 5 minutes. Apps compare `apiLevel` and `capabilities` before signing in. " <>
              "Contains nothing about workspaces, users or their settings.",
          tags: ["meta"],
          security: [],
          "x-metriowl-permissions": [],
          responses: %{
            "200" => %{
              description: "OK",
              content: %{
                "application/json" => %{
                  schema: %{
                    type: "object",
                    properties: %{
                      data: %{
                        type: "object",
                        properties: %{
                          service: %{type: "string", const: "metriowl"},
                          version: %{type: "string"},
                          apiLevel: %{type: "integer", minimum: 1},
                          capabilities: %{type: "array", items: %{type: "string"}},
                          demo: %{type: "boolean"},
                          push: %{type: "object", properties: %{relay: %{type: ["string", "null"]}}},
                          supportImages: %{
                            type: "object",
                            description: "Only with the capability support-reply-images",
                            properties: %{
                              formats: %{type: "array", items: %{type: "string"}},
                              maxBytes: %{type: "integer", minimum: 1},
                              maxImagesPerReply: %{type: "integer", minimum: 1}
                            }
                          }
                        }
                      }
                    }
                  }
                }
              }
            },
            "429" => %{description: "Rate limited"}
          }
        }
      }
    }
  end

  defp get(map, key) when is_map(map), do: Map.get(map, key, Map.get(map, to_string(key)))
end
