defmodule MetriOwl.AI.APIOperations do
  @moduledoc """
  API operations of the AI area (REST `/api/v1/ai/…` and MCP, see `MetriOwl.Public.Operations`), all with
  `ai:manage`: provider, key, model and system prompt, cost limit, budget status and costs, privacy filter, model
  prices, brand rules and learned style suggestions, plus the provider presets and model suggestions of the form.

  They call the same functions as the AI settings page (`MetriOwl.AI.Settings`, `Privacy`, `Usage`, `BrandRules`,
  `StyleLearning`). What the server administrator decides stays locked: while the workspace runs on the server's AI
  access its cost limit is the server's, and the server access can only be chosen when the server allows it; both
  answer 403 `forbidden`. A new API key needs the step-up of the web, which a confirmed credential with `ai:manage`
  stands in for (`MetriOwl.Auth.StepUp.verify/3`). The key is write-only (`keyConfigured` instead).
  """

  alias MetriOwl.{Actor, Tenancy, UserError}

  alias MetriOwl.AI.{
    Access,
    BrandRule,
    BrandRules,
    Budget,
    Feedback,
    Models,
    OpenAI,
    OpenaiSetting,
    Privacy,
    Providers,
    ResponseStyleSuggestion,
    ServerAccess,
    StyleLearning,
    Usage
  }

  alias MetriOwl.Public.Operation

  @perm ["ai:manage"]

  def operations do
    settings_operations() ++ privacy_operations() ++ brand_operations() ++ style_operations()
  end

  # ------------------------------------------------------------------------------------------------ provider

  defp settings_operations do
    [
      op(
        name: "ai_settings_get",
        method: :get,
        path: "/v1/ai/settings",
        summary: "Read the AI access: mode, provider, model, system prompt, cost limit (the key only as configured)",
        run: &__MODULE__.get_settings/2
      ),
      op(
        name: "ai_settings_update",
        method: :patch,
        path: "/v1/ai/settings",
        read_only?: false,
        summary: "Change the AI access: own provider and key, model, system prompt and cost limit, or server access",
        description:
          "Change the AI settings; fields left out keep their value. accessMode own uses the workspace's provider " <>
            "and key (apiKey is required for the first setup and when provider or URL change), accessMode server " <>
            "the server's AI access when the server allows it (403 forbidden otherwise). On the server access the " <>
            "cost limit is set by the server administrator: changing it answers 403 forbidden. " <>
            "monthlyBudgetUsd null disables the own cost limit.",
        input: %{
          type: "object",
          properties: %{
            accessMode: %{type: "string", enum: ["own", "server"]},
            provider: %{type: "string", enum: Providers.ids()},
            baseUrl: %{type: ["string", "null"], maxLength: 500},
            apiStyle: %{type: "string", enum: Providers.api_styles()},
            apiKey: %{type: "string", writeOnly: true, maxLength: 1000},
            model: %{type: "string", maxLength: 120},
            fastModel: %{type: ["string", "null"], maxLength: 120},
            systemPrompt: %{type: "string", maxLength: 20_000},
            monthlyBudgetUsd: %{type: ["number", "null"], minimum: 0.01, maximum: 1_000_000},
            budgetWarningPercent: %{type: "integer", minimum: 1, maximum: 100}
          },
          additionalProperties: false
        },
        run: &__MODULE__.update_settings/2
      ),
      op(
        name: "ai_budget_get",
        method: :get,
        path: "/v1/ai/budget",
        summary: "Status of the monthly AI cost limit: limit, spent, reserved, remaining, who sets it",
        run: &__MODULE__.get_budget/2
      ),
      op(
        name: "ai_costs_get",
        method: :get,
        path: "/v1/ai/costs",
        summary: "AI costs of this month and all time, by operation, app and user",
        run: &__MODULE__.get_costs/2
      ),
      op(
        name: "ai_price_list",
        method: :get,
        path: "/v1/ai/prices",
        paginated?: true,
        summary: "Stored API prices per model (USD per 1M tokens)",
        run: &__MODULE__.list_prices/2
      ),
      op(
        name: "ai_price_save",
        method: :post,
        path: "/v1/ai/prices",
        read_only?: false,
        idempotent?: true,
        summary: "Store the API price of a model (USD per 1M input and output tokens)",
        input: %{
          type: "object",
          properties: %{
            model: %{type: "string", maxLength: 200},
            inputPrice: %{type: "number", minimum: 0},
            outputPrice: %{type: "number", minimum: 0}
          },
          required: ["model"],
          additionalProperties: false
        },
        run: &__MODULE__.save_price/2
      ),
      op(
        name: "ai_provider_list",
        method: :get,
        path: "/v1/ai/providers",
        summary: "Provider presets (base URL and API style) for the AI settings",
        run: &__MODULE__.list_providers/2
      ),
      op(
        name: "ai_model_list",
        method: :get,
        path: "/v1/ai/models",
        summary: "Model suggestions with list prices and the default model",
        run: &__MODULE__.list_models/2
      )
    ]
  end

  @doc false
  def get_settings(%Actor{} = actor, _input), do: {:ok, settings_json(actor)}

  @doc false
  def update_settings(%Actor{tenant_id: tenant_id} = actor, input) do
    settings = stored(actor)
    budget_change? = Map.has_key?(input, "monthlyBudgetUsd") or Map.has_key?(input, "budgetWarningPercent")
    key = input |> Map.get("apiKey") |> to_string() |> String.trim()
    mode = target_mode(input, settings, tenant_id, key)

    cond do
      mode == "server" and not ServerAccess.available?(tenant_id) ->
        {:error, {:forbidden, ServerAccess.not_available()}}

      mode == "server" and budget_change? ->
        {:error, {:forbidden, server_budget_error()}}

      true ->
        with :ok <- key_step_up(actor, key) do
          case MetriOwl.AI.Settings.save_openai(actor, form_params(mode, input, settings, tenant_id, key)) do
            {:ok, _feedback} -> {:ok, settings_json(actor)}
            {:error, error} -> {:error, feedback_error(error)}
          end
        end
    end
  end

  # The mode the request asks for: the given one, else the stored one, else own when a key comes along, else the
  # server access when it is available (as the settings page preselects it).
  defp target_mode(%{"accessMode" => mode}, _settings, _tenant_id, _key) when mode in ["own", "server"], do: mode
  defp target_mode(_input, %OpenaiSetting{access_mode: "server"}, _tenant_id, _key), do: "server"
  defp target_mode(_input, %OpenaiSetting{}, _tenant_id, _key), do: "own"
  defp target_mode(_input, nil, _tenant_id, key) when key != "", do: "own"

  defp target_mode(_input, nil, tenant_id, _key),
    do: if(ServerAccess.available?(tenant_id), do: "server", else: "own")

  defp key_step_up(_actor, ""), do: :ok

  defp key_step_up(actor, _key) do
    case MetriOwl.Auth.StepUp.verify(actor, %{}, nil) do
      :ok -> :ok
      {:error, %UserError{} = error} -> {:error, {:forbidden, error}}
      {:error, _} -> {:error, :forbidden}
    end
  end

  # Form params of `MetriOwl.AI.Settings.save_openai/2`: given fields, the rest from the stored settings.
  defp form_params("server", input, settings, _tenant_id, _key) do
    %{
      "accessMode" => "server",
      "systemPrompt" => value(input, "systemPrompt", settings && settings.system_prompt) || ""
    }
  end

  defp form_params("own", input, settings, tenant_id, key) do
    own = Budget.tenant_config(tenant_id)
    provider = value(input, "provider", settings && settings.provider) || "openai"
    # A new provider starts from its own preset URL and style unless they are given.
    same_provider? = settings != nil and settings.provider == provider
    base_url = value(input, "baseUrl", if(same_provider?, do: settings.base_url)) || ""
    api_style = value(input, "apiStyle", if(same_provider?, do: settings.api_style)) || ""

    budget =
      case Map.fetch(input, "monthlyBudgetUsd") do
        {:ok, nil} -> ""
        {:ok, number} -> to_string(number)
        :error -> if own.limit, do: to_string(own.limit), else: ""
      end

    %{
      "accessMode" => "own",
      "provider" => provider,
      "baseUrl" => base_url,
      "apiStyle" => api_style,
      "apiKey" => key,
      "model" => value(input, "model", settings && settings.model) || Models.default_model(),
      "fastModel" => Map.get(input, "fastModel", settings && settings.fast_model) || "",
      "systemPrompt" => value(input, "systemPrompt", settings && settings.system_prompt) || "",
      "monthlyBudgetUsd" => budget,
      "budgetWarningPercent" => to_string(value(input, "budgetWarningPercent", own.warning_percent))
    }
  end

  defp server_budget_error,
    do:
      UserError.new(
        "Das Kostenlimit des KI-Zugangs des Servers legt der Server-Admin fest.",
        "The cost limit of the server's AI access is set by the server administrator."
      )

  defp stored(actor) do
    case Ash.get(OpenaiSetting, 1, Tenancy.opts(actor, not_found_error?: false)) do
      {:ok, %OpenaiSetting{} = settings} -> settings
      _ -> nil
    end
  end

  defp settings_json(%Actor{tenant_id: tenant_id} = actor) do
    settings = stored(actor)
    mode = Access.mode_for(settings, tenant_id)
    server_available = ServerAccess.available?(tenant_id)
    server = if server_available, do: ServerAccess.settings()
    provider = (settings && settings.provider) || "openai"
    preset = Providers.preset(provider)

    %{
      mode: mode,
      access_mode: settings && settings.access_mode,
      server_access_available: server_available,
      server_access:
        server &&
          %{
            provider: server.provider,
            provider_label: Providers.preset(server.provider).label,
            model: server.model,
            fast_model: server.fast_model
          },
      provider: provider,
      provider_label: preset.label,
      base_url: (settings && settings.base_url) || preset.base_url,
      api_style: (settings && settings.api_style) || preset.api_style,
      key_configured: settings != nil and settings.api_key_encrypted not in [nil, ""],
      model: (settings && settings.model) || Models.default_model(),
      fast_model: settings && settings.fast_model,
      system_prompt: (settings && settings.system_prompt) || OpenAI.default_system_prompt(),
      default_system_prompt: OpenAI.default_system_prompt(),
      own_budget: Map.take(Budget.tenant_config(tenant_id), [:limit, :warning_percent]),
      budget: Budget.status(tenant_id),
      demo_mode: MetriOwl.DemoMode.enabled?()
    }
  end

  @doc false
  def get_budget(%Actor{tenant_id: tenant_id}, _input), do: {:ok, Budget.status(tenant_id)}

  @doc false
  def get_costs(%Actor{} = actor, _input) do
    cost = Usage.cost_dashboard(actor)
    {:ok, %{cost | prices: Enum.map(cost.prices, &price_json/1)}}
  end

  @doc false
  def list_prices(%Actor{} = actor, _input),
    do: {:ok, actor |> Tenancy.opts() |> Usage.prices() |> Enum.map(&price_json/1)}

  @doc false
  def save_price(%Actor{} = actor, input) do
    params = %{
      "model" => input["model"],
      "inputPrice" => to_string(input["inputPrice"] || 0),
      "outputPrice" => to_string(input["outputPrice"] || 0)
    }

    case Usage.save_price(actor, params) do
      {:ok, _feedback} ->
        model = String.trim(input["model"])

        {:ok,
         %{
           model: model,
           input_per_million_usd: input["inputPrice"] || 0,
           output_per_million_usd: input["outputPrice"] || 0
         }}

      {:error, error} ->
        {:error, feedback_error(error)}
    end
  end

  defp price_json(price) do
    %{
      model: price.model,
      input_per_million_usd: price.input_per_million_usd,
      output_per_million_usd: price.output_per_million_usd,
      updated_at: Map.get(price, :updated_at)
    }
  end

  @doc false
  def list_providers(_actor, _input), do: {:ok, Providers.presets()}

  @doc false
  def list_models(_actor, _input),
    do: {:ok, %{default_model: Models.default_model(), price_date: Models.price_date(), models: Models.suggestions()}}

  # ------------------------------------------------------------------------------------------------ privacy

  defp privacy_operations do
    [
      op(
        name: "ai_privacy_get",
        method: :get,
        path: "/v1/ai/privacy",
        summary: "Read the AI privacy filter (masking of personal data before texts go to the AI)",
        run: &__MODULE__.get_privacy/2
      ),
      op(
        name: "ai_privacy_update",
        method: :patch,
        path: "/v1/ai/privacy",
        read_only?: false,
        summary: "Change the AI privacy filter; fields left out keep their value",
        input: %{
          type: "object",
          properties: %{
            enabled: %{type: "boolean"},
            redactEmail: %{type: "boolean"},
            redactPhone: %{type: "boolean"},
            redactOrderIds: %{type: "boolean"},
            redactAccountIds: %{type: "boolean"},
            customPatterns: %{
              type: ["string", "null"],
              maxLength: 20_000,
              description: "Regular expressions, one per line (at most 30 are used)"
            }
          },
          additionalProperties: false
        },
        run: &__MODULE__.update_privacy/2
      )
    ]
  end

  @doc false
  def get_privacy(%Actor{tenant_id: tenant_id}, _input), do: {:ok, privacy_json(Privacy.settings(tenant_id))}

  @doc false
  def update_privacy(%Actor{tenant_id: tenant_id} = actor, input) do
    current = privacy_json(Privacy.settings(tenant_id))

    params = %{
      "enabled" => flag(value(input, "enabled", current.enabled)),
      "redactEmail" => flag(value(input, "redactEmail", current.redact_email)),
      "redactPhone" => flag(value(input, "redactPhone", current.redact_phone)),
      "redactOrderIds" => flag(value(input, "redactOrderIds", current.redact_order_ids)),
      "redactAccountIds" => flag(value(input, "redactAccountIds", current.redact_account_ids)),
      "customPatterns" => Map.get(input, "customPatterns", current.custom_patterns) || ""
    }

    case Privacy.save(actor, params) do
      :ok -> {:ok, privacy_json(Privacy.settings(tenant_id))}
      {:error, %Ash.Error.Forbidden{}} -> {:error, :forbidden}
      {:error, error} -> {:error, error}
    end
  end

  # Without a stored row the filter is off (the page shows every box unchecked).
  defp privacy_json(nil),
    do: %{
      configured: false,
      enabled: false,
      redact_email: false,
      redact_phone: false,
      redact_order_ids: false,
      redact_account_ids: false,
      custom_patterns: nil
    }

  defp privacy_json(settings) do
    %{
      configured: true,
      enabled: settings.enabled == true,
      redact_email: settings.redact_email == true,
      redact_phone: settings.redact_phone == true,
      redact_order_ids: settings.redact_order_ids == true,
      redact_account_ids: settings.redact_account_ids == true,
      custom_patterns: settings.custom_patterns
    }
  end

  # ------------------------------------------------------------------------------------------------ brand rules

  @rule_properties %{
    kind: %{type: "string", enum: BrandRules.kinds()},
    sourceText: %{type: ["string", "null"], maxLength: 2000},
    replacementText: %{type: ["string", "null"], maxLength: 2000},
    instruction: %{type: ["string", "null"], maxLength: 4000},
    enabled: %{type: "boolean"}
  }

  defp brand_operations do
    [
      op(
        name: "ai_brand_rule_list",
        method: :get,
        path: "/v1/ai/brand-rules",
        paginated?: true,
        summary: "List brand voice and terminology rules, optionally of one app",
        input: %{type: "object", properties: %{appId: %{type: "string"}}},
        run: &__MODULE__.list_brand_rules/2
      ),
      op(
        name: "ai_brand_rule_create",
        method: :post,
        path: "/v1/ai/brand-rules",
        read_only?: false,
        summary: "Create a brand voice or terminology rule for an app",
        input: %{
          type: "object",
          properties: Map.put(@rule_properties, :appId, %{type: "string"}),
          required: ["appId", "kind"],
          additionalProperties: false
        },
        run: &__MODULE__.create_brand_rule/2
      ),
      op(
        name: "ai_brand_rule_update",
        method: :patch,
        path: "/v1/ai/brand-rules/:id",
        read_only?: false,
        summary: "Change a brand rule; fields left out keep their value",
        input: %{
          type: "object",
          properties: Map.put(@rule_properties, :id, %{type: "string"}),
          required: ["id"],
          additionalProperties: false
        },
        run: &__MODULE__.update_brand_rule/2
      ),
      op(
        name: "ai_brand_rule_delete",
        method: :delete,
        path: "/v1/ai/brand-rules/:id",
        read_only?: false,
        destructive?: true,
        summary: "Delete a brand rule",
        input: %{type: "object", properties: %{id: %{type: "string"}}, required: ["id"]},
        run: &__MODULE__.delete_brand_rule/2
      )
    ]
  end

  @doc false
  def list_brand_rules(%Actor{} = actor, input) do
    rules = BrandRules.list_all(actor)
    rules = if input["appId"], do: Enum.filter(rules, &(&1.app_id == input["appId"])), else: rules
    {:ok, Enum.map(rules, &rule_json/1)}
  end

  @doc false
  def create_brand_rule(%Actor{} = actor, input) do
    params = %{
      "appId" => input["appId"],
      "kind" => input["kind"],
      "sourceText" => input["sourceText"] || "",
      "replacementText" => input["replacementText"] || "",
      "instruction" => input["instruction"] || "",
      "enabled" => flag(value(input, "enabled", true))
    }

    case BrandRules.save(actor, params) do
      {:ok, rule, _feedback} -> {:created, rule_json(rule)}
      {:error, error} -> {:error, feedback_error(error)}
    end
  end

  @doc false
  def update_brand_rule(%Actor{} = actor, %{"id" => id} = input) do
    case find_rule(actor, id) do
      nil ->
        {:error, :not_found}

      %BrandRule{} = rule ->
        params = %{
          "id" => rule.id,
          "appId" => rule.app_id,
          "kind" => value(input, "kind", rule.kind),
          "sourceText" => Map.get(input, "sourceText", rule.source_text) || "",
          "replacementText" => Map.get(input, "replacementText", rule.replacement_text) || "",
          "instruction" => Map.get(input, "instruction", rule.instruction) || "",
          "enabled" => flag(value(input, "enabled", rule.enabled))
        }

        case BrandRules.save(actor, params) do
          {:ok, rule, _feedback} -> {:ok, rule_json(rule)}
          {:error, error} -> {:error, feedback_error(error)}
        end
    end
  end

  @doc false
  def delete_brand_rule(%Actor{} = actor, %{"id" => id}) do
    case find_rule(actor, id) do
      nil ->
        {:error, :not_found}

      %BrandRule{} ->
        case BrandRules.delete(actor, id) do
          {:ok, _feedback} -> {:ok, %{id: id, deleted: true}}
          {:error, error} -> {:error, feedback_error(error)}
        end
    end
  end

  defp find_rule(actor, id), do: Enum.find(BrandRules.list_all(actor), &(&1.id == id))

  defp rule_json(rule) do
    %{
      id: rule.id,
      app_id: rule.app_id,
      kind: rule.kind,
      source_text: rule.source_text,
      replacement_text: rule.replacement_text,
      instruction: rule.instruction,
      enabled: rule.enabled,
      created_at: rule.created_at,
      updated_at: Map.get(rule, :updated_at)
    }
  end

  # ------------------------------------------------------------------------------------------------ style learning

  defp style_operations do
    [
      op(
        name: "ai_style_suggestion_list",
        method: :get,
        path: "/v1/ai/style-suggestions",
        paginated?: true,
        summary: "Learned response style suggestions (pending first), optionally by status or app",
        input: %{
          type: "object",
          properties: %{
            status: %{type: "string", enum: ["pending", "accepted", "rejected"]},
            appId: %{type: "string"}
          }
        },
        run: &__MODULE__.list_style_suggestions/2
      ),
      op(
        name: "ai_style_suggestion_decide",
        method: :post,
        path: "/v1/ai/style-suggestions/:id/decide",
        read_only?: false,
        idempotent?: true,
        summary: "Accept or reject a learned style suggestion",
        input: %{
          type: "object",
          properties: %{id: %{type: "string"}, status: %{type: "string", enum: ["accepted", "rejected"]}},
          required: ["id", "status"],
          additionalProperties: false
        },
        run: &__MODULE__.decide_style_suggestion/2
      )
    ]
  end

  @doc false
  def list_style_suggestions(%Actor{} = actor, input) do
    {:ok,
     actor
     |> StyleLearning.list()
     |> Enum.filter(
       &((is_nil(input["status"]) or &1.status == input["status"]) and
           (is_nil(input["appId"]) or &1.app_id == input["appId"]))
     )
     |> Enum.map(&suggestion_json/1)}
  end

  @doc false
  def decide_style_suggestion(%Actor{} = actor, %{"id" => id, "status" => status}) do
    if Enum.any?(StyleLearning.list(actor), &(&1.id == id)) do
      case StyleLearning.decide(actor, id, status) do
        {:ok, _feedback} ->
          actor |> StyleLearning.list() |> Enum.find(&(&1.id == id)) |> suggestion_json() |> then(&{:ok, &1})

        {:error, error} ->
          {:error, feedback_error(error)}
      end
    else
      {:error, :not_found}
    end
  end

  defp suggestion_json(%ResponseStyleSuggestion{} = s) do
    %{
      id: s.id,
      app_id: s.app_id,
      key: s.key,
      suggestion: s.suggestion,
      evidence_count: s.evidence_count,
      status: s.status,
      examples: decode_list(s.examples_json),
      decided_at: s.decided_at,
      updated_at: Map.get(s, :updated_at)
    }
  end

  # ------------------------------------------------------------------------------------------------ helpers

  defp op(opts), do: Operation.new(Keyword.merge([permissions: @perm, min_role: "admin"], opts))

  defp flag(true), do: "true"
  defp flag(_), do: "false"

  defp value(input, key, default) do
    case Map.get(input, key) do
      nil -> default
      value -> value
    end
  end

  defp decode_list(json) do
    case Jason.decode(json || "[]") do
      {:ok, list} when is_list(list) -> list
      _ -> []
    end
  end

  # `%Feedback{}` errors carry a detail line; the API answers with one text.
  defp feedback_error(%Feedback{message: %UserError{} = message, detail: %UserError{} = detail}),
    do: UserError.new(message.de <> " " <> detail.de, message.en <> " " <> detail.en)

  defp feedback_error(%Feedback{message: %UserError{} = message}), do: message
  defp feedback_error(%UserError{} = error), do: error
  defp feedback_error(%Ash.Error.Forbidden{}), do: :forbidden
  defp feedback_error(other), do: other
end
