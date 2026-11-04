defmodule ReviewRelay.Sales.PolicyWritesTest do
  @moduledoc "Who may write which sales table: admins configure, editors only change insight state, viewers nothing."
  use ReviewRelay.DataCase, async: false

  import ReviewRelay.SalesFixtures

  alias ReviewRelay.Sales.{SalesAlertRule, SalesFact, SalesInsight, SalesSource}
  alias ReviewRelay.Tenancy

  setup do
    tenant = TestTenants.a()
    app = app_fixture(tenant)
    source = source_fixture(tenant)

    %{
      tenant: tenant,
      app: app,
      source: source,
      admin: actor(tenant, TestTenants.admin(tenant)),
      editor: actor_for(tenant, "editor"),
      viewer: actor_for(tenant, "viewer")
    }
  end

  defp create(actor, resource, params, action \\ :create) do
    resource |> Ash.Changeset.for_create(action, params, Tenancy.opts(actor)) |> Ash.create()
  end

  test "viewers and editors cannot create or change sources", ctx do
    for actor <- [ctx.viewer, ctx.editor] do
      assert {:error, %Ash.Error.Forbidden{}} = create(actor, SalesSource, %{name: "S", vendor_number: "11112222"})

      assert {:error, %Ash.Error.Forbidden{}} =
               ctx.source |> Ash.Changeset.for_update(:update, %{name: "Renamed"}, Tenancy.opts(actor)) |> Ash.update()
    end

    assert {:ok, %SalesSource{}} = create(ctx.admin, SalesSource, %{name: "S", vendor_number: "11112222"})
  end

  test "viewers cannot write facts, but the system importer can", ctx do
    import = import_fixture(ctx.tenant, ctx.source)

    params = %{
      source_id: ctx.source.id,
      import_id: import.id,
      app_id: ctx.app.id,
      report_date: ~D[2026-01-05],
      sku: "A",
      units: 1,
      row_key: "k1"
    }

    assert {:error, %Ash.Error.Forbidden{}} = create(ctx.viewer, SalesFact, params)
    assert {:error, %Ash.Error.Forbidden{}} = create(ctx.editor, SalesFact, params)

    assert {:ok, %SalesFact{}} =
             SalesFact |> Ash.Changeset.for_create(:create, params, Tenancy.system_opts(ctx.tenant.id)) |> Ash.create()
  end

  test "viewers cannot change or delete facts", ctx do
    fact = fact_fixture(ctx.tenant, ctx.source, ctx.app)

    assert {:error, %Ash.Error.Forbidden{}} =
             fact |> Ash.Changeset.for_update(:update, %{units: 99}, Tenancy.opts(ctx.viewer)) |> Ash.update()

    assert {:error, %Ash.Error.Forbidden{}} = Ash.destroy(fact, Tenancy.opts(ctx.viewer))
    assert {:error, %Ash.Error.Forbidden{}} = Ash.destroy(fact, Tenancy.opts(ctx.editor))
  end

  test "editors can acknowledge and resolve insights of their apps, viewers cannot", ctx do
    insight = insight_fixture(ctx.tenant, ctx.app)

    assert {:error, %Ash.Error.Forbidden{}} =
             insight
             |> Ash.Changeset.for_update(:set_state, %{state: "acknowledged"}, Tenancy.opts(ctx.viewer))
             |> Ash.update()

    assert {:ok, updated} =
             insight
             |> Ash.Changeset.for_update(:set_state, %{state: "acknowledged"}, Tenancy.opts(ctx.editor))
             |> Ash.update()

    assert updated.state == "acknowledged"
    assert is_nil(updated.resolved_at)

    assert {:ok, resolved} =
             updated
             |> Ash.Changeset.for_update(:set_state, %{state: "resolved"}, Tenancy.opts(ctx.editor))
             |> Ash.update()

    assert %DateTime{} = resolved.resolved_at
  end

  test "an editor restricted to other apps cannot change the insight of an app they cannot see", ctx do
    other_app = app_fixture(ctx.tenant)
    insight = insight_fixture(ctx.tenant, ctx.app)
    editor = actor_for(ctx.tenant, "editor", apps: [other_app])

    assert {:error, _} =
             insight
             |> Ash.Changeset.for_update(:set_state, %{state: "resolved"}, Tenancy.opts(editor))
             |> Ash.update()
  end

  test "an editor cannot touch a financial insight without financial access", ctx do
    insight = insight_fixture(ctx.tenant, ctx.app, %{financial: true, metric: "proceeds", currency: "EUR"})

    assert {:error, _} =
             insight
             |> Ash.Changeset.for_update(:set_state, %{state: "resolved"}, Tenancy.opts(ctx.editor))
             |> Ash.update()

    assert {:ok, _} =
             insight
             |> Ash.Changeset.for_update(:set_state, %{state: "resolved"}, Tenancy.opts(ctx.admin))
             |> Ash.update()
  end

  test "editors cannot create or delete insights directly", ctx do
    insight = insight_fixture(ctx.tenant, ctx.app)

    assert {:error, %Ash.Error.Forbidden{}} =
             create(ctx.editor, SalesInsight, %{
               insight_key: "x",
               kind: "sales_drop",
               period_start: ~D[2026-01-01],
               period_end: ~D[2026-01-07]
             })

    assert {:error, %Ash.Error.Forbidden{}} = Ash.destroy(insight, Tenancy.opts(ctx.editor))
  end

  test "alert rules are readable by members but writable by admins only", ctx do
    rule = alert_rule_fixture(ctx.tenant)

    assert {:ok, [seen]} = read_as(ctx.viewer, SalesAlertRule)
    assert seen.id == rule.id

    assert {:error, %Ash.Error.Forbidden{}} = create(ctx.editor, SalesAlertRule, %{kind: "download_change"})
    assert {:ok, _} = create(ctx.admin, SalesAlertRule, %{kind: "download_change"})
  end

  test "financial access grants can only be read and written by admins", ctx do
    user = user_with_role(ctx.tenant, "viewer")
    grant_financial_fixture(ctx.tenant, user)

    assert nothing_visible?(read_as(ctx.editor, ReviewRelay.Sales.SalesFinancialAccess))

    assert {:error, %Ash.Error.Forbidden{}} =
             create(ctx.editor, ReviewRelay.Sales.SalesFinancialAccess, %{user_id: ctx.editor.user_id})

    assert {:ok, [_]} = read_as(ctx.admin, ReviewRelay.Sales.SalesFinancialAccess)
  end
end
