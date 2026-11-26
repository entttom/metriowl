defmodule MetriOwl.Auth.UsersTest do
  use MetriOwl.DataCase, async: false

  import MetriOwl.Fixtures.Auth

  alias MetriOwl.Auth.{StepUp, Users}

  setup do
    a = TestTenants.a()
    admin = TestTenants.admin(a)
    {admin_actor, _} = session_actor(a, admin)
    %{a: a, b: TestTenants.b(), admin: admin, admin_actor: admin_actor}
  end

  defp params(attrs) do
    Map.merge(
      %{
        "displayName" => "Erika",
        "email" => "erika#{System.unique_integer([:positive])}@example.test",
        "password" => "initial-password-1",
        "role" => "editor",
        "appIds" => []
      },
      attrs
    )
  end

  test "users/create: validations, server-wide unique email and audit", %{a: a, b: b, admin_actor: actor} do
    assert {:error, %{en: "Please enter a display name."}, nil} =
             Users.create(actor, params(%{"displayName" => " "}), nil)

    assert {:error, %{en: "Please enter a valid email address."}, nil} =
             Users.create(actor, params(%{"email" => "x"}), nil)

    assert {:error, %{en: "The password is too short."}, %{}} =
             Users.create(actor, params(%{"password" => "short"}), nil)

    assert {:error, %{en: "The Telegram user ID is invalid."}, %{}} =
             Users.create(actor, params(%{"telegramUserId" => "12a"}), nil)

    assert {:error, %{en: "At least one selected app no longer exists."}, nil} =
             Users.create(actor, params(%{"appIds" => ["nope"]}), nil)

    taken = user_fixture(b, %{email: "taken@example.test"})
    assert taken

    assert {:error, %{en: "This email address cannot be used."}, %{}} =
             Users.create(actor, params(%{"email" => "Taken@Example.test"}), nil)

    app = app_fixture(a)

    assert {:ok, %{en: "User Erika was created."}} =
             Users.create(
               actor,
               params(%{"email" => "new@example.test", "appIds" => [app.id], "telegramUserId" => "123"}),
               nil
             )

    assert [%{tenant_id: tid}] = MetriOwl.LoginDirectory.candidates("new@example.test")
    assert tid == a.id

    assert {:error, %{en: "This Telegram user ID is already linked to another user."}, nil} =
             Users.create(actor, params(%{"telegramUserId" => "123"}), nil)

    events = MetriOwl.Accounts.AuditLog |> Ash.read!(MetriOwl.Tenancy.system_opts(a.id)) |> Enum.map(& &1.event)
    assert "user.created" in events
  end

  test "users/create: creating an admin needs a step-up (window or inline password)", %{admin_actor: actor} do
    assert {:error, error, detail} = Users.create(actor, params(%{"role" => "admin"}), nil)
    assert error == StepUp.required_error() and detail

    assert {:error, error, _} = Users.create(actor, params(%{"role" => "admin", "stepUpPassword" => "wrong"}), nil)
    assert error == StepUp.incorrect_error()

    assert {:ok, _} =
             Users.create(actor, params(%{"role" => "admin", "stepUpPassword" => TestTenants.password()}), nil)

    assert StepUp.active?(actor)
    assert {:ok, _} = Users.create(actor, params(%{"role" => "admin"}), nil)
  end

  test "users/update: last-admin guard, step-up for critical changes, app access replaced", %{
    a: a,
    admin: admin,
    admin_actor: actor
  } do
    base = %{
      "userId" => admin.id,
      "displayName" => admin.display_name,
      "email" => admin.email,
      "role" => "admin",
      "enabled" => "1",
      "appIds" => []
    }

    assert {:error, %{en: "The last active admin cannot be disabled or demoted."}, nil} =
             Users.update(actor, Map.put(base, "role", "editor"), nil)

    editor = user_fixture(a, %{role: "editor", access_all_apps: false})
    app = app_fixture(a)

    editor_base = %{
      "userId" => editor.id,
      "displayName" => "Renamed",
      "email" => editor.email,
      "role" => "editor",
      "enabled" => "1",
      "appIds" => [app.id]
    }

    assert {:ok, _} = Users.update(actor, editor_base, nil), "display name and app access need no step-up"
    assert Users.access_map(actor)[editor.id] == MapSet.new([app.id])

    assert {:error, error, _} = Users.update(actor, Map.put(editor_base, "role", "admin"), nil)
    assert error == StepUp.required_error()
    assert {:error, _, _} = Users.update(actor, Map.put(editor_base, "newPassword", "new-password-123"), nil)

    assert {:ok, _} =
             Users.update(
               actor,
               Map.merge(editor_base, %{
                 "email" => "moved@example.test",
                 "appIds" => [],
                 "stepUpPassword" => TestTenants.password()
               }),
               nil
             )

    assert [%{user_id: uid}] = MetriOwl.LoginDirectory.candidates("moved@example.test")
    assert uid == editor.id
    assert MetriOwl.LoginDirectory.candidates(editor.email) == []
    assert Users.access_map(actor)[editor.id] == nil
  end

  test "users/update: the own password is not changed on the users page; another user's is", %{
    a: a,
    admin: admin,
    admin_actor: actor
  } do
    own = %{
      "userId" => admin.id,
      "displayName" => admin.display_name,
      "email" => admin.email,
      "role" => "admin",
      "enabled" => "1",
      "appIds" => [],
      "newPassword" => "autofilled-password-1",
      "stepUpPassword" => TestTenants.password()
    }

    assert {:error, %{en: "Change your own password under Security, with your current password."}, nil} =
             Users.update(actor, own, nil)

    stored = Ash.get!(MetriOwl.Accounts.User, admin.id, MetriOwl.Tenancy.system_opts(a.id))
    assert MetriOwl.Auth.Passwords.verify(TestTenants.password(), stored.password_hash)

    other = user_fixture(a, %{role: "editor"})

    assert {:ok, _} =
             Users.update(
               actor,
               %{
                 "userId" => other.id,
                 "displayName" => other.display_name,
                 "email" => other.email,
                 "role" => "editor",
                 "enabled" => "1",
                 "appIds" => [],
                 "newPassword" => "reset-by-admin-1",
                 "stepUpPassword" => TestTenants.password()
               },
               nil
             )

    other = Ash.get!(MetriOwl.Accounts.User, other.id, MetriOwl.Tenancy.system_opts(a.id))
    assert MetriOwl.Auth.Passwords.verify("reset-by-admin-1", other.password_hash)
  end

  test "users/telegram-link: digits only, unique, removable", %{a: a, admin_actor: actor} do
    u1 = user_fixture(a)
    u2 = user_fixture(a)

    assert {:ok, %{en: "Telegram was linked to " <> _}} =
             Users.telegram_link(actor, %{"userId" => u1.id, "telegramUserId" => "42"})

    assert {:error, %{en: "This Telegram user ID is already linked to another user."}, nil} =
             Users.telegram_link(actor, %{"userId" => u2.id, "telegramUserId" => "42"})

    assert {:error, %{en: "The Telegram user ID is invalid."}, _} =
             Users.telegram_link(actor, %{"userId" => u2.id, "telegramUserId" => "x1"})

    assert {:ok, %{en: "Telegram link for " <> _}} =
             Users.telegram_link(actor, %{"userId" => u1.id, "telegramUserId" => ""})
  end

  test "an editor cannot administer users (policy)", %{a: a} do
    editor = user_fixture(a, %{role: "editor"})
    {editor_actor, _} = session_actor(a, editor)
    assert {:error, _, _} = Users.create(editor_actor, params(%{}), nil)
  end
end
