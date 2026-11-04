defmodule ReviewRelay.Sales.Security.FinancialLeaksTest do
  @moduledoc """
  QA: money must not reach actors without financial access through shared, stored text (AI summaries of reports),
  nor reach the AI as part of a shared summary.
  """
  use ReviewRelay.DataCase

  alias ReviewRelay.SalesFixtures
  alias ReviewRelay.Sales.{AISummary, Reports}
  alias ReviewRelay.TestTenants

  defmodule FakeAI do
    @moduledoc false
    def configured?(_tenant_id), do: true

    def respond(_tenant_id, _operation, params, _opts) do
      send(self(), {:ai_input, params.input})

      {:ok,
       %{
         text:
           ~s({"summary":"Die Einnahmen lagen bei 7777.00 EUR. Das fällt zeitgleich in den selben Zeitraum; es ist eine Korrelation und keine bewiesene Ursache.","evidence":["finance","kpis"],"caveats":[]}),
         model: "fake-model",
         usage: %{}
       }}
    end
  end

  setup do
    Application.put_env(:reviewrelay, :sales_ai, FakeAI)
    on_exit(fn -> Application.delete_env(:reviewrelay, :sales_ai) end)

    tenant = TestTenants.a()
    app = app_fixture(tenant, %{name: "Pulse"})
    admin = SalesFixtures.actor_for(tenant, "admin")
    viewer = SalesFixtures.actor_for(tenant, "viewer", apps: [app])

    report =
      SalesFixtures.report_fixture(tenant, app, %{
        body_json: ~s({"kpis":{"downloads":10},"previous":null,"delta":null,"reviews":{},"insights":[]}),
        finance_json: ~s({"proceeds":{"EUR":"7777.00"},"revenue":{"EUR":"9000.00"},"refund_proceeds":{}})
      })

    %{tenant: tenant, app: app, admin: admin, viewer: viewer, report: report}
  end

  test "an AI summary written for a financial actor never exposes money to a non-financial reader", %{
    admin: admin,
    viewer: viewer,
    report: report
  } do
    {:ok, _text} = AISummary.explain(admin, {:report, report.id})

    {:ok, seen} = Reports.get(viewer, report.id)
    leaked = is_binary(seen.ai_summary) and seen.ai_summary =~ "7777"
    refute leaked, "non-financial viewer reads money in the stored AI summary"

    [listed] = Reports.list(viewer)
    leaked_in_list = is_binary(listed.ai_summary) and listed.ai_summary =~ "7777"
    refute leaked_in_list, "non-financial viewer reads money in the listed AI summary"
  end

  test "the shared report summary is built from non-financial facts only", %{admin: admin, report: report} do
    {:ok, _} = AISummary.explain(admin, {:report, report.id})
    assert_received {:ai_input, input}
    refute input =~ "7777"
    refute input =~ "9000"
  end
end
