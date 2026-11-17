defmodule ReviewRelay.Notifications.PersonalSettingsTest do
  # Port of src/app/api/notifications/preferences/route.ts and test-push/route.ts.
  use ReviewRelay.DataCase, async: false

  import ReviewRelay.Fixtures.Notifications
  import ReviewRelay.Fixtures.NotificationsWeb
  require Ash.Query

  alias ReviewRelay.Notifications.{Data, Notification, PersonalSettings, Preferences}

  setup do
    fake_step_up()
    tenant = TestTenants.a()
    user = user_fixture(tenant, %{email: "me#{unique()}@example.test"})
    %{tenant: tenant, user: user, actor: actor(tenant, user)}
  end

  defp save(actor, user, overrides), do: PersonalSettings.save(actor, settings_params(user, overrides), "127.0.0.1")

  defp error_de({:error, %{de: de}, _detail}), do: de

  test "every validation of the preferences route answers with its own message", %{actor: actor, user: user} do
    assert error_de(save(actor, user, %{"email" => "kein-mail"})) == "Die E-Mail-Adresse ist ungültig."
    assert error_de(save(actor, user, %{"newReviewMaxRating" => "6"})) == "Die Sterne-Grenze ist ungültig."
    assert error_de(save(actor, user, %{"digestHour" => "24"})) == "Die Digest-Uhrzeit ist ungültig."
    assert error_de(save(actor, user, %{"timezone" => "Mars/Base"})) == "Die Zeitzone ist ungültig."
    assert error_de(save(actor, user, %{"quietStart" => "25:00"})) == "Die Ruhezeit ist ungültig."
    assert error_de(save(actor, user, %{"telegramEnabled" => "1"})) =~ "Telegram User-ID"

    assert error_de(save(actor, user, %{"email" => "", "emailEnabled" => "1"})) ==
             "Für E-Mail-Benachrichtigungen ist eine E-Mail-Adresse erforderlich."

    assert error_de(save(actor, user, %{"email" => ""})) =~ "kann nicht entfernt werden"
  end

  test "saving stores preferences (per-event toggles forced on) and the full matrix", %{
    tenant: tenant,
    actor: actor,
    user: user
  } do
    params =
      Map.drop(settings_params(user, %{"emailEnabled" => "1", "newReviewMaxRating" => "3"}), ["matrix_mention_web"])

    assert {:ok, %{de: "Benachrichtigungseinstellungen und Kanal-Matrix wurden gespeichert."}, nil} =
             PersonalSettings.save(actor, params, nil)

    prefs = Preferences.for_user(tenant.id, user.id)
    assert prefs.email_enabled
    assert prefs.new_review_max_rating == 3
    assert prefs.assignment_enabled and prefs.sla_enabled
    matrix = Preferences.matrix(tenant.id, user.id)
    refute matrix["mention:web"]
    assert matrix["assigned:email"]
  end

  test "changing the sign-in email needs the current password and a free address", %{
    tenant: tenant,
    actor: actor,
    user: user
  } do
    new_email = "new#{unique()}@example.test"

    assert error_de(save(actor, user, %{"email" => new_email})) =~ "aktuelles Passwort erforderlich"
    assert error_de(save(actor, user, %{"email" => new_email, "currentPassword" => "wrong"})) =~ "aktuelles Passwort"

    other = user_fixture(TestTenants.b(), %{email: "taken#{unique()}@example.test"})

    assert error_de(save(actor, user, %{"email" => other.email, "currentPassword" => "correct-password"})) ==
             "Diese E-Mail-Adresse kann nicht verwendet werden."

    assert {:ok, _, _} = save(actor, user, %{"email" => new_email, "currentPassword" => "correct-password"})
    assert Data.user(tenant.id, user.id).email == new_email
    assert [%{user_id: user_id}] = ReviewRelay.LoginDirectory.candidates(new_email)
    assert user_id == user.id
  end

  test "pending deliveries follow the new settings (re-status loop)", %{tenant: tenant, actor: actor, user: user} do
    email_row = notification_fixture(tenant, user, %{email_status: "pending", push_status: "pending"})
    digest_row = notification_fixture(tenant, user, %{type: "mention", email_status: "pending"})

    assert {:ok, _, _} = save(actor, user, %{"emailEnabled" => "1", "emailDigestEnabled" => "1"})
    assert %{email_status: "digest_pending", push_status: "skipped"} = Data.reload(tenant.id, email_row)
    assert %{email_status: "digest_pending"} = Data.reload(tenant.id, digest_row)

    assert {:ok, _, _} = save(actor, user, %{"emailEnabled" => "1"})
    assert %{email_status: "pending"} = Data.reload(tenant.id, email_row)

    assert {:ok, _, _} = save(actor, user, %{})
    assert %{email_status: "skipped"} = Data.reload(tenant.id, email_row)
  end

  test "test push without a registered browser explains how to enable push", %{actor: actor} do
    assert {:error, %{de: de}, %{de: detail}} = PersonalSettings.test_push(actor)
    assert de =~ "noch kein Browser"
    assert detail =~ "Push-Benachrichtigungen"
    # names the section of the settings page as it is labelled there
    assert detail =~ "„Push auf diesem Gerät“"
  end

  test "a user only changes their own rows (preferences of another user are untouched)", %{
    tenant: tenant,
    actor: actor,
    user: user
  } do
    other = user_fixture(tenant)
    assert {:ok, _, _} = save(actor, user, %{"webEnabled" => ""})

    assert Preferences.for_user(tenant.id, other.id).web_enabled
    refute Preferences.for_user(tenant.id, user.id).web_enabled

    assert [] =
             Notification
             |> Ash.Query.filter(user_id == ^other.id)
             |> Ash.read!(ReviewRelay.Tenancy.system_opts(tenant.id))
  end
end
