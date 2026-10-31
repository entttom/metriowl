defmodule ReviewRelay.AI.LabelsTest do
  # Port of src/app/api/labels/create|update/route.ts validation and audit behaviour.
  use ReviewRelay.DataCase, async: true

  import ReviewRelay.Fixtures.AI

  alias ReviewRelay.AI.{Feedback, Labels, ReviewLabel}
  alias ReviewRelay.UserError

  setup do
    tenant = TestTenants.a()
    %{tenant: tenant, admin: actor(tenant, TestTenants.admin(tenant))}
  end

  test "create validates name, slug format and uniqueness", %{admin: admin} do
    assert {:error, %UserError{de: "Bitte einen Label-Namen eingeben."}} =
             Labels.create(admin, %{"name" => " ", "slug" => "ok"})

    assert {:error, %Feedback{message: %UserError{en: "The label slug is invalid."}, detail: %UserError{en: detail}}} =
             Labels.create(admin, %{"name" => "X", "slug" => "a"})

    assert detail == "Allowed are 2–64 lowercase letters, digits and hyphens."
    assert {:error, %Feedback{}} = Labels.create(admin, %{"name" => "X", "slug" => "with space"})
    assert {:error, %Feedback{}} = Labels.create(admin, %{"name" => "X", "slug" => String.duplicate("a", 65)})

    assert {:error, %UserError{en: "This label slug is already taken."}} =
             Labels.create(admin, %{"name" => "Bug 2", "slug" => " BUG "})
  end

  test "create trims, lowercases the slug, stores nil description and audits", %{tenant: tenant, admin: admin} do
    assert {:ok, %ReviewLabel{} = label, %Feedback{message: %UserError{de: "Label „Sync“ wurde angelegt."}}} =
             Labels.create(admin, %{"name" => " Sync ", "slug" => " Sync-Issues ", "description" => "  "})

    assert {label.name, label.slug, label.description, label.enabled} == {"Sync", "sync-issues", nil, true}

    assert [%{entity_type: "review_label", detail: ~s({"name":"Sync","slug":"sync-issues"}), user_id: user_id}] =
             audit_events(tenant, "label.created")

    assert user_id == admin.user_id
  end

  test "update changes name, description and enabled; unknown labels are reported", %{tenant: tenant, admin: admin} do
    {:ok, label, _} = Labels.create(admin, %{"name" => "Sync", "slug" => "sync"})

    assert {:error, %UserError{en: "The label was not found."}} =
             Labels.update(admin, %{"labelId" => "nope", "name" => "x"})

    assert {:error, %UserError{en: "Please enter a label name."}} =
             Labels.update(admin, %{"labelId" => label.id, "name" => ""})

    assert {:ok, updated, %Feedback{message: %UserError{en: "Label “Sync 2” was saved."}}} =
             Labels.update(admin, %{"labelId" => label.id, "name" => "Sync 2", "description" => "d"})

    assert {updated.name, updated.slug, updated.description, updated.enabled} == {"Sync 2", "sync", "d", false}

    assert {:ok, %{enabled: true}, _} =
             Labels.update(admin, %{"labelId" => label.id, "name" => "Sync 2", "enabled" => "1"})

    assert [%{detail: ~s({"name":"Sync 2","enabled":false})}, _] = audit_events(tenant, "label.updated")
  end

  test "resource actions enforce the validation and the admin policy", %{tenant: tenant, admin: admin} do
    opts = ReviewRelay.Tenancy.opts(admin)

    assert {:error, %Ash.Error.Invalid{}} =
             ReviewLabel |> Ash.Changeset.for_create(:create, %{name: "X", slug: "Bad Slug!"}, opts) |> Ash.create()

    assert {:ok, %{slug: "upper"}} =
             ReviewLabel |> Ash.Changeset.for_create(:create, %{name: "X", slug: "UPPER"}, opts) |> Ash.create()

    editor = actor(tenant, user_fixture(tenant, %{role: "editor"}))

    assert {:error, %UserError{en: "You do not have permission for this action."}} =
             Labels.create(editor, %{"name" => "X", "slug" => "editor-label"})

    [label | _] = Labels.list(editor)

    assert {:error, %UserError{en: "You do not have permission for this action."}} =
             Labels.update(editor, %{"labelId" => label.id, "name" => "Hacked"})
  end
end
