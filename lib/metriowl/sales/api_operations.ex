defmodule MetriOwl.Sales.APIOperations do
  @moduledoc """
  API operations of the sales area (REST `/api/v1/sales/…`, `/api/v1/home/sales` and MCP), see
  `MetriOwl.Public.Operations`. Dashboards and the personal overview live in `MetriOwl.Sales.DashboardAPIOperations`.

  * Reads (`sales:read`): overview, apps, stores, countries, platforms, products, subscriptions, funnel, sales and
    reviews combined, release impact, charts, insights, reports and the CSV export. They take the filters of the
    `/sales` pages (`MetriOwl.Sales.APISupport.filter_props/0`) and call the same read models as the pages, so access
    to apps and financial visibility are those of the web. **Without an effective `sales:financial` no answer holds an
    amount** (the read models omit money, `APISupport.scrub/2` drops every money key once more).
  * Money only (`sales:read` + `sales:financial`): payouts and the earnings of the personal overview.
  * `sales:write` (editors): acknowledge and resolve insights, AI explanations of insights and reports.
  * `sales:manage` (admins): financial access grants (grant and revoke pass step-up for credentials), alert rules,
    goals, the team currency and the sales data sources (connect, change, check access, re-import, analytics
    requests, disconnect and purge – the last two pass step-up as well). Store credentials are never part of an
    answer; a one-off admin key for analytics requests is `writeOnly`.
  """

  alias MetriOwl.{Audit, UserError}
  alias MetriOwl.Public.Operation

  alias MetriOwl.Sales.{
    Access,
    AISummary,
    Alerts,
    APISupport,
    Charts,
    Combined,
    Export,
    Filters,
    Goals,
    Home,
    Insights,
    Metrics,
    Preferences,
    ReleaseImpact,
    Reports,
    Sources
  }

  @read ["sales:read"]
  @financial ["sales:read", "sales:financial"]
  @write ["sales:read", "sales:write"]
  @manage ["sales:manage"]

  def operations, do: reads() ++ money() ++ writes() ++ management() ++ sources()

  # ------------------------------------------------------------------------------------------------ reads

  defp reads do
    [
      read(
        "sales_overview_get",
        "/v1/sales/overview",
        "Sales overview: KPIs, comparison, series and data availability",
        &__MODULE__.overview/2
      ),
      read(
        "sales_apps_list",
        "/v1/sales/apps",
        "Sales figures per app (KPIs, change, per store, sparkline)",
        &__MODULE__.apps/2,
        paginated?: true
      ),
      Operation.new(
        name: "sales_app_get",
        method: :get,
        path: "/v1/sales/apps/:app_id",
        permissions: @read,
        summary: "Sales overview of one app (KPIs, series, per store)",
        input: APISupport.filter_input(%{app_id: %{type: "string"}}),
        run: &__MODULE__.app/2
      ),
      Operation.new(
        name: "sales_app_releases_list",
        method: :get,
        path: "/v1/sales/apps/:app_id/releases",
        permissions: @read,
        summary: "Impact of the app's recent releases (before/after, reviews, confidence)",
        input: %{
          type: "object",
          properties: %{
            app_id: %{type: "string"},
            window_days: %{type: "integer", enum: [7, 14, 21, 28]},
            count: %{type: "integer", minimum: 1, maximum: 50, description: "Number of releases (default 10)"},
            country: %{type: "string", maxLength: 2},
            platform: %{type: "string", enum: ~w(ios macos tvos visionos android other)}
          },
          required: ["app_id"],
          additionalProperties: false
        },
        run: &__MODULE__.releases/2
      ),
      read("sales_stores_list", "/v1/sales/stores", "Figures per store (App Store, Google Play)", &__MODULE__.stores/2),
      read(
        "sales_countries_list",
        "/v1/sales/countries",
        "Figures per country",
        &__MODULE__.countries/2,
        paginated?: true
      ),
      read("sales_platforms_list", "/v1/sales/platforms", "Figures per platform", &__MODULE__.platforms/2),
      read(
        "sales_products_list",
        "/v1/sales/products",
        "Figures per product (apps, in-app purchases, subscriptions)",
        &__MODULE__.products/2,
        paginated?: true
      ),
      read(
        "sales_subscriptions_get",
        "/v1/sales/subscriptions",
        "Subscription events and states (counts)",
        &__MODULE__.subscriptions/2
      ),
      read(
        "sales_funnel_get",
        "/v1/sales/funnel",
        "Store funnel: impressions, page views, downloads and conversion",
        &__MODULE__.funnel/2
      ),
      read(
        "sales_combined_get",
        "/v1/sales/combined",
        "Sales and reviews in the same period (correlation, not cause)",
        &__MODULE__.combined/2
      ),
      Operation.new(
        name: "sales_chart_get",
        method: :get,
        path: "/v1/sales/chart",
        permissions: @read,
        summary: "Data of a configurable chart block (measure over time, split, comparison, layers)",
        description:
          "Data of a configurable chart block of the sales dashboards and the overview: settings as in a dashboard " <>
            "layout (metric, split, display, granularity, top, compare, releases, rating, ones, values, period). " <>
            "Money measures need financial access, otherwise downloads are shown.",
        input:
          APISupport.filter_input(%{
            settings: chart_settings_schema(),
            currency_shown: %{type: "string", maxLength: 3, description: "Currency shown per currency"},
            hidden: %{type: "array", items: %{type: "string"}, maxItems: 50, description: "Hidden series ids"}
          }),
        run: &__MODULE__.chart/2
      ),
      Operation.new(
        name: "sales_chart_detail_get",
        method: :get,
        path: "/v1/sales/chart/detail",
        permissions: @read,
        summary: "Figures of one period of a chart (by app, country, product, and the reviews)",
        input:
          APISupport.filter_input(%{
            settings: chart_settings_schema(),
            bucket_from: %{type: "string", format: "date"},
            bucket_to: %{type: "string", format: "date"}
          })
          |> Map.put(:required, ["bucket_from", "bucket_to"]),
        run: &__MODULE__.chart_detail/2
      ),
      Operation.new(
        name: "sales_export_get",
        method: :get,
        path: "/v1/sales/export",
        permissions: @read,
        response: :file,
        summary: "CSV export of a sales view (money columns only with financial access)",
        input:
          APISupport.filter_input(%{
            type: %{
              type: "string",
              enum: Enum.map(Export.kinds(), &Atom.to_string/1),
              description: "Export type (default daily); payouts needs sales:financial"
            }
          }),
        run: &__MODULE__.export/2
      ),
      Operation.new(
        name: "sales_insights_list",
        method: :get,
        path: "/v1/sales/insights",
        permissions: @read,
        paginated?: true,
        summary: "Detected sales insights (drops, surges, release effects, sync failures)",
        input: %{
          type: "object",
          properties: %{
            state: %{
              type: "string",
              enum: ~w(open acknowledged resolved all),
              description: "open = open and acknowledged"
            },
            severity: %{type: "string", enum: Insights.severities(), description: "Minimum severity"},
            kind: %{type: "string", enum: Insights.kinds()},
            app_id: %{type: "string"},
            store: %{type: "string", enum: ~w(apple google_play all)},
            min_confidence: %{type: "string", enum: ~w(low medium high)},
            since: %{type: "string", format: "date", description: "Period end on or after"},
            locale: APISupport.locale_prop()
          },
          additionalProperties: false
        },
        run: &__MODULE__.insights/2
      ),
      Operation.new(
        name: "sales_insight_get",
        method: :get,
        path: "/v1/sales/insights/:id",
        permissions: @read,
        summary: "One sales insight with evidence and caveats",
        input: %{type: "object", properties: %{id: %{type: "string"}, locale: APISupport.locale_prop()}},
        run: &__MODULE__.insight/2
      ),
      Operation.new(
        name: "sales_reports_list",
        method: :get,
        path: "/v1/sales/reports",
        permissions: @read,
        paginated?: true,
        summary: "Weekly and monthly sales reports (amounts only in a single report with financial access)",
        input: %{
          type: "object",
          properties: %{
            kind: %{type: "string", enum: ~w(weekly monthly)},
            app_id: %{type: "string"},
            locale: APISupport.locale_prop()
          },
          additionalProperties: false
        },
        run: &__MODULE__.reports/2
      ),
      Operation.new(
        name: "sales_report_get",
        method: :get,
        path: "/v1/sales/reports/:id",
        permissions: @read,
        summary: "One sales report (finance part only with financial access)",
        input: %{type: "object", properties: %{id: %{type: "string"}, locale: APISupport.locale_prop()}},
        run: &__MODULE__.report/2
      )
    ]
  end

  defp read(name, path, summary, run, extra \\ []) do
    Operation.new(
      [
        name: name,
        method: :get,
        path: path,
        permissions: @read,
        summary: summary,
        input: APISupport.filter_input(),
        run: run
      ] ++ extra
    )
  end

  defp chart_settings_schema do
    props =
      Map.new(Charts.settings_spec(), fn {key, {allowed, _default}} ->
        type = if Enum.all?(allowed, &is_integer/1), do: "integer", else: "string"
        {key, %{type: type, enum: allowed}}
      end)

    %{type: "object", properties: props, additionalProperties: false}
  end

  # ------------------------------------------------------------------------------------------------ money

  defp money do
    [
      Operation.new(
        name: "sales_payouts_get",
        method: :get,
        path: "/v1/sales/payouts",
        permissions: @financial,
        summary: "Earnings per fiscal month (App Store) and earnings lines (Google Play)",
        input: APISupport.filter_input(),
        run: &__MODULE__.payouts/2
      ),
      Operation.new(
        name: "sales_home_summary_get",
        method: :get,
        path: "/v1/home/sales",
        permissions: @financial,
        summary: "Earnings tiles, top apps and goal progress of the personal overview",
        input: %{
          type: "object",
          properties: %{amounts: %{type: "string", enum: Filters.amounts()}},
          additionalProperties: false
        },
        run: &__MODULE__.home_summary/2
      )
    ]
  end

  # ------------------------------------------------------------------------------------------------ writes

  defp writes do
    explain_input = %{
      type: "object",
      properties: %{
        id: %{type: "string"},
        locale: APISupport.locale_prop(),
        force: %{type: "boolean", description: "Write a new text instead of returning the stored one"}
      },
      required: ["id"]
    }

    [
      write("sales_insight_acknowledge", "/v1/sales/insights/:id/acknowledge", "Acknowledge a sales insight", fn a, i ->
        set_state(a, i, &Insights.acknowledge/2)
      end),
      write("sales_insight_resolve", "/v1/sales/insights/:id/resolve", "Resolve a sales insight", fn a, i ->
        set_state(a, i, &Insights.resolve/2)
      end),
      write(
        "sales_insight_explain",
        "/v1/sales/insights/:id/explain",
        "AI explanation of a sales insight (evidence-bound, stored)",
        &__MODULE__.explain_insight/2,
        explain_input
      ),
      write(
        "sales_report_explain",
        "/v1/sales/reports/:id/explain",
        "AI explanation of a sales report (never with amounts)",
        &__MODULE__.explain_report/2,
        explain_input
      )
    ]
  end

  defp write(name, path, summary, run, input \\ nil) do
    Operation.new(
      name: name,
      method: :post,
      path: path,
      permissions: @write,
      min_role: "editor",
      read_only?: false,
      summary: summary,
      input: input || %{type: "object", properties: %{id: %{type: "string"}}, required: ["id"]},
      run: run
    )
  end

  # ------------------------------------------------------------------------------------------------ management

  defp management do
    [
      admin_read(
        "sales_financial_access_list",
        "/v1/sales/financial-access",
        "Users with explicit access to financial data",
        &__MODULE__.grants/2
      ),
      admin_write(
        "sales_financial_access_grant",
        :put,
        "/v1/sales/financial-access/:user_id",
        "Give a user access to financial data (step-up confirmed credential)",
        %{user_id: %{type: "string"}},
        ["user_id"],
        &__MODULE__.grant/2
      ),
      admin_write(
        "sales_financial_access_revoke",
        :delete,
        "/v1/sales/financial-access/:user_id",
        "Withdraw a user's access to financial data (step-up confirmed credential)",
        %{user_id: %{type: "string"}},
        ["user_id"],
        &__MODULE__.revoke/2,
        destructive?: true
      ),
      admin_read(
        "sales_alert_rules_list",
        "/v1/sales/alert-rules",
        "Sales alert rules (all apps and per app)",
        &__MODULE__.alert_rules/2
      ),
      admin_write(
        "sales_alert_rule_save",
        :put,
        "/v1/sales/alert-rules",
        "Create or change the alert rule of a kind (all apps or one app)",
        %{
          kind: %{type: "string", enum: Alerts.kinds()},
          app_id: %{type: ["string", "null"], description: "Empty: the rule for all apps"},
          enabled: %{type: "boolean"},
          threshold_pct: %{type: ["number", "string"]},
          min_sample: %{type: "integer", minimum: 0},
          min_history_days: %{type: "integer", minimum: 0},
          cooldown_hours: %{type: "integer", minimum: 0},
          min_severity: %{type: "string", enum: Alerts.severities()}
        },
        ["kind"],
        &__MODULE__.save_alert_rule/2
      ),
      Operation.new(
        name: "sales_goal_progress_get",
        method: :get,
        path: "/v1/sales/goals/progress",
        permissions: @read,
        summary: "Progress towards the monthly earnings goal (team or one app) in the caller's display currency",
        description:
          "Goal, earnings achieved so far, forecast and share of the month (default: the month of the last report " <>
            "day). `progress` is null when no goal is set. Without financial access the answer holds no amount " <>
            "(`amountsWithheld: true`). Changing goals stays sales_goal_set.",
        input: %{
          type: "object",
          properties: %{
            month: %{type: "string", maxLength: 7, description: "YYYY-MM (default: month of the last report day)"},
            app_id: %{type: "string", maxLength: 200, description: "The goal of this app (default: the team goal)"}
          },
          additionalProperties: false
        },
        run: &__MODULE__.goal_progress/2
      ),
      Operation.new(
        name: "sales_goals_get",
        method: :get,
        path: "/v1/sales/goals",
        permissions: ["sales:manage", "sales:financial"],
        min_role: "admin",
        summary: "Monthly earnings goals (team and per app) valid in a month",
        input: %{
          type: "object",
          properties: %{month: %{type: "string", maxLength: 7, description: "YYYY-MM (default: this month)"}},
          additionalProperties: false
        },
        run: &__MODULE__.goals/2
      ),
      admin_write(
        "sales_goal_set",
        :put,
        "/v1/sales/goals",
        "Set the monthly earnings goal of the team or an app from a month on (empty amount removes it)",
        %{
          month: %{type: "string", maxLength: 7, description: "YYYY-MM"},
          app_id: %{type: ["string", "null"], description: "Empty: the team goal"},
          amount: %{type: ["number", "string", "null"], description: "In the team currency; empty removes the goal"}
        },
        ["month"],
        &__MODULE__.set_goal/2
      ),
      admin_read(
        "sales_team_currency_get",
        "/v1/sales/team-currency",
        "Team currency of converted amounts and the available currencies",
        &__MODULE__.team_currency/2
      ),
      admin_write(
        "sales_team_currency_set",
        :put,
        "/v1/sales/team-currency",
        "Set the team currency of converted amounts (empty: default)",
        %{currency: %{type: ["string", "null"], maxLength: 3}},
        [],
        &__MODULE__.set_team_currency/2
      )
    ]
  end

  defp admin_read(name, path, summary, run, input \\ %{type: "object", properties: %{}}) do
    Operation.new(
      name: name,
      method: :get,
      path: path,
      permissions: @manage,
      min_role: "admin",
      summary: summary,
      input: input,
      run: run
    )
  end

  defp admin_write(name, method, path, summary, props, required, run, extra \\ []) do
    Operation.new(
      [
        name: name,
        method: method,
        path: path,
        permissions: @manage,
        min_role: "admin",
        read_only?: false,
        summary: summary,
        input: %{type: "object", properties: props, required: required},
        run: run
      ] ++ extra
    )
  end

  # ------------------------------------------------------------------------------------------------ sources

  defp sources do
    flags = %{
      enabled: %{type: "boolean"},
      sales_enabled: %{type: "boolean"},
      subscriptions_enabled: %{type: "boolean"},
      finance_enabled: %{type: "boolean"},
      analytics_enabled: %{type: "boolean"}
    }

    id = %{id: %{type: "string"}}

    [
      admin_read(
        "sales_sources_list",
        "/v1/sales/sources",
        "Sales data sources with freshness, gaps and last error",
        &__MODULE__.sources_list/2,
        %{type: "object", properties: %{locale: APISupport.locale_prop()}}
      ),
      admin_read(
        "sales_source_get",
        "/v1/sales/sources/:id",
        "One sales data source with freshness, gaps and capabilities",
        &__MODULE__.source_get/2,
        %{type: "object", properties: Map.put(id, :locale, APISupport.locale_prop())}
      ),
      admin_write(
        "sales_source_connect",
        :post,
        "/v1/sales/sources",
        "Connect sales data of a store account (App Store vendor number or Google Play bucket)",
        Map.merge(flags, %{
          store: %{type: "string", enum: Filters.stores()},
          connection_id: %{type: "string", description: "App Store Connect connection"},
          vendor_number: %{type: "string", maxLength: 12},
          google_play_connection_id: %{type: "string"},
          gcs_bucket: %{type: "string", maxLength: 300, description: "pubsite_prod_rev_… or gs:// URI"},
          name: %{type: "string", maxLength: 120},
          history_from: %{type: "string", format: "date"}
        }),
        [],
        &__MODULE__.source_connect/2
      ),
      admin_write(
        "sales_source_update",
        :patch,
        "/v1/sales/sources/:id",
        "Change a sales data source (report types, name, history start, connection)",
        Map.merge(flags, %{
          id: %{type: "string"},
          name: %{type: "string", maxLength: 120},
          history_from: %{type: "string", format: "date"},
          connection_id: %{type: "string"},
          google_play_connection_id: %{type: "string"},
          gcs_bucket: %{type: "string", maxLength: 300}
        }),
        ["id"],
        &__MODULE__.source_update/2
      ),
      admin_write(
        "sales_source_check_access",
        :post,
        "/v1/sales/sources/:id/check-access",
        "Check which report types the store key may read",
        id,
        ["id"],
        &__MODULE__.source_check_access/2
      ),
      admin_write(
        "sales_source_resync",
        :post,
        "/v1/sales/sources/:id/resync",
        "Re-import a range of report days with the next sync pass",
        Map.merge(id, %{from: %{type: "string", format: "date"}, to: %{type: "string", format: "date"}}),
        ["id", "from", "to"],
        &__MODULE__.source_resync/2
      ),
      admin_write(
        "sales_source_request_analytics",
        :post,
        "/v1/sales/sources/:id/analytics-requests",
        "Request App Store analytics reports for the apps of the source (optionally with a one-off admin key)",
        Map.put(id, :admin_key, %{
          type: "object",
          writeOnly: true,
          description: "One-off team API key with the Admin role, used for this call only and never stored",
          properties: %{
            issuer_id: %{type: "string", maxLength: 64},
            key_id: %{type: "string", maxLength: 32},
            private_key: %{type: "string", maxLength: 10_000, writeOnly: true}
          },
          required: ["issuer_id", "key_id", "private_key"]
        }),
        ["id"],
        &__MODULE__.source_request_analytics/2
      ),
      admin_write(
        "sales_source_disconnect",
        :post,
        "/v1/sales/sources/:id/disconnect",
        "Disconnect a sales data source; imported data is kept (step-up confirmed credential)",
        id,
        ["id"],
        &__MODULE__.source_disconnect/2,
        destructive?: true
      ),
      admin_write(
        "sales_source_purge",
        :delete,
        "/v1/sales/sources/:id",
        "Delete a sales data source and all of its imported data (step-up confirmed credential)",
        id,
        ["id"],
        &__MODULE__.source_purge/2,
        destructive?: true
      )
    ]
  end

  # ================================================================================================ runs: reads

  @doc false
  def overview(actor, input) do
    filters = APISupport.filters(actor, input)

    {:ok,
     actor
     |> Metrics.overview(filters)
     |> Map.drop([:filters])
     |> Map.merge(%{
       filters: APISupport.filter_params(filters),
       stores_connected: Metrics.stores(actor),
       financial: APISupport.financial?(actor)
     })
     |> Map.merge(last_day(actor, filters))
     |> APISupport.scrub(actor)}
  end

  # `period=1`: which day it is, and the days up to it for a chart (`series` is only that day).
  defp last_day(actor, %{period: 1} = filters) do
    trend = Metrics.overview(actor, %{Filters.trend_filters(filters) | compare: :none})
    %{day: filters.to, trend: trend.series}
  end

  defp last_day(_actor, _filters), do: %{}

  @doc false
  def apps(actor, input) do
    filters = APISupport.filters(actor, input)
    {:ok, actor |> Metrics.apps_overview(filters) |> APISupport.scrub(actor)}
  end

  @doc false
  def app(actor, %{"app_id" => id} = input) do
    case APISupport.fetch_app(actor, id) do
      nil ->
        {:error, :not_found}

      app ->
        filters = APISupport.filters(actor, input, app_id: app.id)
        by_store = if "google_play" in Metrics.stores(actor), do: Metrics.by_store(actor, filters), else: []

        {:ok,
         %{
           app: %{id: app.id, name: app.name},
           filters: APISupport.filter_params(filters),
           financial: APISupport.financial?(actor),
           overview: actor |> Metrics.overview(filters) |> Map.drop([:filters]),
           by_store: by_store
         }
         |> APISupport.scrub(actor)}
    end
  end

  @doc false
  def releases(actor, %{"app_id" => id} = input) do
    case APISupport.fetch_app(actor, id) do
      nil ->
        {:error, :not_found}

      app ->
        opts =
          [window_days: input["window_days"] || 14, limit: input["count"] || 10] ++
            Enum.reject(
              [country: country(input["country"]), platform: input["platform"]],
              &is_nil(elem(&1, 1))
            )

        {:ok, actor |> ReleaseImpact.compare(app.id, opts) |> APISupport.scrub(actor)}
    end
  end

  defp country(value) when is_binary(value) do
    code = value |> String.trim() |> String.upcase()
    if Regex.match?(~r/\A[A-Z]{2}\z/, code), do: code
  end

  defp country(_), do: nil

  @doc false
  def stores(actor, input), do: filtered(actor, input, &Metrics.by_store/2)
  @doc false
  def countries(actor, input), do: filtered(actor, input, &Metrics.by_country/2)
  @doc false
  def platforms(actor, input), do: filtered(actor, input, &Metrics.by_platform/2)
  @doc false
  def products(actor, input), do: filtered(actor, input, &Metrics.by_product/2)

  @doc false
  def subscriptions(actor, input), do: filtered(actor, input, &(&1 |> Metrics.subscriptions(&2) |> drop_filters()))

  @doc false
  def funnel(actor, input), do: filtered(actor, input, &(&1 |> Metrics.funnel(&2) |> drop_filters()))

  @doc false
  def combined(actor, input), do: filtered(actor, input, &(&1 |> Combined.series(&2) |> drop_filters()))

  defp filtered(actor, input, fun) do
    filters = APISupport.filters(actor, input)
    {:ok, actor |> fun.(filters) |> APISupport.scrub(actor)}
  end

  defp drop_filters(map), do: Map.delete(map, :filters)

  @doc false
  def chart(actor, input) do
    filters = APISupport.filters(actor, input)

    chart =
      Charts.build(actor, filters, input["settings"] || %{},
        target: Preferences.target_currency(actor),
        currency: input["currency_shown"],
        hidden: input["hidden"] || []
      )

    {:ok, APISupport.scrub(chart, actor)}
  end

  @doc false
  def chart_detail(actor, input) do
    with {:ok, from} <- Date.from_iso8601(input["bucket_from"]),
         {:ok, to} <- Date.from_iso8601(input["bucket_to"]) do
      {from, to} = if Date.compare(from, to) == :gt, do: {to, from}, else: {from, to}
      filters = APISupport.filters(actor, input)

      detail =
        Charts.detail(actor, filters, input["settings"] || %{}, %{date: from, period_end: to},
          target: Preferences.target_currency(actor)
        )

      {:ok, APISupport.scrub(detail, actor)}
    else
      _ -> {:error, {:validation, %{"bucket_from" => "must be a date (YYYY-MM-DD)"}}}
    end
  end

  @doc false
  def export(actor, input) do
    kind = Enum.find(Export.kinds(), &(Atom.to_string(&1) == (input["type"] || "daily")))

    if Export.financial_kind?(kind) and not Access.financial?(actor) do
      {:error,
       {:status, 403, "missing_permission",
        UserError.new("Fehlende Berechtigung: sales:financial.", "Missing permission: sales:financial."),
        %{requiredPermissions: @financial, missingPermissions: ["sales:financial"]}}}
    else
      filters = APISupport.filters(actor, input)

      case Export.csv_stream(actor, kind, filters, bom: true) do
        {:ok, stream, filename} ->
          body = stream |> Enum.to_list() |> IO.iodata_to_binary()
          audit_export(actor, kind, filters)
          {:file, "text/csv; charset=utf-8", filename, body}

        {:error, %UserError{} = error} ->
          {:error, error}
      end
    end
  end

  defp audit_export(actor, kind, filters) do
    Audit.log(actor.tenant_id, "sales.exported",
      entity_type: "sales_export",
      entity_id: Atom.to_string(kind),
      actor: actor,
      detail: %{
        kind: Atom.to_string(kind),
        from: Date.to_iso8601(filters.from),
        to: Date.to_iso8601(filters.to),
        apps: filters.app_ids,
        country: filters.country,
        platform: filters.platform,
        store: filters.store,
        currency: filters.currency,
        financial: Access.financial?(actor),
        via: "api"
      }
    )
  end

  # ------------------------------------------------------------------------------------------------ insights, reports

  @doc false
  def insights(actor, input) do
    {offset, limit} = APISupport.paging(input, "sales_insights_list")
    opts = insight_opts(input)

    case input["store"] do
      store when store in ["apple", "google_play", "all"] ->
        # The store of an insight is part of its evidence: filtered after the read (like the page).
        matching = actor |> Insights.list(opts ++ [limit: 200]) |> Enum.filter(&(&1.store == store))
        items = matching |> Enum.drop(offset) |> Enum.take(limit)
        next = APISupport.next_cursor(length(matching) > offset + limit, offset, limit, "sales_insights_list")
        {:page, APISupport.scrub(items, actor), next}

      _ ->
        items = Insights.list(actor, opts ++ [limit: limit, offset: offset])
        more? = Insights.count(actor, opts) > offset + length(items)
        {:page, APISupport.scrub(items, actor), APISupport.next_cursor(more?, offset, limit, "sales_insights_list")}
    end
  end

  defp insight_opts(input) do
    state =
      case input["state"] do
        "acknowledged" -> ["acknowledged"]
        "resolved" -> ["resolved"]
        "all" -> ["open", "acknowledged", "resolved"]
        _ -> ["open", "acknowledged"]
      end

    since =
      case input["since"] && Date.from_iso8601(input["since"]) do
        {:ok, date} -> date
        _ -> nil
      end

    [state: state] ++
      for {key, value} <- [
            severity: input["severity"],
            kind: input["kind"],
            app_id: input["app_id"],
            min_confidence: input["min_confidence"],
            since: since
          ],
          value not in [nil, ""],
          do: {key, value}
  end

  @doc false
  def insight(actor, %{"id" => id}) do
    case Insights.get(actor, id) do
      {:ok, insight} -> {:ok, APISupport.scrub(insight, actor)}
      _ -> {:error, :not_found}
    end
  end

  @doc false
  def reports(actor, input) do
    {offset, limit} = APISupport.paging(input, "sales_reports_list")
    size = min(limit, 99)

    opts =
      [limit: size + 1, offset: offset, locale: APISupport.locale(input)] ++
        for {key, value} <- [kind: input["kind"], app_id: input["app_id"]], value not in [nil, ""], do: {key, value}

    rows = Reports.list(actor, opts)
    items = Enum.take(rows, size)

    {:page, APISupport.scrub(items, actor),
     APISupport.next_cursor(length(rows) > size, offset, size, "sales_reports_list")}
  end

  @doc false
  def report(actor, %{"id" => id} = input) do
    case Reports.get(actor, id, locale: APISupport.locale(input)) do
      {:ok, report} -> {:ok, APISupport.scrub(report, actor)}
      _ -> {:error, :not_found}
    end
  end

  # ================================================================================================ runs: money

  @doc false
  def payouts(actor, input) do
    # Finance data is not split by app (like the page).
    filters = APISupport.filters(actor, Map.delete(input, "apps"))

    case Metrics.payouts(actor, filters) do
      {:ok, payouts} ->
        {:ok, payouts |> Map.put(:filters, APISupport.filter_params(filters)) |> APISupport.scrub(actor)}

      {:error, :forbidden} ->
        {:error, :forbidden}
    end
  end

  @doc false
  def home_summary(actor, input) do
    amounts = if input["amounts"] in Filters.amounts(), do: input["amounts"]
    last = Home.last_day(actor)
    opts = [amounts: amounts, target: Preferences.target_currency(actor), last_day: last]

    {:ok,
     %{
       last_day: last,
       amounts: amounts,
       currency: Preferences.target_currency(actor),
       summary: Home.summary(actor, opts),
       top_apps: Home.top_apps(actor, opts),
       goal: Home.goal_progress(actor, opts)
     }
     |> APISupport.scrub(actor)}
  end

  # ================================================================================================ runs: writes

  defp set_state(actor, %{"id" => id}, fun) do
    case Insights.get(actor, id) do
      {:ok, _} ->
        case fun.(actor, id) do
          {:ok, insight} -> {:ok, APISupport.scrub(insight, actor)}
          {:error, %UserError{} = error} -> {:error, error}
        end

      _ ->
        {:error, :not_found}
    end
  end

  @doc false
  def explain_insight(actor, %{"id" => id} = input) do
    case Insights.get(actor, id) do
      {:ok, _} -> explain(actor, {:insight, id}, input)
      _ -> {:error, :not_found}
    end
  end

  @doc false
  def explain_report(actor, %{"id" => id} = input) do
    case Reports.get(actor, id) do
      {:ok, _} -> explain(actor, {:report, id}, input)
      _ -> {:error, :not_found}
    end
  end

  defp explain(actor, {_type, id} = target, input) do
    case AISummary.explain(actor, target, locale: APISupport.locale(input), force: input["force"] == true) do
      {:ok, text} -> {:ok, %{id: id, ai_summary: text}}
      {:error, %UserError{} = error} -> {:error, error}
    end
  end

  # ================================================================================================ runs: management

  @doc false
  def grants(actor, _input), do: Access.list_grants(actor)

  @doc false
  def grant(actor, %{"user_id" => user_id}) do
    case Access.grant(actor, user_id) do
      {:ok, row} ->
        {:ok, %{user_id: row.user_id, granted: true, granted_by: row.granted_by, granted_at: row.created_at}}

      {:error, %UserError{} = error} ->
        {:error, error}
    end
  end

  @doc false
  def revoke(actor, %{"user_id" => user_id}) do
    case Access.revoke(actor, user_id) do
      :ok -> {:ok, %{user_id: user_id, granted: false}}
      {:error, %UserError{} = error} -> {:error, error}
    end
  end

  @doc false
  def alert_rules(actor, _input), do: {:ok, Alerts.list_rules(actor)}

  @doc false
  def save_alert_rule(actor, input) do
    attrs =
      Map.take(input, ~w(kind app_id enabled threshold_pct min_sample min_history_days cooldown_hours min_severity))

    Alerts.save_rule(actor, attrs)
  end

  @doc false
  def goals(actor, input) do
    month = input["month"] || current_month()

    if valid_month?(month) do
      goals = Goals.for_month(actor, month)

      {:ok,
       %{
         month: month,
         currency: Preferences.team_currency(actor) || Preferences.fallback(),
         total: goals.total,
         apps: Enum.map(goals.apps, fn {app_id, goal} -> Map.put(goal, :app_id, app_id) end)
       }}
    else
      {:error, {:validation, %{"month" => "must be YYYY-MM"}}}
    end
  end

  @doc false
  def goal_progress(actor, input) do
    app_id = if input["app_id"] in [nil, ""], do: nil, else: input["app_id"]

    with :ok <- goal_app(actor, app_id),
         {:ok, last} <- goal_last_day(actor, input["month"]) do
      month = last |> Date.to_iso8601() |> binary_part(0, 7)
      base = %{month: month, last_day: last, app_id: app_id, amounts_withheld: not APISupport.financial?(actor)}

      if base.amounts_withheld do
        {:ok, base}
      else
        currency = Preferences.target_currency(actor)

        progress =
          case Home.goal_progress(actor, last_day: last, currency: currency) do
            %{total: _, apps: _} = found -> found
            _ -> %{total: nil, apps: []}
          end

        entry =
          if app_id,
            do: Enum.find(progress.apps, &(&1.app_id == app_id)),
            else: progress.total

        result =
          Map.merge(base, %{
            currency: currency,
            progress: entry && Map.take(entry, [:goal, :achieved, :forecast, :share]),
            apps: if(app_id, do: [], else: progress.apps)
          })

        {:ok, APISupport.scrub(result, actor)}
      end
    end
  end

  defp goal_app(_actor, nil), do: :ok

  defp goal_app(actor, app_id) do
    if APISupport.fetch_app(actor, app_id), do: :ok, else: {:error, :not_found}
  end

  # The last report day counts for the current month, the last day of the month for an earlier one.
  defp goal_last_day(actor, month) do
    last = Home.last_day(actor)
    current = last |> Date.to_iso8601() |> binary_part(0, 7)

    cond do
      month in [nil, "", current] -> {:ok, last}
      not valid_month?(month) -> {:error, {:validation, %{"month" => "must be YYYY-MM"}}}
      month > current -> {:error, {:validation, %{"month" => "must not be after the month of the last report day"}}}
      true -> {:ok, Date.from_iso8601!(month <> "-01") |> Date.end_of_month()}
    end
  end

  @doc false
  def set_goal(actor, input) do
    app_id = if input["app_id"] in [nil, ""], do: nil, else: input["app_id"]
    amount = if is_number(input["amount"]), do: to_string(input["amount"]), else: input["amount"]

    case Goals.set(actor, app_id, input["month"], amount) do
      {:ok, value} ->
        result = %{month: input["month"], app_id: app_id, saved: true}
        {:ok, if(APISupport.financial?(actor), do: Map.put(result, :amount, value), else: result)}

      {:error, %UserError{} = error} ->
        {:error, error}
    end
  end

  defp current_month, do: Filters.pacific_today() |> Date.to_iso8601() |> binary_part(0, 7)
  defp valid_month?(month), do: is_binary(month) and Regex.match?(~r/\A\d{4}-(0[1-9]|1[0-2])\z/, month)

  @doc false
  def team_currency(actor, _input) do
    team = Preferences.team_currency(actor)
    {:ok, %{currency: team, effective: team || Preferences.fallback(), available: Preferences.currencies()}}
  end

  @doc false
  def set_team_currency(actor, input) do
    case Preferences.set_team_currency(actor, input["currency"]) do
      {:ok, code} -> {:ok, %{currency: code, effective: code || Preferences.fallback()}}
      {:error, %UserError{} = error} -> {:error, error}
    end
  end

  # ================================================================================================ runs: sources

  @doc false
  def sources_list(actor, input) do
    locale = APISupport.locale(input)
    {:ok, actor |> Sources.status() |> Enum.map(&status_entry(&1, locale))}
  end

  @doc false
  def source_get(actor, %{"id" => id} = input) do
    case Enum.find(Sources.status(actor), &(&1.source.id == id)) do
      nil -> {:error, :not_found}
      entry -> {:ok, status_entry(entry, APISupport.locale(input))}
    end
  end

  defp status_entry(entry, locale) do
    source = entry.source

    entry
    |> Map.put(:error_message, source.last_error_code && Sources.error_message(source.last_error_code, locale))
  end

  @doc false
  def source_connect(actor, input) do
    attrs =
      input
      |> Map.take(~w(store connection_id vendor_number google_play_connection_id gcs_bucket name enabled sales_enabled
           subscriptions_enabled finance_enabled analytics_enabled history_from))
      |> dates(["history_from"])

    case Sources.connect(actor, atomize(attrs)) do
      {:ok, source} -> {:created, source}
      {:error, %UserError{} = error} -> {:error, error}
    end
  end

  @doc false
  def source_update(actor, %{"id" => id} = input) do
    with {:ok, _} <- existing_source(actor, id) do
      attrs =
        input
        |> Map.take(~w(name history_from connection_id google_play_connection_id gcs_bucket enabled sales_enabled
             subscriptions_enabled finance_enabled analytics_enabled))
        |> dates(["history_from"])

      Sources.update(actor, id, atomize(attrs))
    end
  end

  @doc false
  def source_check_access(actor, %{"id" => id}) do
    with {:ok, _} <- existing_source(actor, id) do
      case Sources.check_access(actor, id) do
        {:ok, caps} -> {:ok, %{id: id, capabilities: caps}}
        {:error, %UserError{} = error} -> {:error, error}
      end
    end
  end

  @doc false
  def source_resync(actor, %{"id" => id} = input) do
    with {:ok, _} <- existing_source(actor, id),
         {:ok, from} <- date(input["from"], "from"),
         {:ok, to} <- date(input["to"], "to") do
      case Sources.request_resync(actor, id, from, to) do
        :ok -> {:accepted, %{id: id, status: "queued"}}
        {:error, %UserError{} = error} -> {:error, error}
      end
    end
  end

  @doc false
  def source_request_analytics(actor, %{"id" => id} = input) do
    with {:ok, _} <- existing_source(actor, id) do
      opts =
        case input["admin_key"] do
          %{} = key -> [admin_key: Map.take(key, ["issuer_id", "key_id", "private_key"])]
          _ -> []
        end

      case Sources.request_analytics(actor, id, opts) do
        {:ok, tally} -> {:ok, Map.put(tally, :id, id)}
        {:error, %UserError{} = error} -> {:error, error}
      end
    end
  end

  @doc false
  def source_disconnect(actor, %{"id" => id}) do
    with {:ok, _} <- existing_source(actor, id) do
      case Sources.disconnect(actor, id) do
        :ok -> {:ok, %{id: id, status: "disconnected"}}
        {:error, %UserError{} = error} -> {:error, error}
      end
    end
  end

  @doc false
  def source_purge(actor, %{"id" => id}) do
    with {:ok, _} <- existing_source(actor, id) do
      case Sources.purge(actor, id) do
        :ok -> {:ok, %{id: id, deleted: true}}
        {:error, %UserError{} = error} -> {:error, error}
      end
    end
  end

  defp existing_source(actor, id) do
    case Sources.get(actor, id) do
      {:ok, source} -> {:ok, source}
      _ -> {:error, :not_found}
    end
  end

  defp date(value, field) do
    case is_binary(value) && Date.from_iso8601(value) do
      {:ok, date} -> {:ok, date}
      _ -> {:error, {:validation, %{field => "must be a date (YYYY-MM-DD)"}}}
    end
  end

  defp dates(attrs, keys) do
    Enum.reduce(keys, attrs, fn key, acc ->
      case Map.get(acc, key) do
        value when is_binary(value) and value != "" ->
          case Date.from_iso8601(value) do
            {:ok, date} -> Map.put(acc, key, date)
            _ -> acc
          end

        _ ->
          Map.delete(acc, key)
      end
    end)
  end

  @source_keys ~w(store connection_id vendor_number google_play_connection_id gcs_bucket name enabled sales_enabled
    subscriptions_enabled finance_enabled analytics_enabled history_from)a

  defp atomize(attrs) do
    Map.new(attrs, fn {key, value} -> {Enum.find(@source_keys, &(Atom.to_string(&1) == key)), value} end)
    |> Map.delete(nil)
  end
end
