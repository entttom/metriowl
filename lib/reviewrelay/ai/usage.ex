defmodule ReviewRelay.AI.Usage do
  @moduledoc """
  AI usage recording, budgeted execution, model prices and the cost dashboard (port of `src/lib/ai-usage.ts`).
  """

  require Ash.Query

  alias ReviewRelay.AI.{AIModelPrice, AIUsage, Budget}
  alias ReviewRelay.{Tenancy, UserError}

  @doc """
  Records real token usage of a response (`usage.input_tokens`/`prompt_tokens`, `output_tokens`/`completion_tokens`,
  `total_tokens`) priced with the stored model price. `meta`: `operation`, `model`, `user_id`, `app_id`, `review_id`.
  """
  def record(tenant_id, usage, meta) do
    usage = usage || %{}
    input_tokens = token(usage["input_tokens"] || usage["prompt_tokens"])
    output_tokens = token(usage["output_tokens"] || usage["completion_tokens"])
    total_tokens = token(usage["total_tokens"] || input_tokens + output_tokens)
    price = price_for(tenant_id, meta.model)
    cost = input_tokens / 1_000_000 * price.input + output_tokens / 1_000_000 * price.output

    AIUsage
    |> Ash.Changeset.for_create(:create, %{
      user_id: meta[:user_id],
      app_id: meta[:app_id],
      review_id: meta[:review_id],
      operation: meta.operation,
      model: meta.model,
      input_tokens: input_tokens,
      output_tokens: output_tokens,
      total_tokens: total_tokens,
      estimated_cost_usd: cost
    })
    |> Ash.create(Tenancy.system_opts(tenant_id))

    %{input_tokens: input_tokens, output_tokens: output_tokens, total_tokens: total_tokens, estimated_cost_usd: cost}
  end

  defp token(value) when is_integer(value) and value > 0, do: value
  defp token(value) when is_float(value) and value > 0, do: trunc(value)

  defp token(value) when is_binary(value) do
    case Integer.parse(value) do
      {n, _} when n > 0 -> n
      _ -> 0
    end
  end

  defp token(_), do: 0

  defp price_for(tenant_id, model) do
    case Ash.get(AIModelPrice, model, Tenancy.system_opts(tenant_id, not_found_error?: false)) do
      {:ok, %AIModelPrice{} = price} -> %{input: price.input_per_million_usd, output: price.output_per_million_usd}
      _ -> %{input: 0.0, output: 0.0}
    end
  end

  @doc """
  Runs `execute` (returning `{:ok, %{usage: map} = response}` or `{:error, reason}`) under a budget reservation and
  records the real usage. The reservation is always released. `input`: `operation`, `model`, `input_text`,
  `max_output_tokens`, `user_id`, `app_id`, `review_id`.
  """
  def run_budgeted(tenant_id, input, execute) when is_function(execute, 0) do
    case Budget.reserve(tenant_id, input) do
      {:ok, reservation} ->
        try do
          case execute.() do
            {:ok, response} ->
              record(tenant_id, response[:usage], input)
              {:ok, response}

            {:error, _} = error ->
              error
          end
        after
          Budget.release(tenant_id, reservation)
        end

      {:error, _} = error ->
        error
    end
  end

  @doc """
  Saves a model price (`ai_price_save`). `opts` are Ash options of the acting admin.
  Returns `:ok` or `{:error, %UserError{}}`.
  """
  def set_model_price(model, input, output, opts) do
    clean = String.trim(to_string(model || ""))

    cond do
      clean == "" or Budget.internal_price_row?(clean) ->
        {:error, UserError.new("Der Modellname fehlt oder ist reserviert.", "The model name is missing or reserved.")}

      not (is_number(input) and is_number(output) and input >= 0 and output >= 0) ->
        {:error,
         UserError.new("Preise müssen größer oder gleich 0 sein.", "Prices must be greater than or equal to 0.")}

      true ->
        Budget.upsert_price_row(clean, input * 1.0, output * 1.0, opts)
    end
  end

  @doc """
  Saves a price from the settings form (`model`, `inputPrice`, `outputPrice`; empty counts as 0 like `Number("")`)
  as the given admin and writes `ai.model_price_saved`. Returns `{:ok, %Feedback{}}` or `{:error, %UserError{}}`.
  """
  def save_price(%ReviewRelay.Actor{} = actor, params) do
    model = params |> Map.get("model", "") |> to_string() |> String.trim()
    input = params |> Map.get("inputPrice", "") |> parse_price()
    output = params |> Map.get("outputPrice", "") |> parse_price()

    case set_model_price(model, input, output, Tenancy.opts(actor)) do
      :ok ->
        ReviewRelay.Audit.log(actor.tenant_id, "ai.model_price_saved",
          entity_type: "ai_model_price",
          entity_id: model,
          actor: actor,
          detail: Jason.encode!(Jason.OrderedObject.new(input: input, output: output))
        )

        {:ok, ReviewRelay.AI.Feedback.new("AI-Modellpreis gespeichert.", "AI model price saved.")}

      {:error, %UserError{}} = error ->
        error

      {:error, %Ash.Error.Forbidden{}} ->
        {:error,
         UserError.new("Für diese Aktion fehlen die Berechtigungen.", "You do not have permission for this action.")}

      {:error, _} ->
        {:error, UserError.new("Die Datenbankoperation ist fehlgeschlagen.", "The database operation failed.")}
    end
  end

  defp parse_price(value) do
    case String.trim(to_string(value)) do
      "" ->
        0.0

      raw ->
        case Float.parse(raw) do
          {number, ""} -> number
          _ -> nil
        end
    end
  end

  @doc "Stored model prices without the internal budget row (ordered by model)."
  def prices(opts) do
    AIModelPrice
    |> Ash.Query.filter(model != ^Budget.config_model())
    |> Ash.Query.sort(model: :asc)
    |> Ash.read!(opts)
  end

  @doc """
  Cost dashboard for the AI settings page and the team report (admins): `%{month_start, month, all_time,
  by_operation, by_app, by_user, prices}`. `actor` must be a tenant admin (policy of `AIUsage`).
  """
  def cost_dashboard(%ReviewRelay.Actor{} = actor) do
    opts = Tenancy.opts(actor)
    start = Budget.month_start()

    month_rows =
      AIUsage
      |> Ash.Query.filter(created_at >= ^start)
      |> Ash.Query.do_filter(Budget.usage_expr())
      |> Ash.Query.select([
        :operation,
        :app_id,
        :user_id,
        :input_tokens,
        :output_tokens,
        :total_tokens,
        :estimated_cost_usd
      ])
      |> Ash.read!(opts)

    apps = ReviewRelay.Reviews.App |> Ash.Query.select([:id, :name]) |> Ash.read!(opts) |> Map.new(&{&1.id, &1.name})

    users =
      ReviewRelay.Accounts.User
      |> Ash.Query.select([:id, :display_name])
      |> Ash.read!(opts)
      |> Map.new(&{&1.id, &1.display_name})

    %{
      month_start: start,
      month: summarize(month_rows),
      all_time: all_time(opts),
      by_operation: group(month_rows, :operation, fn op -> %{operation: op} end),
      by_app: group(month_rows, :app_id, fn id -> %{app_id: id, app_name: apps[id]} end),
      by_user: group(month_rows, :user_id, fn id -> %{user_id: id, display_name: users[id]} end),
      prices: prices(opts)
    }
  end

  defp all_time(opts) do
    query = AIUsage |> Ash.Query.do_filter(Budget.usage_expr())

    %{
      calls: Ash.count!(query, opts),
      input_tokens: Ash.sum!(query, :input_tokens, opts) || 0,
      output_tokens: Ash.sum!(query, :output_tokens, opts) || 0,
      total_tokens: Ash.sum!(query, :total_tokens, opts) || 0,
      estimated_cost_usd: (Ash.sum!(query, :estimated_cost_usd, opts) || 0.0) * 1.0
    }
  end

  defp summarize(rows) do
    %{
      calls: length(rows),
      input_tokens: rows |> Enum.map(& &1.input_tokens) |> Enum.sum(),
      output_tokens: rows |> Enum.map(& &1.output_tokens) |> Enum.sum(),
      total_tokens: rows |> Enum.map(& &1.total_tokens) |> Enum.sum(),
      estimated_cost_usd: rows |> Enum.map(& &1.estimated_cost_usd) |> Enum.sum() |> Kernel.*(1.0)
    }
  end

  defp group(rows, key, base) do
    rows
    |> Enum.group_by(&Map.fetch!(&1, key))
    |> Enum.map(fn {value, items} ->
      Map.merge(base.(value), %{
        calls: length(items),
        tokens: items |> Enum.map(& &1.total_tokens) |> Enum.sum(),
        cost: items |> Enum.map(& &1.estimated_cost_usd) |> Enum.sum() |> Kernel.*(1.0)
      })
    end)
    |> Enum.sort_by(&{-&1.cost, -&1.tokens})
  end
end
