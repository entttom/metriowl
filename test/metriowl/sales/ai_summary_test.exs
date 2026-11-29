defmodule MetriOwl.Sales.AISummaryTest do
  use MetriOwl.DataCase

  import MetriOwl.SalesIntelFixtures

  alias MetriOwl.Sales.{AISummary, Reports}
  alias MetriOwl.{SalesFixtures, TestTenants, UserError}

  defmodule FakeAI do
    @moduledoc false
    def configured?(_tenant_id), do: Application.get_env(:metriowl, :sales_ai_fake_configured, true)

    def respond(tenant_id, operation, params, opts) do
      send(self(), {:ai_called, tenant_id, operation, params, opts})

      case Application.get_env(:metriowl, :sales_ai_fake_reply) do
        {:error, error} -> {:error, error}
        text -> {:ok, %{text: text, model: "fake-model", usage: %{}}}
      end
    end
  end

  @valid ~s({"summary":"Die Downloads lagen bei 80 gegenüber einem Erwartungswert von 120. Das fällt zeitgleich in den selben Zeitraum; es ist eine Korrelation und keine bewiesene Ursache. Die Konfidenz ist mittel.","evidence":["figures"],"caveats":["Saisonalität"]})

  setup do
    Application.put_env(:metriowl, :sales_ai, FakeAI)
    Application.put_env(:metriowl, :sales_ai_fake_reply, @valid)
    Application.put_env(:metriowl, :sales_ai_fake_configured, true)

    on_exit(fn ->
      Application.delete_env(:metriowl, :sales_ai)
      Application.delete_env(:metriowl, :sales_ai_fake_reply)
      Application.delete_env(:metriowl, :sales_ai_fake_configured)
      Application.put_env(:metriowl, :demo_mode, false)
    end)

    tenant = TestTenants.a()
    app = app_fixture(tenant, %{name: "Pulse"})
    admin = SalesFixtures.actor_for(tenant, "admin")
    viewer = SalesFixtures.actor_for(tenant, "viewer", apps: [app])
    # a non-financial editor (editors and admins request explanations)
    editor = SalesFixtures.actor_for(tenant, "editor", apps: [app])
    insight = SalesFixtures.insight_fixture(tenant, app)
    %{tenant: tenant, app: app, admin: admin, viewer: viewer, editor: editor, insight: insight}
  end

  defp stored(tenant, insight) do
    Ash.get!(MetriOwl.Sales.SalesInsight, insight.id, SalesFixtures.sys(tenant))
  end

  describe "insights" do
    test "an evidence-bound answer is returned, stored with model, audited, and uses the supplied operation",
         %{admin: admin, insight: insight, tenant: tenant} do
      assert {:ok, text} = AISummary.explain(admin, {:insight, insight.id})
      assert text =~ "Korrelation"

      assert_received {:ai_called, _tenant, "sales_insight", params, opts}
      assert params.instructions =~ "ONLY the JSON facts"
      assert params.instructions =~ "correlation, not a proven cause"
      assert opts[:app_id] == insight.app_id

      row = stored(tenant, insight)
      assert row.ai_summary == text
      assert row.ai_model == "fake-model"

      audited =
        Repo.all(from(a in "audit_logs", where: a.event == "sales.ai_summary_created", select: a.entity_id),
          prefix: MetriOwl.Tenancy.prefix(tenant.id)
        )

      assert insight.id in audited
    end

    test "the stored text wins unless force is set", %{admin: admin, insight: insight} do
      assert {:ok, first} = AISummary.explain(admin, {:insight, insight.id})
      assert_received {:ai_called, _, _, _, _}

      assert {:ok, ^first} = AISummary.explain(admin, {:insight, insight.id})
      refute_received {:ai_called, _, _, _, _}

      assert {:ok, _} = AISummary.explain(admin, {:insight, insight.id}, force: true)
      assert_received {:ai_called, _, _, _, _}
    end

    test "the payload holds aggregated figures only: no review texts, no customer identifiers", %{
      admin: admin,
      app: app,
      tenant: tenant,
      insight: insight
    } do
      review!(tenant, app, ~D[2026-10-20], 1, %{
        body: "GEHEIMER REVIEWTEXT mit max@example.test",
        reviewer_nickname: "Nick Name 4711"
      })

      {:ok, _} = AISummary.explain(admin, {:insight, insight.id})
      assert_received {:ai_called, _, _, params, _}
      refute params.input =~ "GEHEIMER"
      refute params.input =~ "Nick Name"
      refute params.input =~ "max@example.test"
      assert params.input =~ "\"evidence\""
      assert params.input =~ "Pulse"
    end

    test "an unknown evidence id falls back to the rule-based text", %{admin: admin, insight: insight} do
      reply = String.replace(@valid, ~s("evidence":["figures"]), ~s("evidence":["figures","invented"]))
      Application.put_env(:metriowl, :sales_ai_fake_reply, reply)
      assert {:ok, text} = AISummary.explain(admin, {:insight, insight.id}, locale: "en")
      assert text =~ "Rule-based summary"
    end

    test "an answer without any evidence id is rejected", %{admin: admin, insight: insight} do
      Application.put_env(
        :metriowl,
        :sales_ai_fake_reply,
        String.replace(@valid, ~s("evidence":["figures"]), ~s("evidence":[]))
      )

      assert {:ok, text} = AISummary.explain(admin, {:insight, insight.id})
      assert text =~ "Regelbasierte Zusammenfassung"
    end

    test "an invented number falls back", %{admin: admin, insight: insight} do
      Application.put_env(:metriowl, :sales_ai_fake_reply, String.replace(@valid, "bei 80", "bei 9999"))
      assert {:ok, text} = AISummary.explain(admin, {:insight, insight.id})
      assert text =~ "Regelbasierte Zusammenfassung"
      refute text =~ "9999"
    end

    test "a causal claim falls back", %{admin: admin, insight: insight} do
      reply =
        String.replace(
          @valid,
          "Das fällt zeitgleich",
          "Der Rückgang wurde verursacht durch das Update. Das fällt zeitgleich"
        )

      Application.put_env(:metriowl, :sales_ai_fake_reply, reply)
      assert {:ok, text} = AISummary.explain(admin, {:insight, insight.id})
      assert text =~ "Regelbasierte Zusammenfassung"
    end

    test "an answer without the correlation wording falls back", %{admin: admin, insight: insight} do
      reply =
        ~s({"summary":"Die Downloads lagen bei 80 gegenüber 120 und sind damit deutlich niedriger als erwartet.","evidence":["figures"]})

      Application.put_env(:metriowl, :sales_ai_fake_reply, reply)
      assert {:ok, text} = AISummary.explain(admin, {:insight, insight.id})
      assert text =~ "Regelbasierte Zusammenfassung"
    end

    test "lenient parsing: code fences are accepted, plain prose falls back", %{
      admin: admin,
      insight: insight,
      tenant: tenant
    } do
      Application.put_env(:metriowl, :sales_ai_fake_reply, "```json\n" <> @valid <> "\n```")
      assert {:ok, text} = AISummary.explain(admin, {:insight, insight.id})
      assert text =~ "Korrelation"

      Application.put_env(:metriowl, :sales_ai_fake_reply, "Das ist kein JSON, nur Prosa.")
      assert {:ok, fallback} = AISummary.explain(admin, {:insight, insight.id}, force: true)
      assert fallback =~ "Regelbasierte"
      assert stored(tenant, insight).ai_model == "rule-based"
    end

    test "not configured: a user error and no call", %{admin: admin, insight: insight} do
      Application.put_env(:metriowl, :sales_ai_fake_configured, false)
      assert {:error, %UserError{de: de, en: en}} = AISummary.explain(admin, {:insight, insight.id})
      assert de =~ "KI" and en =~ "AI"
      refute_received {:ai_called, _, _, _, _}
    end

    test "provider errors are passed on as user errors, never raw", %{admin: admin, insight: insight} do
      Application.put_env(
        :metriowl,
        :sales_ai_fake_reply,
        {:error, UserError.new("Budget erreicht", "Budget reached")}
      )

      assert {:error, %UserError{en: "Budget reached"}} = AISummary.explain(admin, {:insight, insight.id})
    end

    test "demo mode never calls the AI and labels the text as an example", %{admin: admin, insight: insight} do
      Application.put_env(:metriowl, :demo_mode, true)
      assert {:ok, text} = AISummary.explain(admin, {:insight, insight.id})
      assert text =~ "Beispieltext"
      refute_received {:ai_called, _, _, _, _}
    end
  end

  describe "access" do
    test "viewers cannot request explanations (editors and admins only)", %{viewer: viewer, insight: insight} do
      assert {:error, %UserError{en: en}} = AISummary.explain(viewer, {:insight, insight.id})
      assert en =~ "Only editors and admins"
      refute_received {:ai_called, _, _, _, _}
    end

    test "a non-financial actor can neither request nor receive an explanation of a financial insight",
         %{tenant: tenant, app: app, admin: admin, editor: editor} do
      financial =
        SalesFixtures.insight_fixture(tenant, app, %{
          financial: true,
          currency: "EUR",
          metric: "proceeds",
          kind: "sales_drop"
        })

      assert {:error, %UserError{}} = AISummary.explain(editor, {:insight, financial.id})
      refute_received {:ai_called, _, _, _, _}

      reply =
        ~s({"summary":"Der Erlös lag bei 80 EUR gegenüber 120 EUR. Das fällt zeitgleich in den selben Zeitraum; Korrelation, keine bewiesene Ursache.","evidence":["figures"]})

      Application.put_env(:metriowl, :sales_ai_fake_reply, reply)
      assert {:ok, _} = AISummary.explain(admin, {:insight, financial.id})
      assert_received {:ai_called, _, _, params, _}
      assert params.input =~ "EUR"
    end

    test "other tenants and other apps are refused", %{insight: insight, tenant: tenant} do
      b_admin = SalesFixtures.actor_for(TestTenants.b(), "admin")
      assert {:error, %UserError{}} = AISummary.explain(b_admin, {:insight, insight.id})

      other = app_fixture(tenant)
      restricted = SalesFixtures.actor_for(tenant, "editor", apps: [other])
      assert {:error, %UserError{}} = AISummary.explain(restricted, {:insight, insight.id})
    end

    test "unknown targets", %{admin: admin} do
      assert {:error, %UserError{}} = AISummary.explain(admin, {:insight, "nope"})
      assert {:error, %UserError{}} = AISummary.explain(admin, :garbage)
    end
  end

  describe "reports" do
    setup %{tenant: tenant, app: app} do
      source = source!(tenant)
      download_series(tenant, source, app, ~D[2026-10-01], ~D[2026-11-03], 100)
      sales_series(tenant, source, app, ~D[2026-10-01], ~D[2026-11-03], 2, price: "3.00")
      Reports.generate_due(tenant.id, ~U[2026-11-04 15:00:00Z], weeks: 1, months: 0)
      :ok
    end

    test "a report explanation never includes money (the stored text is shared with every reader)", %{
      admin: admin,
      editor: editor,
      app: app
    } do
      [report] = Reports.list(admin, kind: "weekly", app_id: app.id, limit: 1)

      reply =
        ~s({"summary":"In der Woche gab es 700 Downloads; das ist eine Korrelation im selben Zeitraum, keine bewiesene Ursache.","evidence":["kpis"]})

      Application.put_env(:metriowl, :sales_ai_fake_reply, reply)

      assert {:ok, text} = AISummary.explain(editor, {:report, report.id})
      assert text =~ "700 Downloads"
      assert_received {:ai_called, _, _, viewer_params, _}
      refute viewer_params.input =~ "\"finance\""
      refute viewer_params.input =~ "EUR"

      assert {:ok, _} = AISummary.explain(admin, {:report, report.id}, force: true)
      assert_received {:ai_called, _, _, admin_params, _}
      refute admin_params.input =~ "\"finance\""
      refute admin_params.input =~ "EUR"
    end
  end

  describe "validation helpers" do
    test "numbers with thousands separators and percentages are recognised" do
      payload =
        AISummary.payload(
          :insight,
          %{
            observed_value: 1234.0,
            baseline_value: 2000.0,
            change_pct: -0.383,
            currency: nil,
            sample_size: 10,
            evidence: %{},
            caveats: [],
            app_name: "A",
            kind: "downloads_drop",
            metric: "downloads",
            period_start: ~D[2026-10-01],
            period_end: ~D[2026-10-07],
            severity: "info",
            confidence: "low",
            release_version: nil,
            financial: false
          },
          TestTenants.a().id,
          false
        )

      ok =
        ~s({"summary":"Es gab 1.234 statt 2.000 Downloads, minus 38 %; zeitgleich im selben Zeitraum, nicht belegt als Ursache.","evidence":["figures"]})

      assert {:ok, _} = AISummary.validate(ok, payload)
      bad = String.replace(ok, "38 %", "55 %")
      assert :error = AISummary.validate(bad, payload)
    end
  end
end
