defmodule MetriOwl.Sales.DashboardAPIOperations do
  @moduledoc """
  API operations of the sales dashboards and the personal overview (REST `/api/v1/dashboards/…`, `/api/v1/home/…`
  and MCP), see `MetriOwl.Public.Operations`.

  * `dashboards:write`: the credential user's own `/sales` dashboards (`MetriOwl.Sales.Dashboards`: list, create,
    rename, filters, make current, layout, reset, delete), the own overview `/` (`MetriOwl.Sales.HomeViews`: layout,
    reset, money mode, apply a template or preset, pin a chart) and the own currency of converted amounts (changing
    it also needs `sales:financial`, like the picker on the page).
  * `dashboards:manage` (admins): publish and delete team templates of both, and the overview template new members
    start with.

  Dashboards and views always belong to the user of the credential; another user's dashboard is "not found". A
  layout is sent whole (the blocks in display order, see `MetriOwl.Sales.DashboardLayout`) and normalised like on the
  page; at most `DashboardLayout.max_visible/0` blocks may be visible. Chart data: `sales_chart_get`.
  """

  alias MetriOwl.Public.Operation
  alias MetriOwl.Sales.{APISupport, Charts, DashboardLayout, Dashboards, HomeViews, Metrics, Preferences}
  alias MetriOwl.UserError

  @write ["dashboards:write"]
  @manage ["dashboards:write", "dashboards:manage"]
  @money_blocks ~w(earnings goal top_apps)

  def operations, do: sales_dashboards() ++ home() ++ currency()

  # ------------------------------------------------------------------------------------------------ sales dashboards

  defp sales_dashboards do
    id = %{id: %{type: "string"}}

    [
      op(:get, "dashboards_sales_list", "/v1/dashboards/sales", "Own sales dashboards, team templates and presets",
        input: %{type: "object", properties: %{locale: APISupport.locale_prop()}},
        run: &__MODULE__.list/2
      ),
      op(:post, "dashboards_sales_create", "/v1/dashboards/sales", "Create an own sales dashboard",
        input: %{
          type: "object",
          properties: %{
            name: %{type: "string", maxLength: 60},
            from: %{
              type: "string",
              maxLength: 80,
              description: "blank (default), preset:<key>, copy:<dashboard id> or template:<template id>"
            },
            locale: APISupport.locale_prop()
          }
        },
        run: &__MODULE__.create/2
      ),
      op(:get, "dashboards_sales_get", "/v1/dashboards/sales/:id", "One own sales dashboard (layout and filters)",
        input: %{type: "object", properties: id},
        run: &__MODULE__.get/2
      ),
      op(
        :patch,
        "dashboards_sales_update",
        "/v1/dashboards/sales/:id",
        "Rename an own sales dashboard, save its filters or make it the current one",
        input: %{
          type: "object",
          properties:
            Map.merge(id, %{
              name: %{type: "string", maxLength: 60},
              filters: %{type: "object", properties: APISupport.filter_props(), additionalProperties: false},
              current: %{type: "boolean", description: "Open this dashboard next time (on every device)"}
            }),
          required: ["id"]
        },
        run: &__MODULE__.update/2
      ),
      op(
        :put,
        "dashboards_sales_layout_set",
        "/v1/dashboards/sales/:id/layout",
        "Set the whole layout of an own sales dashboard",
        input: %{type: "object", properties: Map.put(id, :layout, layout_schema()), required: ["id", "layout"]},
        run: &__MODULE__.set_layout/2
      ),
      op(
        :post,
        "dashboards_sales_layout_reset",
        "/v1/dashboards/sales/:id/layout/reset",
        "Reset the layout of an own sales dashboard to the default",
        input: %{type: "object", properties: id, required: ["id"]},
        run: &__MODULE__.reset_layout/2
      ),
      op(
        :delete,
        "dashboards_sales_delete",
        "/v1/dashboards/sales/:id",
        "Delete an own sales dashboard (not the last one)",
        input: %{type: "object", properties: id, required: ["id"]},
        destructive?: true,
        run: &__MODULE__.delete/2
      ),
      op(
        :post,
        "dashboards_sales_template_publish",
        "/v1/dashboards/sales/:id/publish",
        "Publish a copy of an own sales dashboard as a team template",
        permissions: @manage,
        min_role: "admin",
        input: %{
          type: "object",
          properties: Map.put(id, :name, %{type: "string", maxLength: 60}),
          required: ["id"]
        },
        destructive?: true,
        run: &__MODULE__.publish/2
      ),
      op(
        :delete,
        "dashboards_sales_template_delete",
        "/v1/dashboards/sales/templates/:id",
        "Delete a team template of the sales dashboards",
        permissions: @manage,
        min_role: "admin",
        input: %{type: "object", properties: id, required: ["id"]},
        destructive?: true,
        run: &__MODULE__.delete_template/2
      )
    ]
  end

  # ------------------------------------------------------------------------------------------------ home

  defp home do
    [
      op(:get, "dashboards_home_get", "/v1/home/layout", "The own overview: layout, money mode, templates, presets",
        input: %{type: "object", properties: %{locale: APISupport.locale_prop()}},
        run: &__MODULE__.home_get/2
      ),
      op(:put, "dashboards_home_layout_set", "/v1/home/layout", "Set the whole layout of the own overview",
        input: %{type: "object", properties: %{layout: layout_schema()}, required: ["layout"]},
        run: &__MODULE__.home_set_layout/2
      ),
      op(:post, "dashboards_home_layout_reset", "/v1/home/layout/reset", "Reset the own overview to the default layout",
        run: &__MODULE__.home_reset/2
      ),
      op(:put, "dashboards_home_amounts_set", "/v1/home/amounts", "Set the money mode of the own overview",
        input: %{
          type: "object",
          properties: %{amounts: %{type: ["string", "null"], description: "empty (per currency), converted or payouts"}}
        },
        run: &__MODULE__.home_amounts/2
      ),
      op(
        :post,
        "dashboards_home_template_apply",
        "/v1/home/layout/apply",
        "Replace the own overview by a team template or a preset",
        input: %{
          type: "object",
          properties: %{
            template_id: %{type: "string"},
            preset: %{type: "string", enum: Enum.map(DashboardLayout.home_presets(), & &1.key)}
          }
        },
        run: &__MODULE__.home_apply/2
      ),
      op(:post, "dashboards_home_chart_pin", "/v1/home/charts", "Pin a chart (block settings) to the own overview",
        input: %{
          type: "object",
          properties: %{settings: chart_settings_schema(), locale: APISupport.locale_prop()},
          required: ["settings"]
        },
        run: &__MODULE__.home_pin/2
      ),
      op(:post, "dashboards_home_template_publish", "/v1/home/templates", "Publish the own overview as a team template",
        permissions: @manage,
        min_role: "admin",
        input: %{type: "object", properties: %{name: %{type: "string", maxLength: 60}}, required: ["name"]},
        destructive?: true,
        run: &__MODULE__.home_publish/2
      ),
      op(:delete, "dashboards_home_template_delete", "/v1/home/templates/:id", "Delete a team template of the overview",
        permissions: @manage,
        min_role: "admin",
        input: %{type: "object", properties: %{id: %{type: "string"}}, required: ["id"]},
        destructive?: true,
        run: &__MODULE__.home_delete_template/2
      ),
      op(
        :put,
        "dashboards_home_template_default_set",
        "/v1/home/templates/default",
        "Set the overview template new members start with (empty: the built-in default)",
        permissions: @manage,
        min_role: "admin",
        input: %{type: "object", properties: %{template_id: %{type: ["string", "null"]}}},
        run: &__MODULE__.home_default/2
      )
    ]
  end

  # ------------------------------------------------------------------------------------------------ currency

  defp currency do
    [
      op(:get, "dashboards_currency_get", "/v1/dashboards/currency", "Own currency of converted amounts",
        run: &__MODULE__.currency_get/2
      ),
      op(
        :put,
        "dashboards_currency_set",
        "/v1/dashboards/currency",
        "Set the own currency of converted amounts (empty: the team currency)",
        permissions: ["dashboards:write", "sales:financial"],
        input: %{type: "object", properties: %{currency: %{type: ["string", "null"], maxLength: 3}}},
        run: &__MODULE__.currency_set/2
      )
    ]
  end

  defp op(method, name, path, summary, opts) do
    Operation.new(
      [
        name: name,
        method: method,
        path: path,
        permissions: Keyword.get(opts, :permissions, @write),
        min_role: Keyword.get(opts, :min_role, "viewer"),
        read_only?: method == :get,
        summary: summary
      ] ++ Keyword.take(opts, [:input, :run, :destructive?])
    )
  end

  defp layout_schema do
    %{
      type: "array",
      maxItems: 60,
      description: "Blocks in display order; fixed blocks that are missing are appended visible",
      items: %{
        type: "object",
        properties: %{
          id: %{type: "string", maxLength: 40, description: "A block id or chart-<1 to 16 letters/digits>"},
          width: %{type: "string", enum: DashboardLayout.widths()},
          collapsed: %{type: "boolean"},
          hidden: %{type: "boolean"},
          settings: %{type: "object"}
        },
        required: ["id"]
      }
    }
  end

  defp chart_settings_schema do
    props =
      Map.new(Charts.settings_spec(), fn {key, {allowed, _default}} ->
        type = if Enum.all?(allowed, &is_integer/1), do: "integer", else: "string"
        {key, %{type: type, enum: allowed}}
      end)

    %{type: "object", properties: props, additionalProperties: false}
  end

  # ================================================================================================ runs: sales

  @doc false
  def list(actor, input) do
    locale = APISupport.locale(input)
    dashboards = Dashboards.ensure(actor, locale)
    current = Dashboards.pick(dashboards, nil)

    {:ok,
     %{
       current_id: current && current.id,
       max_dashboards: Dashboards.max_personal(),
       max_visible_blocks: DashboardLayout.max_visible(),
       dashboards: Enum.map(dashboards, &dashboard(&1, current)),
       templates: Enum.map(Dashboards.templates(actor), &template/1),
       presets:
         Enum.map(DashboardLayout.presets(), fn preset ->
           %{
             id: preset.key,
             name: Dashboards.preset_name(preset.key, locale),
             layout: preset.layout,
             filters: preset.filters
           }
         end)
     }}
  end

  @doc false
  def get(actor, %{"id" => id}) do
    with {:ok, dashboard} <- own(actor, id) do
      {:ok, dashboard(dashboard, Dashboards.pick(Dashboards.list(actor), nil))}
    end
  end

  @doc false
  def create(actor, input) do
    locale = APISupport.locale(input)

    {from, default_name} =
      case input["from"] do
        "preset:" <> key -> {{:preset, key}, Dashboards.preset_name(key, locale)}
        "template:" <> id -> {{:template, id}, nil}
        "copy:" <> id -> {{:copy, id}, nil}
        _ -> {:blank, if(locale == "en", do: "New dashboard", else: "Neues Dashboard")}
      end

    name = if blank?(input["name"]), do: default_name, else: input["name"]

    case Dashboards.create(actor, name, from) do
      {:ok, dashboard} -> {:created, dashboard(dashboard, dashboard)}
      {:error, %UserError{} = error} -> {:error, error}
    end
  end

  @doc false
  def update(actor, %{"id" => id} = input) do
    with {:ok, dashboard} <- own(actor, id),
         {:ok, dashboard} <- maybe(input["name"], dashboard, &Dashboards.rename(actor, &1.id, &2)),
         {:ok, dashboard} <- maybe(input["filters"], dashboard, &save_filters(actor, &1, &2)),
         {:ok, dashboard} <-
           maybe(input["current"] == true || nil, dashboard, fn d, _ -> Dashboards.touch(actor, d) end) do
      {:ok, dashboard(dashboard, Dashboards.pick(Dashboards.list(actor), nil))}
    end
  end

  defp maybe(nil, dashboard, _fun), do: {:ok, dashboard}
  defp maybe(value, dashboard, fun), do: fun.(dashboard, value)

  # Saved like the page saves them: normalised for the actor and written in URL form (a period stays relative).
  defp save_filters(actor, dashboard, filters) do
    query = actor |> APISupport.filters(filters) |> APISupport.filter_params()
    Dashboards.save_filters(actor, dashboard, query)
  end

  @doc false
  def set_layout(actor, %{"id" => id, "layout" => layout}) do
    with {:ok, dashboard} <- own(actor, id),
         {:ok, layout} <- checked(DashboardLayout.normalize(layout), sales_available(actor)),
         {:ok, dashboard} <- Dashboards.save_layout(actor, dashboard, layout) do
      {:ok, dashboard(dashboard, nil)}
    end
  end

  @doc false
  def reset_layout(actor, %{"id" => id}) do
    with {:ok, dashboard} <- own(actor, id),
         {:ok, dashboard} <- Dashboards.save_layout(actor, dashboard, DashboardLayout.default()) do
      {:ok, dashboard(dashboard, nil)}
    end
  end

  @doc false
  def delete(actor, %{"id" => id}) do
    with {:ok, _dashboard} <- own(actor, id),
         :ok <- Dashboards.delete(actor, id) do
      {:ok, %{id: id, deleted: true}}
    end
  end

  @doc false
  def publish(actor, %{"id" => id} = input) do
    with {:ok, dashboard} <- own(actor, id),
         name = if(blank?(input["name"]), do: dashboard.name, else: input["name"]),
         {:ok, template} <- Dashboards.publish_template(actor, id, name) do
      {:created, template(template)}
    end
  end

  @doc false
  def delete_template(actor, %{"id" => id}) do
    if Enum.any?(Dashboards.templates(actor), &(&1.id == id)) do
      with :ok <- Dashboards.delete_template(actor, id), do: {:ok, %{id: id, deleted: true}}
    else
      {:error, :not_found}
    end
  end

  defp own(actor, id) do
    case Enum.find(Dashboards.list(actor), &(&1.id == id)) do
      nil -> {:error, :not_found}
      dashboard -> {:ok, dashboard}
    end
  end

  defp dashboard(dashboard, current) do
    %{
      id: dashboard.id,
      name: dashboard.name,
      position: dashboard.position,
      current: not is_nil(current) and current.id == dashboard.id,
      layout: Dashboards.layout(dashboard),
      filters: Dashboards.filters(dashboard),
      last_used_at: dashboard.last_used_at,
      created_at: dashboard.created_at
    }
  end

  defp template(template) do
    %{
      id: template.id,
      name: template.name,
      layout: Dashboards.layout(template),
      filters: Dashboards.filters(template),
      created_at: template.created_at
    }
  end

  defp sales_available(actor) do
    if "google_play" in Metrics.stores(actor),
      do: DashboardLayout.blocks(),
      else: List.delete(DashboardLayout.blocks(), "stores")
  end

  defp checked(layout, available) do
    if DashboardLayout.visible_count(layout, available) > DashboardLayout.max_visible(),
      do: {:error, HomeViews.limit_error()},
      else: {:ok, layout}
  end

  # ================================================================================================ runs: home

  @doc false
  def home_get(actor, input) do
    with {:ok, view} <- view(actor, input), do: {:ok, home(actor, view, APISupport.locale(input))}
  end

  @doc false
  def home_set_layout(actor, %{"layout" => layout} = input) do
    with {:ok, view} <- view(actor, input),
         {:ok, layout} <- checked(DashboardLayout.normalize(layout, :home), home_available(actor)),
         {:ok, view} <- HomeViews.save_layout(actor, view, layout) do
      {:ok, home(actor, view, APISupport.locale(input))}
    end
  end

  @doc false
  def home_reset(actor, input) do
    with {:ok, view} <- view(actor, input),
         {:ok, view} <- HomeViews.save_layout(actor, view, DashboardLayout.home_preset("all").layout) do
      {:ok, home(actor, view, APISupport.locale(input))}
    end
  end

  @doc false
  def home_amounts(actor, input) do
    amounts = input["amounts"]

    if amounts in [nil, "" | MetriOwl.Sales.Filters.amounts()] do
      with {:ok, view} <- view(actor, input),
           {:ok, view} <- HomeViews.save_amounts(actor, view, amounts) do
        {:ok, home(actor, view, APISupport.locale(input))}
      end
    else
      {:error, {:validation, %{"amounts" => "must be empty, converted or payouts"}}}
    end
  end

  @doc false
  def home_apply(actor, input) do
    source =
      cond do
        not blank?(input["template_id"]) -> {:template, input["template_id"]}
        not blank?(input["preset"]) -> {:preset, input["preset"]}
        true -> nil
      end

    with {:ok, view} <- view(actor, input),
         :ok <- source_exists(actor, source),
         {:ok, view} <- HomeViews.use_template(actor, view, source) do
      {:ok, home(actor, view, APISupport.locale(input))}
    end
  end

  defp source_exists(_actor, nil), do: {:error, {:validation, %{"template_id" => "template_id or preset is required"}}}

  defp source_exists(actor, {:template, id}),
    do: if(Enum.any?(HomeViews.templates(actor), &(&1.id == id)), do: :ok, else: {:error, :not_found})

  defp source_exists(_actor, {:preset, key}),
    do: if(DashboardLayout.home_preset(key), do: :ok, else: {:error, :not_found})

  @doc false
  def home_pin(actor, %{"settings" => settings} = input) do
    locale = APISupport.locale(input)

    with {:ok, view} <- HomeViews.pin_chart(actor, settings, locale) do
      {:ok, home(actor, view, locale)}
    end
  end

  @doc false
  def home_publish(actor, %{"name" => name} = input) do
    with {:ok, view} <- view(actor, input),
         {:ok, template} <- HomeViews.publish_template(actor, view, name) do
      {:created, home_template(template)}
    end
  end

  @doc false
  def home_delete_template(actor, %{"id" => id}) do
    if Enum.any?(HomeViews.templates(actor), &(&1.id == id)) do
      with :ok <- HomeViews.delete_template(actor, id), do: {:ok, %{id: id, deleted: true}}
    else
      {:error, :not_found}
    end
  end

  @doc false
  def home_default(actor, input) do
    id = if blank?(input["template_id"]), do: nil, else: input["template_id"]

    if id && not Enum.any?(HomeViews.templates(actor), &(&1.id == id)) do
      {:error, :not_found}
    else
      with :ok <- HomeViews.set_default(actor, id), do: {:ok, %{default_template_id: id}}
    end
  end

  defp view(actor, input) do
    case HomeViews.ensure(actor, APISupport.locale(input)) do
      nil -> {:error, :forbidden}
      view -> {:ok, view}
    end
  end

  defp home(actor, view, locale) do
    %{
      id: view.id,
      name: view.name,
      layout: HomeViews.layout(view),
      amounts: HomeViews.amounts(view),
      max_visible_blocks: DashboardLayout.max_visible(),
      templates: Enum.map(HomeViews.templates(actor), &home_template/1),
      presets:
        Enum.map(DashboardLayout.home_presets(), fn preset ->
          %{id: preset.key, name: HomeViews.preset_name(preset.key, locale), layout: preset.layout}
        end)
    }
  end

  defp home_template(template) do
    %{
      id: template.id,
      name: template.name,
      default: template.default_template == true,
      layout: HomeViews.layout(template),
      amounts: HomeViews.amounts(template),
      created_at: template.created_at
    }
  end

  # Blocks that can be shown to the actor (money only with financial access, "up next" only for editors; the page
  # also hides backup and health when there is nothing to show, which the count here does not know).
  defp home_available(actor) do
    Enum.reject(DashboardLayout.blocks(:home), fn id ->
      (id in @money_blocks and not APISupport.financial?(actor)) or
        (id == "next" and not MetriOwl.Actor.editor?(actor))
    end)
  end

  # ================================================================================================ runs: currency

  @doc false
  def currency_get(actor, _input) do
    {:ok,
     %{
       currency: Preferences.target_currency(actor),
       personal: Preferences.personal_currency(actor),
       team: Preferences.team_currency(actor),
       available: if(APISupport.financial?(actor), do: Preferences.currencies(), else: [])
     }}
  end

  @doc false
  def currency_set(actor, input) do
    case Preferences.set_personal_currency(actor, input["currency"]) do
      {:ok, code} -> {:ok, %{personal: code, currency: Preferences.target_currency(actor)}}
      {:error, %UserError{} = error} -> {:error, error}
    end
  end

  defp blank?(value), do: not is_binary(value) or String.trim(value) == ""
end
