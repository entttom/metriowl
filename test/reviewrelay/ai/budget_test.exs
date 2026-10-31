defmodule ReviewRelay.AI.BudgetTest do
  # The TS app had no budget tests; these cases are written from the logic of src/lib/ai-budget.ts and ai-usage.ts.
  use ReviewRelay.DataCase, async: false

  import ReviewRelay.Fixtures.AI

  alias ReviewRelay.AI.{AIUsage, Budget, Usage}
  alias ReviewRelay.{Tenancy, UserError}

  setup do
    tenant = TestTenants.a()
    %{tenant: tenant, opts: Tenancy.system_opts(tenant.id)}
  end

  defp usage!(tenant, attrs) do
    create!(
      tenant,
      AIUsage,
      Map.merge(%{operation: "draft", model: "gpt-5.6-luna", input_tokens: 1, output_tokens: 1, total_tokens: 2}, attrs)
    )
  end

  defp reservations(opts) do
    AIUsage |> Ash.Query.do_filter(Budget.reservation_expr()) |> Ash.read!(opts)
  end

  test "without a limit nothing is reserved and the status is disabled", %{tenant: tenant} do
    assert {:ok, nil} =
             Budget.reserve(tenant.id, %{model: "unknown", operation: "draft", input_text: "x", max_output_tokens: 10})

    status = Budget.status(tenant.id)
    refute status.enabled
    assert status.monthly_limit_usd == nil
    assert status.warning_percent == 80
    assert status.remaining_usd == nil
    refute status.warning
    refute status.exceeded
  end

  test "limit validation: $0.01 to $1,000,000, nil removes the limit", %{tenant: tenant, opts: opts} do
    assert {:error, %UserError{de: "Das monatliche Kostenlimit muss zwischen $0,01 und $1.000.000 liegen."}} =
             Budget.set_monthly_budget(0.001, 80, opts)

    assert {:error, %UserError{}} = Budget.set_monthly_budget(1_000_001, 80, opts)
    assert :ok = Budget.set_monthly_budget(25, 150, opts)
    assert %{limit: 25.0, warning_percent: 100} = Budget.config(tenant.id)
    assert :ok = Budget.set_monthly_budget(25, 0.4, opts)
    assert %{warning_percent: 1} = Budget.config(tenant.id)
    assert :ok = Budget.set_monthly_budget(nil, 80, opts)
    assert %{limit: nil} = Budget.config(tenant.id)
  end

  test "estimate is UTF-8 bytes plus 512 protocol overhead" do
    assert Budget.estimate_tokens("") == 512
    assert Budget.estimate_tokens(nil) == 512
    assert Budget.estimate_tokens("äb") == 3 + 512
  end

  test "unknown or zero price with an active limit blocks the call", %{tenant: tenant} do
    budget(tenant, 10)

    assert {:error, %UserError{de: de}} =
             Budget.reserve(tenant.id, %{model: "mystery", operation: "draft", input_text: "x", max_output_tokens: 10})

    assert de =~ "Für das Modell mystery ist kein API-Preis hinterlegt"

    price(tenant, "free-model", 0, 0)

    assert {:error, %UserError{}} =
             Budget.reserve(tenant.id, %{
               model: "free-model",
               operation: "draft",
               input_text: "x",
               max_output_tokens: 10
             })
  end

  test "reservation is stored, counted in the status and released", %{tenant: tenant, opts: opts} do
    budget(tenant, 1000)
    price(tenant, "m", 1_000_000, 1_000_000)

    assert {:ok, reservation} =
             Budget.reserve(tenant.id, %{model: "m", operation: "draft", input_text: "abc", max_output_tokens: 2})

    # (3 + 512) input tokens at $1/token + 2 output tokens at $1/token
    assert reservation.estimated_input_tokens == 515
    assert reservation.estimated_output_tokens == 2
    assert_in_delta reservation.estimated_cost_usd, 517 * 1.0, 0.0001
    assert [%{operation: "__budget_reservation__:draft"}] = reservations(opts)

    status = Budget.status(tenant.id)
    assert_in_delta status.reserved_usd, 517.0, 0.001
    assert status.spent_usd == 0.0

    assert :ok = Budget.release(tenant.id, reservation)
    assert reservations(opts) == []
  end

  test "a call that would exceed the limit is rejected; a reached limit blocks everything", %{tenant: tenant} do
    budget(tenant, 1)
    price(tenant, "m", 1, 1)

    assert {:error, %UserError{de: de}} =
             Budget.reserve(tenant.id, %{model: "m", operation: "draft", input_text: "x", max_output_tokens: 2_000_000})

    assert de =~ "würde das monatliche OpenAI-Kostenlimit voraussichtlich überschreiten"
    assert de =~ "Verfügbar: $1.0000"

    usage!(tenant, %{estimated_cost_usd: 1.0})

    assert {:error, %UserError{de: reached}} =
             Budget.reserve(tenant.id, %{model: "m", operation: "draft", input_text: "x", max_output_tokens: 1})

    assert reached =~ "Das monatliche OpenAI-Kostenlimit von $1.00 ist erreicht"
  end

  test "reservations older than 15 minutes expire; usage of earlier months does not count", %{
    tenant: tenant,
    opts: opts
  } do
    budget(tenant, 5)
    old = DateTime.add(DateTime.utc_now(), -16 * 60, :second)
    usage!(tenant, %{operation: "__budget_reservation__:draft", estimated_cost_usd: 4.0, created_at: old})
    last_month = Budget.month_start() |> DateTime.add(-1, :day)
    usage!(tenant, %{estimated_cost_usd: 100.0, created_at: last_month})
    usage!(tenant, %{estimated_cost_usd: 1.0})

    status = Budget.status(tenant.id)
    assert reservations(opts) == []
    assert status.reserved_usd == 0.0
    assert_in_delta status.spent_usd, 1.0, 0.0001
    assert_in_delta status.remaining_usd, 4.0, 0.0001
    assert_in_delta status.percent_used, 20.0, 0.0001
  end

  test "status warns at the warning percent and is exceeded at the limit", %{tenant: tenant} do
    budget(tenant, 10, 50)
    usage!(tenant, %{estimated_cost_usd: 5.0})
    assert %{warning: true, exceeded: false} = Budget.status(tenant.id)
    usage!(tenant, %{estimated_cost_usd: 5.0})
    assert %{warning: true, exceeded: true, remaining_usd: +0.0} = Budget.status(tenant.id)
  end

  test "run_budgeted records real tokens with the stored price and always releases", %{tenant: tenant, opts: opts} do
    budget(tenant, 100)
    price(tenant, "m", 2, 4)
    input = %{operation: "draft", model: "m", input_text: "hello", max_output_tokens: 100, app_id: nil}

    assert {:ok, _} =
             Usage.run_budgeted(tenant.id, input, fn ->
               assert [_] = reservations(opts)
               {:ok, %{usage: %{"input_tokens" => 1_000_000, "output_tokens" => 500_000, "total_tokens" => 1_500_000}}}
             end)

    assert reservations(opts) == []
    assert [row] = AIUsage |> Ash.read!(opts)
    assert row.operation == "draft"
    assert row.input_tokens == 1_000_000
    assert row.total_tokens == 1_500_000
    assert_in_delta row.estimated_cost_usd, 2.0 + 2.0, 0.0001

    assert {:error, :boom} = Usage.run_budgeted(tenant.id, input, fn -> {:error, :boom} end)
    assert reservations(opts) == []

    assert_raise RuntimeError, fn -> Usage.run_budgeted(tenant.id, input, fn -> raise "crash" end) end
    assert reservations(opts) == []
  end

  test "usage falls back to prompt/completion tokens and zero price", %{tenant: tenant} do
    result =
      Usage.record(tenant.id, %{"prompt_tokens" => 10, "completion_tokens" => 5}, %{operation: "x", model: "nope"})

    assert result == %{input_tokens: 10, output_tokens: 5, total_tokens: 15, estimated_cost_usd: 0.0}
  end

  test "concurrent reservations never exceed the limit", %{tenant: tenant} do
    budget(tenant, 1)
    price(tenant, "m", 1, 0)
    parent = self()

    results =
      1..6
      |> Enum.map(fn _ ->
        Task.async(fn ->
          Ecto.Adapters.SQL.Sandbox.allow(ReviewRelay.Repo, parent, self())
          # 400,000 estimated input tokens at $1 per 1M → $0.40 per reservation: only two fit into $1
          Budget.reserve(tenant.id, %{
            model: "m",
            operation: "draft",
            input_text: String.duplicate("a", 400_000 - 512),
            max_output_tokens: 1
          })
        end)
      end)
      |> Enum.map(&Task.await(&1, 30_000))

    assert Enum.count(results, &match?({:ok, %{}}, &1)) == 2
    assert Enum.count(results, &match?({:error, %UserError{}}, &1)) == 4
    assert_in_delta Budget.status(tenant.id).reserved_usd, 0.8, 0.0001
  end

  test "model prices: reserved name and negative prices are rejected; budget row stays internal", %{
    tenant: tenant,
    opts: opts
  } do
    budget(tenant, 10)

    assert {:error, %UserError{en: "The model name is missing or reserved."}} =
             Usage.set_model_price(Budget.config_model(), 1, 1, opts)

    assert {:error, %UserError{en: "The model name is missing or reserved."}} = Usage.set_model_price("  ", 1, 1, opts)

    assert {:error, %UserError{en: "Prices must be greater than or equal to 0."}} =
             Usage.set_model_price("m", -1, 1, opts)

    assert :ok = Usage.set_model_price(" custom ", 1.5, 3, opts)
    assert model_price(tenant, "custom").input_per_million_usd == 1.5
    refute Enum.any?(Usage.prices(opts), &(&1.model == Budget.config_model()))
    # seeded suggestions are present
    assert Enum.any?(Usage.prices(opts), &(&1.model == "gpt-5.6-luna"))
  end
end
