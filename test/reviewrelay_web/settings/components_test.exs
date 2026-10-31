defmodule ReviewRelayWeb.Settings.ComponentsTest do
  # Onboarding/settings components (SetupCard.tsx, WelcomeCard.tsx, copy.ts, labels.ts, CopyButton.tsx).
  use ReviewRelay.DataCase, async: false

  import Phoenix.LiveViewTest
  import ReviewRelay.SettingsFixtures
  alias ReviewRelayWeb.{OnboardingCopy, SettingsComponents, SettingsLabels}

  setup do
    Gettext.put_locale(ReviewRelayWeb.Gettext, "de")
    :ok
  end

  test "setup card and strip render progress, next step and checklist (German by default)" do
    t = TestTenants.a()
    summary = ReviewRelay.Onboarding.summary(t.id, TestTenants.admin(t).id)

    card = render_component(&SettingsComponents.setup_card/1, summary: summary)
    assert card =~ "onbCard"
    assert card =~ "Einrichtung fortsetzen"
    assert card =~ "Noch 3 Pflichtschritte"
    assert card =~ "Store verbinden"
    assert card =~ ~s(aria-valuenow="0")

    strip = render_component(&SettingsComponents.setup_strip/1, summary: summary)
    assert strip =~ "0 von 8 Schritten erledigt"
    assert strip =~ "Fortsetzen"

    bar = render_component(&SettingsComponents.setup_return_bar/1, summary: summary)
    assert bar =~ "/onboarding#next"
    assert render_component(&SettingsComponents.setup_return_bar/1, summary: nil) == ""
    _ = admin_actor(t)
  end

  test "welcome card differs for editors and viewers and pushes welcome_dismiss" do
    editor = render_component(&SettingsComponents.welcome_card/1, name: "Eva", role: "editor", secured: false)
    assert editor =~ "Willkommen im Team, Eva"
    assert editor =~ "Fokusmodus"
    assert editor =~ ~s(phx-click="welcome_dismiss")
    assert editor =~ "/security"

    viewer =
      render_component(&SettingsComponents.welcome_card/1,
        name: "Vic",
        role: "viewer",
        secured: true,
        has_apps: false,
        tenant_has_apps: false
      )

    assert viewer =~ "Auswertung &amp; Insights"
    assert viewer =~ "Es ist noch kein Store verbunden"
    refute viewer =~ ~s(href="/security")
  end

  test "copy button carries the text for the CopyButton hook" do
    html =
      render_component(&SettingsComponents.copy_button/1,
        id: "c1",
        text: "https://x/login",
        label: "Kopieren",
        copied_label: "Kopiert",
        failed_label: "Fehler"
      )

    assert html =~ ~s(phx-hook="CopyButton")
    assert html =~ ~s(data-text="https://x/login")
    assert html =~ ~s(id="c1-status")
  end

  test "copy.ts: poll interval labels and step copy" do
    assert OnboardingCopy.poll_interval_label(300) == "alle 5 Minuten"
    assert OnboardingCopy.poll_interval_label(60) == "jede Minute"
    assert OnboardingCopy.poll_interval_label(3600) == "jede Stunde"
    assert OnboardingCopy.poll_interval_label(7200) == "alle 2 Stunden"
    assert OnboardingCopy.poll_interval_label(90) == "alle 90 Sekunden"
    assert map_size(OnboardingCopy.step_copy()) == 8
    assert OnboardingCopy.status_label("skipped") == "Übersprungen"

    Gettext.put_locale(ReviewRelayWeb.Gettext, "en")
    assert OnboardingCopy.poll_interval_label(300) == "every 5 minutes"
  end

  test "labels.ts" do
    assert SettingsLabels.role_label("admin") == "Admin"
    assert SettingsLabels.role_label("editor") == "Bearbeiter"
    assert SettingsLabels.drill_label("passed") == "Bestanden"
    assert SettingsLabels.provider_label("statuspage") == "Statuspage.io"
    assert SettingsLabels.provider_label("generic") == "Kompatible Quelle"
    assert SettingsLabels.scope_label("reviews:read") == "Reviews lesen"
    assert SettingsLabels.safe_list(~s(["a", 1])) == ["a", "1"]
    assert SettingsLabels.safe_list("nope") == []
  end
end
