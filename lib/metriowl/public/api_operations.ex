defmodule MetriOwl.Public.APIOperations do
  @moduledoc """
  Operations of the Public area itself: what a credential may do (`/v1/permissions/*`) and the compact overview of the
  home screen and widgets (`/v1/home/summary`, `MetriOwl.Public.HomeSummary`). The matrix can be read with
  `security:manage` but never changed through the API.
  """

  alias MetriOwl.Actor
  alias MetriOwl.Auth.Permissions
  alias MetriOwl.Public.{HomeSummary, Operation}

  def operations do
    [
      Operation.new(
        name: "permissions_catalog_list",
        method: :get,
        path: "/v1/permissions/catalog",
        permissions: [],
        summary: "List all API permissions with minimum role and level",
        input: %{type: "object", properties: %{locale: %{type: "string", enum: ["de", "en"]}}},
        run: &catalog/2
      ),
      Operation.new(
        name: "permissions_me_get",
        method: :get,
        path: "/v1/permissions/me",
        permissions: [],
        summary: "Effective permissions of the calling credential and why the others are missing",
        input: %{type: "object", properties: %{locale: %{type: "string", enum: ["de", "en"]}}},
        run: &me/2
      ),
      Operation.new(
        name: "permissions_matrix_get",
        method: :get,
        path: "/v1/permissions/matrix",
        permissions: ["security:manage"],
        min_role: "admin",
        summary: "Read the workspace's permission matrix (changing it is only possible in the web interface)",
        run: &matrix/2
      ),
      Operation.new(
        name: "home_summary_get",
        method: :get,
        path: "/v1/home/summary",
        permissions: [],
        summary: "Compact overview for the home screen and widgets: reviews, approvals, support, rating and sales",
        description:
          "Compact overview for the home screen and widgets. Every block needs its own permission and is left out " <>
            "without it: reviews and rating reviews:read, approvals reviews:publish (admins), support support:read, " <>
            "sales sales:read (amounts only with financial access, otherwise amountsWithheld). Only apps the " <>
            "credential may see; app_id restricts it to one app. REST answers carry an ETag (If-None-Match gives 304).",
        input: %{
          type: "object",
          properties: %{
            app_id: %{type: "string", minLength: 1, maxLength: 200, description: "Only this app"},
            app_ids: %{
              type: "array",
              items: %{type: "string", minLength: 1, maxLength: 200},
              minItems: 1,
              maxItems: 50,
              description: "Only these apps (comma-separated in a query string); wins over app_id"
            },
            rating_days: %{
              type: "integer",
              enum: HomeSummary.choices().rating_days,
              description: "Days of the rating block (default 30)"
            },
            top_scope: %{
              type: "string",
              enum: HomeSummary.choices().top_scope,
              description: "Reviews in reviews.top: auto (assigned to me if any, default), mine or open"
            },
            top_limit: %{type: "integer", minimum: 1, maximum: 6, description: "Entries in every top list (default 3)"},
            figure_metric: %{
              type: "string",
              enum: HomeSummary.choices().figure_metric,
              description: "Adds the block figure with this sales measure (money measures need financial access)"
            },
            figure_period: %{
              type: "string",
              enum: HomeSummary.choices().figure_period,
              description: "Period of figure, ending on the last delivered report day (default last_day)"
            }
          },
          additionalProperties: false
        },
        etag?: true,
        run: &home_summary/2
      )
    ]
  end

  @doc false
  def home_summary(%Actor{} = actor, input) do
    HomeSummary.build(actor,
      app_id: input["app_id"],
      app_ids: input["app_ids"],
      rating_days: input["rating_days"],
      top_scope: input["top_scope"],
      top_limit: input["top_limit"],
      figure_metric: input["figure_metric"],
      figure_period: input["figure_period"]
    )
  end

  @doc false
  def catalog(_actor, input) do
    locale = input["locale"] || "en"

    {:ok,
     Enum.map(Permissions.catalog(), fn p ->
       %{
         name: p.name,
         area: p.area,
         area_label: Permissions.area_label(p.area, locale),
         level: p.level,
         min_role: p.min_role,
         default_roles: p.defaults,
         label: Permissions.label(p, locale),
         description: Permissions.description(p, locale)
       }
     end)}
  end

  @doc false
  def me(%Actor{} = actor, input) do
    locale = input["locale"] || "en"

    {:ok,
     %{
       role: actor.role,
       effective: actor.scopes,
       confirmed: actor.credential_confirmed?,
       missing:
         actor.denied
         |> Enum.sort()
         |> Enum.map(fn {name, reason} ->
           %{permission: name, reason: reason, detail: Permissions.reason_text(reason, locale)}
         end)
     }}
  end

  @doc false
  def matrix(%Actor{tenant_id: tenant_id}, _input) do
    {:ok,
     Enum.map(Permissions.matrix_rows(tenant_id), fn row ->
       %{
         name: row.name,
         area: row.area,
         level: row.level,
         min_role: row.min_role,
         roles: Map.new(row.roles, fn {role, cell} -> {role, cell} end)
       }
     end)}
  end
end
