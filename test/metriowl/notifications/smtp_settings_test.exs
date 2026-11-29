defmodule MetriOwl.Notifications.SmtpSettingsTest do
  # Port of src/app/api/notifications/smtp/route.ts, test-email/route.ts and the SMTP guards of
  # src/scripts/security-test.ts ("SMTP localhost", "SMTP loopback", custom ports).
  use MetriOwl.DataCase, async: false

  import MetriOwl.Fixtures.Notifications

  alias MetriOwl.Notifications.{Mailer, SmtpSettings}

  @params %{
    "enabled" => "1",
    "host" => "smtp.example.com",
    "port" => "587",
    "fromName" => "Team",
    "fromEmail" => "noreply@example.com",
    "baseUrl" => "https://reviews.example.com/"
  }

  setup do
    tenant = TestTenants.a()
    admin = TestTenants.admin(tenant)
    on_exit(fn -> System.delete_env("ALLOW_CUSTOM_SMTP_PORTS") end)
    %{tenant: tenant, actor: actor(tenant, admin)}
  end

  defp error_de({:error, %{de: de}, _}), do: de

  test "SMTP host guard rejects localhost and loopback (security-test SMTP localhost/loopback)", %{actor: actor} do
    assert {:error, %{de: "SMTP-Server" <> _}, _} = SmtpSettings.save(actor, %{@params | "host" => "localhost"})
    assert error_de(SmtpSettings.save(actor, %{@params | "host" => "metadata.google.internal"})) =~ "privates"
    assert error_de(SmtpSettings.save(actor, %{@params | "host" => "127.0.0.1"})) =~ "privates oder reserviertes Ziel"
  end

  test "only ports 25/465/587/2525 unless ALLOW_CUSTOM_SMTP_PORTS", %{actor: actor} do
    assert {:error, %{de: "Dieser SMTP-Port ist serverseitig nicht freigegeben."}, %{}} =
             SmtpSettings.save(actor, %{@params | "port" => "2526"})

    assert error_de(SmtpSettings.save(actor, %{@params | "port" => "70000"})) == "Der SMTP-Port ist ungültig."
    System.put_env("ALLOW_CUSTOM_SMTP_PORTS", "1")
    assert {:ok, _, _} = SmtpSettings.save(actor, %{@params | "port" => "2526"})
  end

  test "from email and base URL are validated", %{actor: actor} do
    assert error_de(SmtpSettings.save(actor, %{@params | "fromEmail" => "x"})) ==
             "Die Absender-E-Mail-Adresse ist ungültig."

    assert error_de(SmtpSettings.save(actor, %{@params | "baseUrl" => "ftp://example.com"})) ==
             "Die MetriOwl-Basis-URL ist ungültig."

    assert error_de(SmtpSettings.save(actor, %{@params | "baseUrl" => "https://u:p@example.com"})) ==
             "Die MetriOwl-Basis-URL ist ungültig."
  end

  test "password is encrypted, blank keeps it and clearPassword removes it", %{tenant: tenant, actor: actor} do
    assert {:ok, _, %{de: "Das SMTP-Passwort wurde verschlüsselt gespeichert."}} =
             SmtpSettings.save(actor, Map.put(@params, "password", "s3cret"))

    stored = Mailer.settings(tenant.id)
    assert stored.password_encrypted =~ "v2t."
    refute stored.password_encrypted =~ "s3cret"
    assert stored.base_url == "https://reviews.example.com"

    assert {:ok, _, %{de: "Das vorhandene SMTP-Passwort wurde beibehalten."}} = SmtpSettings.save(actor, @params)
    assert Mailer.settings(tenant.id).password_encrypted == stored.password_encrypted

    assert {:ok, _, %{de: "Das gespeicherte SMTP-Passwort wurde entfernt."}} =
             SmtpSettings.save(actor, Map.put(@params, "clearPassword", "1"))

    assert Mailer.settings(tenant.id).password_encrypted == nil
  end

  test "editors cannot write SMTP settings (admin policy)", %{tenant: tenant} do
    editor = user_fixture(tenant, %{role: "editor"})
    assert {:error, _, _} = SmtpSettings.save(actor(tenant, editor), @params)
    assert Mailer.settings(tenant.id) == nil
  end

  test "test email verifies, sends with the MetriOwl subject and audits", %{tenant: tenant, actor: actor} do
    fake_smtp()
    smtp_fixture(tenant)

    assert {:ok, %{de: "Test-E-Mail wurde an ops@example.com gesendet."}, nil} =
             SmtpSettings.test_email(actor, "Ops@Example.com")

    assert_received {:smtp, :verify, nil, _config}
    assert_received {:smtp, :deliver, email, _config}
    assert email.subject == "[MetriOwl] SMTP-Test erfolgreich"
    assert email.to == [{"", "ops@example.com"}]

    assert {:error, %{de: de}, nil} = SmtpSettings.test_email(actor, "nope")
    assert de =~ "gültige Empfänger-E-Mail-Adresse"
  end

  test "only admins can send a test email (role check in the domain, also for the API)", %{tenant: tenant} do
    fake_smtp()
    smtp_fixture(tenant)
    editor = user_fixture(tenant, %{role: "editor"})

    assert {:error, %{en: "Only admins can send a test email."}, nil} =
             SmtpSettings.test_email(actor(tenant, editor), "ops@example.com")

    refute_received {:smtp, _, _, _}
  end

  test "test email reports SMTP failures with a friendly message", %{tenant: tenant, actor: actor} do
    fake_smtp({:error, {:permanent_failure, "535 authentication failed"}})
    smtp_fixture(tenant)

    assert {:error, %{de: "Der SMTP-Server hat die Anmeldung abgelehnt."}, %{}} =
             SmtpSettings.test_email(actor, "a@b.co")
  end
end
