defmodule MetriOwl.Intelligence.SystemFeedbackTest do
  # Task 2.3: interfaces of intelligence for the support area: system feedback source and entries, the texts of
  # known issues for app users and the "known issue fixed" event.
  use MetriOwl.DataCase, async: false

  import MetriOwl.IntelligenceFixtures

  alias MetriOwl.Intelligence.{FeedbackHub, FeedbackItem, FeedbackLink, FeedbackSource, KnownIssue, ProductIntelligence}
  alias MetriOwl.Intelligence.Util
  alias MetriOwl.Tenancy

  setup do
    tenant = TestTenants.a()
    app = app_fixture(tenant, %{name: "Alpha"})
    %{tenant: tenant, app: app, opts: Tenancy.system_opts(tenant.id), admin: admin_actor(tenant)}
  end

  defp items(tenant), do: Ash.read!(FeedbackItem, Tenancy.system_opts(tenant.id))
  defp sources(tenant), do: Ash.read!(FeedbackSource, Tenancy.system_opts(tenant.id))

  describe "ensure_system_source/3" do
    test "creates the in-app source of an app once, without endpoint, per app", %{tenant: t, app: app} do
      other = app_fixture(t)

      assert {:ok, id} = FeedbackHub.ensure_system_source(t.id, app.id, "in_app")
      assert {:ok, ^id} = FeedbackHub.ensure_system_source(t.id, app.id, "in_app")
      assert {:ok, other_id} = FeedbackHub.ensure_system_source(t.id, other.id, "in_app")
      assert other_id != id

      assert [%{kind: "in_app", name: "In-App", enabled: true, endpoint_encrypted: nil, app_id: app_id}] =
               Enum.filter(sources(t), &(&1.id == id))

      assert app_id == app.id
      assert length(Enum.filter(sources(t), &(&1.kind == "in_app"))) == 2

      assert Util.one(t.id, from(l in "audit_logs", where: l.event == "feedback_source.created", select: count())) == 2
    end

    test "unknown kinds and unknown apps are refused, also apps of another tenant", %{tenant: t, app: app} do
      assert {:error, %MetriOwl.UserError{}} = FeedbackHub.ensure_system_source(t.id, app.id, "github_issues")
      assert {:error, %MetriOwl.UserError{}} = FeedbackHub.ensure_system_source(t.id, app.id, "other")
      assert {:error, %MetriOwl.UserError{}} = FeedbackHub.ensure_system_source(t.id, Ash.UUID.generate(), "in_app")
      assert {:error, %MetriOwl.UserError{}} = FeedbackHub.ensure_system_source(TestTenants.b().id, app.id, "in_app")
      assert Enum.filter(sources(TestTenants.b()), &(&1.kind == "in_app")) == []
    end

    test "it is never polled and cannot be created through the source form", %{tenant: t, app: app, admin: admin} do
      {:ok, _} = FeedbackHub.ensure_system_source(t.id, app.id, "in_app")
      assert %{checked: 0} = FeedbackHub.poll_all_feedback_sources(t.id)

      assert {:error, %MetriOwl.UserError{}} =
               FeedbackHub.save_feedback_source(t.id, %{name: "Mine", kind: "in_app", app_id: app.id}, admin)
    end
  end

  describe "add_system_feedback/3" do
    setup %{tenant: t, app: app} do
      {:ok, source_id} = FeedbackHub.ensure_system_source(t.id, app.id, "in_app")
      %{source_id: source_id}
    end

    test "creates a new entry of the app, once per external id", %{tenant: t, app: app, source_id: source_id} do
      input = %{
        external_id: "conv-1",
        title: "Absturz beim Start",
        body: "Die App stürzt ab.",
        version: "2.4.0",
        metadata: %{category: "bug", link: "/support/conv-1"}
      }

      assert {:ok, id} = FeedbackHub.add_system_feedback(t.id, source_id, input)
      assert {:ok, ^id} = FeedbackHub.add_system_feedback(t.id, source_id, %{input | body: "anderer Text"})

      assert [%{id: ^id} = item] = items(t)

      assert %{
               source_id: ^source_id,
               external_id: "conv-1",
               title: "Absturz beim Start",
               body: "Die App stürzt ab.",
               version: "2.4.0",
               status: "new",
               rating: nil
             } = item

      assert item.app_id == app.id
      assert Jason.decode!(item.metadata_json) == %{"category" => "bug", "link" => "/support/conv-1"}

      # visible in the inbox with the source kind
      assert [%{id: ^id, source_kind: "in_app", app_name: "Alpha"}] = FeedbackHub.inbox(t.id)
    end

    test "limits, defaults and invalid input", %{tenant: t, source_id: source_id} do
      assert {:ok, id} =
               FeedbackHub.add_system_feedback(t.id, source_id, %{external_id: "c", body: String.duplicate("x", 40_000)})

      assert %{body: body, title: nil, metadata_json: "{}"} = Enum.find(items(t), &(&1.id == id))
      assert String.length(body) == 30_000

      assert {:error, %MetriOwl.UserError{}} = FeedbackHub.add_system_feedback(t.id, source_id, %{body: "x"})
      assert {:error, %MetriOwl.UserError{}} = FeedbackHub.add_system_feedback(t.id, source_id, %{external_id: " "})

      assert {:error, %MetriOwl.UserError{}} =
               FeedbackHub.add_system_feedback(t.id, Ash.UUID.generate(), %{external_id: "x"})
    end

    test "other sources and other tenants are refused", %{tenant: t, app: app, admin: admin, source_id: source_id} do
      {:ok, manual} = FeedbackHub.save_feedback_source(t.id, %{name: "Beta", kind: "beta", app_id: app.id}, admin)

      assert {:error, %MetriOwl.UserError{}} =
               FeedbackHub.add_system_feedback(t.id, manual, %{external_id: "x", body: "y"})

      assert items(t) == []

      assert {:error, %MetriOwl.UserError{}} =
               FeedbackHub.add_system_feedback(TestTenants.b().id, source_id, %{external_id: "x", body: "y"})
    end
  end

  describe "delete_system_feedback/2" do
    test "removes entries of system sources with their links and nothing else", %{tenant: t, app: app, admin: admin} do
      {:ok, source_id} = FeedbackHub.ensure_system_source(t.id, app.id, "in_app")
      {:ok, mine} = FeedbackHub.add_system_feedback(t.id, source_id, %{external_id: "c1", body: "a"})
      {:ok, mine2} = FeedbackHub.add_system_feedback(t.id, source_id, %{external_id: "c2", body: "b"})

      {:ok, beta} = FeedbackHub.save_feedback_source(t.id, %{name: "Beta", kind: "beta", app_id: app.id}, admin)
      {:ok, manual} = FeedbackHub.add_manual_feedback(t.id, %{source_id: beta, body: "manual", app_id: app.id}, admin)

      issue = known_issue_fixture(t, app)

      :ok =
        FeedbackHub.link_feedback_item(
          t.id,
          %{feedback_item_id: mine, entity_type: "known_issue", entity_id: issue.id},
          admin
        )

      assert length(Ash.read!(FeedbackLink, Tenancy.system_opts(t.id))) == 1

      assert FeedbackHub.delete_system_feedback(t.id, []) == 0
      assert FeedbackHub.delete_system_feedback(t.id, [mine, manual, "unknown", nil]) == 1

      remaining = Enum.map(items(t), & &1.id) |> Enum.sort()
      assert remaining == Enum.sort([mine2, manual])
      assert Ash.read!(FeedbackLink, Tenancy.system_opts(t.id)) == []
    end

    test "never deletes entries of another tenant", %{tenant: t, app: app} do
      b = TestTenants.b()
      app_b = app_fixture(b)
      {:ok, source_b} = FeedbackHub.ensure_system_source(b.id, app_b.id, "in_app")
      {:ok, item_b} = FeedbackHub.add_system_feedback(b.id, source_b, %{external_id: "c", body: "b"})

      assert FeedbackHub.delete_system_feedback(t.id, [item_b]) == 0
      assert [%{id: ^item_b}] = items(b)
      _ = app
    end
  end

  describe "known_issue_public_text/3" do
    test "returns the texts for app users and nothing internal", %{tenant: t, app: app, admin: admin} do
      issue =
        known_issue_fixture(t, app, %{
          description: "intern: Ursache ist der Cache",
          response_guidance: "intern: nichts versprechen",
          public_text: "Wir kennen das Problem.",
          resolved_text: "Behoben in 2.5.0.",
          fixed_version: "2.5.0"
        })

      assert {:ok, text} = ProductIntelligence.known_issue_public_text(t.id, issue.id)

      assert text == %{
               id: issue.id,
               app_id: app.id,
               title: issue.title,
               status: "investigating",
               fixed_version: "2.5.0",
               public_text: "Wir kennen das Problem.",
               resolved_text: "Behoben in 2.5.0."
             }

      assert {:ok, %{public_text: "Wir kennen das Problem."}} =
               ProductIntelligence.known_issue_public_text(t.id, issue.id, admin)
    end

    test "texts are saved by create and update, blank clears them, missing keys keep them", %{
      tenant: t,
      app: app,
      admin: admin
    } do
      {:ok, id} =
        ProductIntelligence.create_known_issue(
          t.id,
          %{app_id: app.id, title: "Login", public_text: "  Bekannt. ", resolved_text: "Gelöst."},
          admin
        )

      assert {:ok, %{public_text: "Bekannt.", resolved_text: "Gelöst."}} =
               ProductIntelligence.known_issue_public_text(t.id, id)

      :ok = ProductIntelligence.update_known_issue(t.id, id, %{title: "Login kaputt"}, admin)

      assert {:ok, %{public_text: "Bekannt.", title: "Login kaputt"}} =
               ProductIntelligence.known_issue_public_text(t.id, id)

      :ok =
        ProductIntelligence.update_known_issue(
          t.id,
          id,
          %{public_text: " ", resolved_text: String.duplicate("a", 3000)},
          admin
        )

      assert {:ok, %{public_text: nil, resolved_text: resolved}} = ProductIntelligence.known_issue_public_text(t.id, id)
      assert String.length(resolved) == 2000
    end

    test "actors only read issues of their apps, other tenants find nothing", %{tenant: t, app: app} do
      other = app_fixture(t)
      issue = known_issue_fixture(t, app)
      restricted = actor(t, restricted_user(t, [other.id]))
      allowed = actor(t, restricted_user(t, [app.id]))

      assert {:error, %MetriOwl.UserError{}} = ProductIntelligence.known_issue_public_text(t.id, issue.id, restricted)
      assert {:ok, %{id: id}} = ProductIntelligence.known_issue_public_text(t.id, issue.id, allowed)
      assert id == issue.id
      assert {:error, %MetriOwl.UserError{}} = ProductIntelligence.known_issue_public_text(t.id, "unknown")
      assert {:error, %MetriOwl.UserError{}} = ProductIntelligence.known_issue_public_text(TestTenants.b().id, issue.id)
    end
  end

  describe "the event when a known issue is fixed" do
    setup %{tenant: t} do
      ProductIntelligence.subscribe_resolved(t.id)
      :ok
    end

    test "is published once per transition into fixed", %{tenant: t, app: app, admin: admin} do
      issue = known_issue_fixture(t, app)

      :ok = ProductIntelligence.update_known_issue(t.id, issue.id, %{title: "Neuer Titel"}, admin)
      refute_receive {:known_issue_resolved, _}, 50

      :ok = ProductIntelligence.update_known_issue(t.id, issue.id, %{status: "in_progress"}, admin)
      refute_receive {:known_issue_resolved, _}, 50

      :ok = ProductIntelligence.update_known_issue(t.id, issue.id, %{status: "fixed"}, admin)
      assert_receive {:known_issue_resolved, %{tenant_id: tenant_id, known_issue_id: id, app_id: app_id}}
      assert {tenant_id, id, app_id} == {t.id, issue.id, app.id}

      # saving a fixed issue again is no new transition
      :ok = ProductIntelligence.update_known_issue(t.id, issue.id, %{fixed_version: "2.5.0"}, admin)
      refute_receive {:known_issue_resolved, _}, 50

      # reopened and fixed again: a new transition
      :ok = ProductIntelligence.update_known_issue(t.id, issue.id, %{status: "investigating"}, admin)
      :ok = ProductIntelligence.update_known_issue(t.id, issue.id, %{status: "fixed"}, admin)
      assert_receive {:known_issue_resolved, %{known_issue_id: ^id}}
    end

    test "is published when GitHub closes the linked issue, not for issues that stay open or are already fixed", %{
      tenant: t,
      app: app,
      opts: opts
    } do
      app
      |> Ash.Changeset.for_update(:update, %{
        github_repo: "acme/app",
        github_token_encrypted: MetriOwl.Crypto.encrypt_secret(t.id, "pat-test")
      })
      |> Ash.update!(opts)

      closing = known_issue_fixture(t, app, %{github_issue_number: 1, github_state: "open"})
      staying = known_issue_fixture(t, app, %{github_issue_number: 2, github_state: "open"})

      already =
        known_issue_fixture(t, app, %{
          github_issue_number: 3,
          github_state: "open",
          status: "fixed",
          resolved_at: DateTime.utc_now()
        })

      Req.Test.stub(MetriOwl.ExternalHTTP, fn conn ->
        state = if conn.request_path =~ ~r{/issues/[13]$}, do: "closed", else: "open"
        Req.Test.json(conn, %{state: state, number: 1})
      end)

      assert %{checked: 3, changed: 2} = ProductIntelligence.sync_github_states(t.id)
      assert %{status: "fixed"} = Ash.get!(KnownIssue, closing.id, opts)
      assert %{status: "investigating"} = Ash.get!(KnownIssue, staying.id, opts)

      closing_id = closing.id
      assert_receive {:known_issue_resolved, %{known_issue_id: ^closing_id}}
      refute_receive {:known_issue_resolved, _}, 50
      _ = already
    end

    test "the topic belongs to one tenant", %{tenant: t, app: app} do
      b = TestTenants.b()
      assert ProductIntelligence.resolved_topic(t.id) != ProductIntelligence.resolved_topic(b.id)

      app_b = app_fixture(b)
      issue_b = known_issue_fixture(b, app_b)
      :ok = ProductIntelligence.update_known_issue(b.id, issue_b.id, %{status: "fixed"}, admin_actor(b))
      refute_receive {:known_issue_resolved, _}, 50
      _ = app
    end
  end
end
