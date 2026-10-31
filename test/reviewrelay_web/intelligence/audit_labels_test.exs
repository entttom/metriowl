defmodule ReviewRelayWeb.Intelligence.AuditLabelsTest do
  use ExUnit.Case, async: true

  alias ReviewRelayWeb.AuditLabels

  test "known events, entity fallback and categories (event-labels.ts)" do
    assert AuditLabels.event_label("user.login", "de") == "Anmeldung"
    assert AuditLabels.event_label("user.login", "en") == "Sign in"
    assert AuditLabels.event_label("review.triaged", "en") == "Review triaged automatically"
    assert AuditLabels.event_label("known_issue.something_new", "de") == "Bekanntes Problem · Something new"
    assert AuditLabels.event_label("lonely_event", "en") == "Lonely event"
    assert AuditLabels.entity_label("evidence_pack", "de") == "Evidenzpaket"
    assert AuditLabels.entity_label("cross_app_signal", "en") == "Cross-app pattern"
    assert AuditLabels.entity_label("some_type", "en") == "Some type"
    assert AuditLabels.entity_label(nil, "en") == "—"
    assert AuditLabels.event_category("incident.detected") == "intelligence"
    assert AuditLabels.event_category("review.web_published") == "reviews"
    assert AuditLabels.event_category("user.login") == "account"
    assert AuditLabels.event_category("backup.run") == "system"
    assert AuditLabels.event_category("webhook.saved") == "settings"
  end
end
