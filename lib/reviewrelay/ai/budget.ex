defmodule ReviewRelay.AI.Budget do
  @moduledoc """
  Monthly OpenAI cost limit with conservative reservations (port of `src/lib/ai-budget.ts`).

  * The limit and the warning threshold live in the `ai_model_prices` row `__reviewrelay_monthly_budget__`
    (`input_per_million_usd` = limit in USD, `output_per_million_usd` = warning percent, default 80).
  * Before every call `reserve/2` estimates the worst-case cost (input tokens = UTF-8 bytes + 512, output tokens =
    `max_output_tokens`) and inserts a reservation row (`ai_usage.operation = "__budget_reservation__:<op>"`) while
    holding a per-tenant `pg_advisory_xact_lock`, so concurrent calls (web + workers) can never overspend.
  * Unknown or zero price with an active limit blocks the call; reservations older than 15 minutes are dropped.
  * Tenants on the server AI access (`ReviewRelay.AI.Access.mode/1 == :server`) run under the limit and prices the
    server administrator set (`ReviewRelay.AI.ServerAccess`); their own limit row is ignored meanwhile. `source`
    (`:server` or `:tenant`) tells the UI and the error messages who owns the limit.
  """

  require Ash.Query
  require Ash.Expr

  alias ReviewRelay.AI.{Access, AIModelPrice, AIUsage, ServerAccess}
  alias ReviewRelay.{Tenancy, UserError}

  @config_model "__reviewrelay_monthly_budget__"
  @reservation_prefix "__budget_reservation__:"
  @reservation_like "\\_\\_budget\\_reservation\\_\\_:%"
  @reservation_ttl_seconds 15 * 60

  def config_model, do: @config_model
  def reservation_prefix, do: @reservation_prefix

  @doc "True for the internal price row that stores the budget configuration."
  def internal_price_row?(model), do: model == @config_model

  @doc "True for reservation rows in `ai_usage`."
  def reservation?(operation) when is_binary(operation), do: String.starts_with?(operation, @reservation_prefix)
  def reservation?(_), do: false

  @doc "Ash expression matching reservation rows of `ai_usage` (escaped LIKE pattern)."
  def reservation_expr, do: Ash.Expr.expr(fragment("? LIKE ?", operation, ^@reservation_like))

  @doc "Ash expression matching real usage rows of `ai_usage` (everything but reservations)."
  def usage_expr, do: Ash.Expr.expr(fragment("? NOT LIKE ?", operation, ^@reservation_like))

  @doc "First instant of the current UTC calendar month."
  def month_start(now \\ DateTime.utc_now()) do
    {:ok, start} = DateTime.new(Date.beginning_of_month(DateTime.to_date(now)), ~T[00:00:00.000000], "Etc/UTC")
    start
  end

  @doc """
  Budget configuration: `%{limit: float | nil, warning_percent: integer, source: :tenant | :server}`. `access` is the
  tenant's access mode when the caller already knows it (`:own | :server | :none`).
  """
  def config(tenant_id, access \\ nil) do
    if source(tenant_id, access) == :server,
      do: tenant_id |> ServerAccess.limit_for() |> Map.put(:source, :server),
      else: tenant_config(tenant_id)
  end

  defp source(tenant_id, nil), do: source(tenant_id, Access.mode(tenant_id))
  defp source(_tenant_id, :server), do: :server
  defp source(_tenant_id, _), do: :tenant

  @doc "The tenant's own limit row (also while it is on the server access)."
  def tenant_config(tenant_id) do
    case Ash.get(AIModelPrice, @config_model, Tenancy.system_opts(tenant_id, not_found_error?: false)) do
      {:ok, %AIModelPrice{input_per_million_usd: limit, output_per_million_usd: warning}} when limit > 0 ->
        %{limit: limit * 1.0, warning_percent: clamp_percent(warning), source: :tenant}

      _ ->
        %{limit: nil, warning_percent: 80, source: :tenant}
    end
  end

  defp clamp_percent(value) do
    value = if is_number(value) and value != 0, do: value, else: 80
    value |> round() |> max(1) |> min(100)
  end

  @doc """
  Sets (or with `nil` removes) the monthly limit. `opts` are Ash options (actor + tenant); the admin policy of
  `AIModelPrice` applies. Returns `:ok` or `{:error, %UserError{}}`.
  """
  def set_monthly_budget(limit_usd, warning_percent, opts) do
    warning = clamp_percent(warning_percent || 80)

    cond do
      is_nil(limit_usd) ->
        AIModelPrice
        |> Ash.Query.filter(model == ^@config_model)
        |> Ash.bulk_destroy(:destroy, %{}, Keyword.merge(opts, strategy: [:stream, :atomic], return_errors?: true))
        |> bulk_result()

      not is_number(limit_usd) or limit_usd < 0.01 or limit_usd > 1_000_000 ->
        {:error,
         UserError.new(
           "Das monatliche Kostenlimit muss zwischen $0,01 und $1.000.000 liegen.",
           "The monthly cost limit must be between $0.01 and $1,000,000."
         )}

      true ->
        upsert_price_row(@config_model, limit_usd * 1.0, warning * 1.0, opts)
    end
  end

  @doc false
  def upsert_price_row(model, input, output, opts) do
    AIModelPrice
    |> Ash.Changeset.for_create(
      :upsert,
      %{model: model, input_per_million_usd: input, output_per_million_usd: output},
      Keyword.take(opts, [:actor, :tenant])
    )
    |> Ash.create(opts)
    |> case do
      {:ok, _} -> :ok
      {:error, error} -> {:error, error}
    end
  end

  defp bulk_result(%Ash.BulkResult{status: :success}), do: :ok
  defp bulk_result(%Ash.BulkResult{errors: [error | _]}), do: {:error, error}
  defp bulk_result(_), do: :ok

  @doc "Conservative token estimate for budget reservations (UTF-8 bytes + 512 protocol overhead)."
  def estimate_tokens(text), do: max(1, byte_size(text || "") + 512)

  @doc """
  Current status: `%{enabled, source, monthly_limit_usd, warning_percent, month_start, spent_usd, reserved_usd,
  projected_usd, remaining_usd, percent_used, warning, exceeded}`.
  """
  def status(tenant_id) do
    opts = Tenancy.system_opts(tenant_id)
    cleanup_expired(opts)
    config = config(tenant_id)
    enabled = config.limit != nil
    start = month_start()
    spent = spent_since(start, opts)
    reserved = active_reservations(opts)
    projected = spent + reserved
    percent = if enabled, do: projected / config.limit * 100, else: nil

    %{
      enabled: enabled,
      source: config.source,
      monthly_limit_usd: config.limit,
      warning_percent: config.warning_percent,
      month_start: start,
      spent_usd: spent,
      reserved_usd: reserved,
      projected_usd: projected,
      remaining_usd: if(enabled, do: max(0.0, config.limit - projected), else: nil),
      percent_used: percent,
      warning: enabled and percent >= config.warning_percent,
      exceeded: enabled and projected >= config.limit
    }
  end

  @doc """
  Reserves the worst-case cost of a call. `input`: `%{model, operation, input_text, max_output_tokens}`.
  Returns `{:ok, nil}` without an active limit, `{:ok, %{id, estimated_input_tokens, estimated_output_tokens,
  estimated_cost_usd}}` or `{:error, %UserError{}}` when the call would exceed the limit.
  """
  def reserve(tenant_id, %{model: model, operation: operation} = input) do
    config = config(tenant_id, input[:source])

    if is_nil(config.limit) do
      {:ok, nil}
    else
      case model_price(tenant_id, model, input[:source]) do
        nil ->
          {:error, missing_price(model, config.source)}

        price ->
          input_tokens = estimate_tokens(input[:input_text])
          output_tokens = max(1, trunc(input[:max_output_tokens] || 1))
          cost = input_tokens / 1_000_000 * price.input + output_tokens / 1_000_000 * price.output

          reservation = %{
            estimated_input_tokens: input_tokens,
            estimated_output_tokens: output_tokens,
            estimated_cost_usd: cost
          }

          locked_reserve(tenant_id, config, operation, model, reservation)
      end
    end
  end

  defp locked_reserve(tenant_id, %{limit: limit, source: source}, operation, model, reservation) do
    opts = Tenancy.system_opts(tenant_id)
    cost = reservation.estimated_cost_usd

    ReviewRelay.KeyLock.with_lock("ai-budget:" <> tenant_id, fn ->
      cleanup_expired(opts)
      spent = spent_since(month_start(), opts)
      reserved = active_reservations(opts)

      cond do
        spent >= limit ->
          {:error, limit_reached(limit, source)}

        spent + reserved + cost > limit ->
          {:error, would_exceed(max(0.0, limit - spent - reserved), cost, source)}

        true ->
          row =
            AIUsage
            |> Ash.Changeset.for_create(:create, %{
              operation: @reservation_prefix <> operation,
              model: model,
              input_tokens: 0,
              output_tokens: 0,
              total_tokens: 0,
              estimated_cost_usd: cost
            })
            |> Ash.create!(opts)

          {:ok, Map.put(reservation, :id, row.id)}
      end
    end)
  end

  defp missing_price(model, :server),
    do:
      UserError.new(
        "Für das Modell #{model} hat der Server-Administrator keinen API-Preis hinterlegt. Das Kostenlimit blockiert den KI-Aufruf, bis ein Preis eingetragen ist. Bitte den Server-Administrator kontaktieren.",
        "The server administrator has not stored an API price for the model #{model}. The cost limit blocks the AI call until a price is entered. Please contact the server administrator."
      )

  defp missing_price(model, _tenant),
    do:
      UserError.new(
        "Für das Modell #{model} ist kein API-Preis hinterlegt. Das Kostenlimit blockiert den KI-Aufruf, damit unbekannte Kosten das Budget nicht umgehen können.",
        "No API price is stored for the model #{model}. The cost limit blocks the AI call so unknown costs cannot bypass the budget."
      )

  defp would_exceed(remaining, cost, :server),
    do:
      UserError.new(
        "Dieser KI-Aufruf würde das vom Server-Administrator festgelegte monatliche KI-Kostenlimit voraussichtlich überschreiten. Verfügbar: $#{fixed(remaining, 4)}, konservativ reserviert: $#{fixed(cost, 4)}.",
        "This AI call would probably exceed the monthly AI cost limit set by the server administrator. Available: $#{fixed(remaining, 4)}, conservatively reserved: $#{fixed(cost, 4)}."
      )

  defp would_exceed(remaining, cost, _tenant),
    do:
      UserError.new(
        "Dieser KI-Aufruf würde das monatliche OpenAI-Kostenlimit voraussichtlich überschreiten. Verfügbar: $#{fixed(remaining, 4)}, konservativ reserviert: $#{fixed(cost, 4)}.",
        "This AI call would probably exceed the monthly OpenAI cost limit. Available: $#{fixed(remaining, 4)}, conservatively reserved: $#{fixed(cost, 4)}."
      )

  @doc false
  def limit_reached(limit, :server),
    do:
      UserError.new(
        "Das vom Server-Administrator festgelegte monatliche KI-Kostenlimit von $#{fixed(limit, 2)} ist erreicht. KI-Aufrufe sind bis zum nächsten UTC-Kalendermonat blockiert. Für eine Erhöhung bitte den Server-Administrator kontaktieren oder einen eigenen Anbieter einrichten.",
        "The monthly AI cost limit of $#{fixed(limit, 2)} set by the server administrator has been reached. AI calls are blocked until the next UTC calendar month. To raise it, contact the server administrator or set up your own provider."
      )

  def limit_reached(limit, _tenant),
    do:
      UserError.new(
        "Das monatliche OpenAI-Kostenlimit von $#{fixed(limit, 2)} ist erreicht. KI-Aufrufe sind bis zum nächsten UTC-Kalendermonat oder bis zur Erhöhung des Limits blockiert.",
        "The monthly OpenAI cost limit of $#{fixed(limit, 2)} has been reached. AI calls are blocked until the next UTC calendar month or until the limit is raised."
      )

  @doc "Releases a reservation (no-op for `nil`)."
  def release(_tenant_id, nil), do: :ok
  def release(_tenant_id, %{id: nil}), do: :ok

  def release(tenant_id, %{id: id}) do
    AIUsage
    |> Ash.Query.filter(id == ^id)
    |> Ash.Query.do_filter(reservation_expr())
    |> Ash.bulk_destroy!(
      :destroy,
      %{},
      Tenancy.system_opts(tenant_id, strategy: [:atomic, :stream], return_errors?: true)
    )

    :ok
  end

  @doc """
  Price per 1M tokens for a model, `nil` when unknown or zero. On the server access the server prices apply.
  `access` as in `config/2`.
  """
  def model_price(tenant_id, model, access \\ nil) do
    if source(tenant_id, access) == :server,
      do: ServerAccess.price(model),
      else: tenant_price(tenant_id, model)
  end

  defp tenant_price(tenant_id, model) do
    case Ash.get(AIModelPrice, model, Tenancy.system_opts(tenant_id, not_found_error?: false)) do
      {:ok, %AIModelPrice{input_per_million_usd: input, output_per_million_usd: output}}
      when input > 0 or output > 0 ->
        %{input: input * 1.0, output: output * 1.0}

      _ ->
        nil
    end
  end

  defp cleanup_expired(opts) do
    cutoff = DateTime.add(DateTime.utc_now(), -@reservation_ttl_seconds, :second)

    AIUsage
    |> Ash.Query.filter(created_at < ^cutoff)
    |> Ash.Query.do_filter(reservation_expr())
    |> Ash.bulk_destroy!(:destroy, %{}, Keyword.merge(opts, strategy: [:atomic, :stream], return_errors?: true))
  end

  @doc "Real cost of the current UTC calendar month (without reservations)."
  def month_spent(tenant_id), do: spent_since(month_start(), Tenancy.system_opts(tenant_id))

  defp spent_since(start, opts) do
    AIUsage
    |> Ash.Query.filter(created_at >= ^start)
    |> Ash.Query.do_filter(usage_expr())
    |> Ash.sum!(:estimated_cost_usd, opts)
    |> to_float()
  end

  defp active_reservations(opts) do
    AIUsage
    |> Ash.Query.do_filter(reservation_expr())
    |> Ash.sum!(:estimated_cost_usd, opts)
    |> to_float()
  end

  defp to_float(nil), do: 0.0
  defp to_float(value) when is_number(value), do: value * 1.0
  defp to_float(%Decimal{} = value), do: Decimal.to_float(value)

  @doc "`Number#toFixed`-like formatting."
  def fixed(value, digits), do: :erlang.float_to_binary(value * 1.0, decimals: digits)
end
