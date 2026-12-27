defmodule MetriOwl.AI.PrivacyTest do
  # The TS app had no privacy tests; these cases are written from src/lib/ai-privacy.ts (every rule toggled).
  use MetriOwl.DataCase, async: true

  import MetriOwl.Fixtures.AI

  alias MetriOwl.AI.Privacy

  @all_off %{
    enabled: true,
    redact_email: false,
    redact_phone: false,
    redact_order_ids: false,
    redact_account_ids: false,
    custom_patterns: nil
  }

  defp redact(settings, text), do: Privacy.redact_with(Map.merge(@all_off, settings), text)

  test "without a settings row the text is unchanged" do
    tenant = TestTenants.a()
    # tenant schemas start without an ai_privacy_settings row
    assert Privacy.redact(tenant.id, "mail me: a@b.example") == %{text: "mail me: a@b.example", redactions: []}
  end

  test "disabled filter or empty input leaves the text unchanged" do
    assert redact(%{enabled: false, redact_email: true}, "a@b.example").text == "a@b.example"
    assert redact(%{redact_email: true}, "") == %{text: "", redactions: []}
    assert redact(%{redact_email: true}, nil) == %{text: nil, redactions: []}
  end

  test "email rule" do
    result = redact(%{redact_email: true}, "Write to Max.Mustermann@Example.COM or x_y@test.at, thanks")
    assert result.text == "Write to [EMAIL] or [EMAIL], thanks"
    assert result.redactions == [%{type: "email", count: 2}]
    assert redact(%{}, "Max@example.com").text == "Max@example.com"
  end

  test "email rule masks the full internationalized address and preserves surrounding punctuation" do
    result = redact(%{redact_email: true}, "An (jürgen@beispiel.example), ju\u0308rgen@büro.example und Hilfe@büro.测试.")
    assert result.text == "An ([EMAIL]), [EMAIL] und [EMAIL]."
    assert result.redactions == [%{type: "email", count: 3}]
    assert redact(%{redact_email: true}, "Grüße an @team!").text == "Grüße an @team!"
  end

  test "phone rule" do
    result = redact(%{redact_phone: true}, "Ruf an: +43 664 123 45 67 oder (0664) 1234567. Version 4.2.1 ok")
    assert result.text == "Ruf an: [PHONE] oder ([PHONE]. Version 4.2.1 ok"
    assert result.redactions == [%{type: "phone", count: 2}]
    # digits glued to letters are not phone numbers
    assert redact(%{redact_phone: true}, "build a1234567890b").text == "build a1234567890b"
    assert redact(%{}, "+43 664 1234567").text == "+43 664 1234567"
  end

  test "order id rule" do
    result = redact(%{redact_order_ids: true}, "Bestellung #AB-12345 und Invoice: 99887766, ticket x1")
    assert result.text == "[ORDER_ID] und [ORDER_ID], ticket x1"
    assert result.redactions == [%{type: "order_id", count: 2}]
    assert redact(%{}, "order AB12345").text == "order AB12345"
  end

  test "account id rule" do
    result = redact(%{redact_account_ids: true}, "Mein Konto 12345678, customer id: ZX-9981, user ab")
    assert result.text == "Mein [ACCOUNT_ID], [ACCOUNT_ID], user ab"
    assert result.redactions == [%{type: "account_id", count: 2}]
    assert redact(%{}, "Konto 12345678").text == "Konto 12345678"
  end

  test "custom patterns: case-insensitive, invalid ones ignored, at most 30 lines" do
    result = redact(%{custom_patterns: "geheim\\d+\n(unclosed\n\r\nVIP-[a-z]+"}, "Code GEHEIM42 für vip-gold")
    assert result.text == "Code [REDACTED] für [REDACTED]"
    assert result.redactions == [%{type: "custom", count: 1}, %{type: "custom", count: 1}]

    many = Enum.map_join(1..31, "\n", &"tok#{&1}x")
    text = Enum.map_join(1..31, " ", &"tok#{&1}x")
    redacted = redact(%{custom_patterns: many}, text).text
    assert redacted =~ "tok31x"
    refute redacted =~ "tok30x"
  end

  test "rules run in order email, phone, order, account, custom and keep unicode intact" do
    settings = %{
      redact_email: true,
      redact_phone: true,
      redact_order_ids: true,
      redact_account_ids: true,
      custom_patterns: "Grüße"
    }

    # The entire email address is masked; the phone rule (applied before the order rule) already takes "2024-001".
    result = redact(settings, "Grüße von jürgen@example.com, Tel 0664 1234567, Rechnung R-2024-001, Kunde K-77777 ✓")
    assert result.text == "[REDACTED] von [EMAIL], Tel [PHONE], Rechnung R-[PHONE], [ACCOUNT_ID] ✓"
    assert String.valid?(result.text)
    assert Enum.map(result.redactions, & &1.type) == ["email", "phone", "account_id", "custom"]
  end

  test "settings row drives redact/2 and redact_parts/2" do
    tenant = TestTenants.a()
    privacy(tenant)
    assert Privacy.redact_text(tenant.id, "a@b.example") == "[EMAIL]"
    assert Privacy.redact_parts(tenant.id, ["a@b.example", nil, ""]) == ["[EMAIL]", nil, ""]
    privacy(tenant, %{redact_email: false})
    assert Privacy.redact_text(tenant.id, "a@b.example") == "a@b.example"
  end

  test "privacy_save as admin stores every flag and audits; editors are forbidden" do
    tenant = TestTenants.a()
    admin = TestTenants.admin(tenant)

    assert :ok =
             Privacy.save(actor(tenant, admin), %{
               "enabled" => "1",
               "redactEmail" => "on",
               "customPatterns" => "  foo\nbar  "
             })

    settings = Privacy.settings(tenant.id)
    assert settings.enabled
    assert settings.redact_email
    refute settings.redact_phone
    refute settings.redact_order_ids
    refute settings.redact_account_ids
    assert settings.custom_patterns == "foo\nbar"

    assert :ok = Privacy.save(actor(tenant, admin), %{})
    refute Privacy.settings(tenant.id).enabled
    assert Privacy.settings(tenant.id).custom_patterns == nil

    assert [_, _] = audit_events(tenant, "ai.privacy_settings_updated")

    editor = user_fixture(tenant, %{role: "editor"})
    assert {:error, %Ash.Error.Forbidden{}} = Privacy.save(actor(tenant, editor), %{"enabled" => "1"})
  end
end
