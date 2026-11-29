defmodule MetriOwl.Reviews.APIDomainTest do
  @moduledoc """
  Domain additions for the review API: the `takeover?` option of assignments and Inbox Zero claims, bulk results per
  id, snoozing until a date, record-returning template/label/view functions and the one-piece export.
  """
  use MetriOwl.DataCase, async: false

  alias MetriOwl.Reviews.{Actions, Bulk, Export, HandoffAttachments, InboxZero, Labels, Records, SavedViews, Templates}
  alias MetriOwl.Reviews.WorkQueue

  setup do
    MetriOwl.ReviewsFakes.install()
    tenant = TestTenants.a()
    admin = TestTenants.admin(tenant)
    editor = user_fixture(tenant)
    app = app_fixture(tenant)
    {:ok, tenant: tenant, admin: admin, editor: editor, app: app}
  end

  defp assigned_review(tenant, app, user) do
    review = review_fixture(tenant, app)

    {:ok, review} =
      Records.claim_version(tenant.id, review.id, review.edit_version, %{assigned_user_id: user.id})

    Records.get_review(tenant.id, review.id)
  end

  test "admins take over unless takeover? is false; web behaviour unchanged", ctx do
    %{tenant: tenant, admin: admin, editor: editor, app: app} = ctx
    review = assigned_review(tenant, app, editor)
    actor = actor(tenant, admin)

    assert {:error, :already_assigned} = Actions.assign(tenant.id, actor, review, app, :claim, takeover?: false)
    assert {:error, :not_own} = Actions.assign(tenant.id, actor, review, app, :release, takeover?: false)
    assert {:ok, %{assigned_user_id: id}} = Actions.assign(tenant.id, actor, review, app, :claim)
    assert id == admin.id

    other = assigned_review(tenant, app, editor)
    assert {:error, :already_assigned} = InboxZero.apply(tenant.id, actor, other.id, "claim", takeover?: false)
    assert :ok = InboxZero.apply(tenant.id, actor, other.id, "claim")
  end

  test "bulk lists every id with its outcome in request order", ctx do
    %{tenant: tenant, admin: admin, editor: editor, app: app} = ctx
    free = review_fixture(tenant, app)
    held = assigned_review(tenant, app, admin)

    result = Bulk.apply(tenant.id, actor(tenant, editor), [held.id, "missing", free.id], {:claim})

    assert result.updated == 1 and result.skipped.forbidden == 1 and result.skipped.no_access == 1

    assert result.results == [
             %{id: held.id, outcome: :skipped, reason: :forbidden},
             %{id: "missing", outcome: :skipped, reason: :no_access},
             %{id: free.id, outcome: :updated, reason: nil}
           ]

    taken = Bulk.apply(tenant.id, actor(tenant, admin), [free.id], {:claim}, takeover?: false)
    assert [%{outcome: :skipped, reason: :forbidden}] = taken.results
  end

  test "snoozing until a date (clamped to 30 days)", %{tenant: tenant, editor: editor, app: app} do
    review = review_fixture(tenant, app)
    until = DateTime.add(DateTime.utc_now(), 5 * 3600, :second)
    assert :ok = InboxZero.apply(tenant.id, actor(tenant, editor), review.id, "snooze", snooze_until: until)
    assert DateTime.diff(Records.get_review(tenant.id, review.id).snoozed_until, until) |> abs() < 2

    far = DateTime.add(DateTime.utc_now(), 90 * 86_400, :second)
    assert :ok = InboxZero.apply(tenant.id, actor(tenant, editor), review.id, "snooze", snooze_until: far)
    snoozed = Records.get_review(tenant.id, review.id).snoozed_until
    assert DateTime.diff(snoozed, DateTime.utc_now(), :second) <= 720 * 3600 + 5
  end

  test "record-returning template, label and view functions", %{tenant: tenant, admin: admin, editor: editor} do
    actor = actor(tenant, admin)

    assert {:ok, template, {_, "Template “Dank” was created."}} =
             Templates.create_template(actor, %{"name" => "Dank", "body" => "Danke!"})

    assert {:ok, %{enabled: false}, _} =
             Templates.update_template(actor, %{"templateId" => template.id, "name" => "Dank", "body" => "Danke!"})

    assert {:ok, {_, "Template “Dank” was created."}} = Templates.create(actor, %{"name" => "Dank", "body" => "x"})

    assert {:ok, label} = Labels.create_label(actor, %{"name" => "Preis", "slug" => "preis"})

    assert {:error, %MetriOwl.UserError{en: "This label slug is already taken."}} =
             Labels.create_label(actor, %{"name" => "Preis", "slug" => "preis"})

    assert {:error, %MetriOwl.UserError{en: "The label slug is invalid. " <> _}} =
             Labels.create_label(actor, %{"name" => "X", "slug" => "Ungültig!"})

    assert {:ok, %{enabled: false}} =
             Labels.update_label(actor, %{"labelId" => label.id, "name" => "Preis", "enabled" => "0"})

    assert {:error, %MetriOwl.UserError{}} =
             Labels.create_label(actor(tenant, editor), %{"name" => "Nope", "slug" => "nope"})

    assert {:ok, view} = SavedViews.create_view(actor(tenant, editor), "Meine", "scope=mine&foo=bar")
    assert view.query_string == "scope=mine"
    assert {:ok, {_, "View “Andere” was saved."}} = SavedViews.save(actor(tenant, editor), "Andere", "")
  end

  test "export as one binary", %{tenant: tenant, admin: admin, app: app} do
    review = review_fixture(tenant, app, body: "=SUM(A1)")
    filters = %{} |> WorkQueue.parse_params("en") |> Map.put(:scope, "all")

    csv = Export.build(actor(tenant, admin), filters, "csv")
    assert csv.content_type == "text/csv" and String.ends_with?(csv.filename, ".csv")
    assert csv.body =~ "'=SUM(A1)" and csv.count >= 1

    json = Export.build(actor(tenant, admin), filters, "json")
    assert %{"count" => count, "reviews" => rows} = Jason.decode!(json.body)
    assert count == length(rows) and Enum.any?(rows, &(&1["body"] == review.body))
  end

  test "hand-off attachment types" do
    assert HandoffAttachments.content_type("image/png") == "image/png"
    assert HandoffAttachments.content_type("text/html") == "application/octet-stream"
    assert HandoffAttachments.content_type(nil) == "application/octet-stream"
  end
end
