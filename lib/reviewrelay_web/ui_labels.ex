defmodule ReviewRelayWeb.UILabels do
  @moduledoc "German/English labels for stored status values (`src/lib/ui-labels.ts`)."

  import ReviewRelayWeb.I18n, only: [tr: 3]

  @doc "Humanizes an unknown value: `in_progress` → `In progress`."
  def humanize(nil), do: "—"
  def humanize(""), do: "—"

  def humanize(value) do
    case value |> String.replace(~r/[_-]+/, " ") |> String.trim() do
      "" -> "—"
      text -> String.capitalize(String.first(text)) <> String.slice(text, 1..-1//1)
    end
  end

  @review_status_label %{
    "imported" => {"Importiert", "Imported"},
    "new" => {"Neu", "New"},
    "notified" => {"Neu", "New"},
    "draft_ready" => {"Entwurf bereit", "Draft ready"},
    "awaiting_approval" => {"Freigabe offen", "Awaiting approval"},
    "approved" => {"Freigegeben", "Approved"},
    "pending_publish" => {"Veröffentlichung ausstehend", "Publishing pending"},
    "published" => {"Veröffentlicht", "Published"},
    "snoozed" => {"Zurückgestellt", "Snoozed"},
    "ignored" => {"Keine Antwort nötig", "No response needed"},
    "no_reply" => {"Keine Antwort nötig", "No response needed"},
    "failed" => {"Fehlgeschlagen", "Failed"},
    "error" => {"Fehler", "Error"},
    "publish_failed" => {"Veröffentlichung fehlgeschlagen", "Publishing failed"}
  }

  def review_status_label(value, locale) do
    case Map.get(@review_status_label, value || "") do
      {de, en} -> tr(locale, de, en)
      nil -> humanize(value)
    end
  end

  @draft_status_label %{
    "draft" => {"Entwurf", "Draft"},
    "awaiting_approval" => {"Freigabe offen", "Awaiting approval"},
    "approved" => {"Freigegeben", "Approved"},
    "published" => {"Veröffentlicht", "Published"},
    "submitted" => {"An Store übermittelt", "Sent to store"},
    "rejected" => {"Abgelehnt", "Rejected"},
    "consumed" => {"Verwendet", "Used"},
    "manual_input" => {"Manuelle Eingabe", "Manual input"}
  }

  def draft_status_label(value, locale) do
    case Map.get(@draft_status_label, value || "") do
      {de, en} -> tr(locale, de, en)
      nil -> humanize(value)
    end
  end

  @priority_label %{
    "low" => {"Niedrig", "Low"},
    "normal" => {"Normal", "Normal"},
    "high" => {"Hoch", "High"},
    "urgent" => {"Dringend", "Urgent"}
  }

  def priority_label(value, locale) do
    case Map.get(@priority_label, value || "") do
      {de, en} -> tr(locale, de, en)
      nil -> humanize(value)
    end
  end

  @route_label %{
    "general" => {"Allgemein", "General"},
    "support" => {"Support", "Support"},
    "development" => {"Entwicklung", "Development"}
  }

  def route_label(value, locale) do
    case Map.get(@route_label, value || "") do
      {de, en} -> tr(locale, de, en)
      nil -> humanize(value)
    end
  end

  @severity_label %{
    "info" => {"Info", "Info"},
    "warning" => {"Warnung", "Warning"},
    "critical" => {"Kritisch", "Critical"},
    "stable" => {"Stabil", "Stable"},
    "block" => {"Blockierend", "Blocking"}
  }

  def severity_label(value, locale) do
    case Map.get(@severity_label, value || "") do
      {de, en} -> tr(locale, de, en)
      nil -> humanize(value)
    end
  end

  @workflow_state_label %{
    "active" => {"Aktiv", "Active"},
    "inactive" => {"Inaktiv", "Inactive"},
    "enabled" => {"Aktiv", "Enabled"},
    "disabled" => {"Deaktiviert", "Disabled"},
    "open" => {"Offen", "Open"},
    "closed" => {"Geschlossen", "Closed"},
    "pending" => {"Ausstehend", "Pending"},
    "submitted" => {"Übermittelt", "Submitted"},
    "resolved" => {"Erledigt", "Resolved"},
    "fixed" => {"Behoben", "Fixed"},
    "investigating" => {"In Prüfung", "Investigating"},
    "monitoring" => {"Beobachtung", "Monitoring"},
    "considering" => {"In Prüfung", "Considering"},
    "in_progress" => {"In Bearbeitung", "In progress"},
    "requested" => {"Angefragt", "Requested"},
    "planned" => {"Geplant", "Planned"},
    "shipped" => {"Veröffentlicht", "Shipped"},
    "current" => {"Aktuell", "Current"},
    "stale" => {"Veraltet", "Stale"},
    "warning" => {"Warnung", "Warning"},
    "verified" => {"Bestätigt", "Verified"},
    "regression" => {"Problem wieder aufgetreten", "Regression"},
    "acknowledged" => {"Bestätigt", "Acknowledged"},
    "dismissed" => {"Verworfen", "Dismissed"},
    "expired" => {"Abgelaufen", "Expired"},
    "completed" => {"Abgeschlossen", "Completed"},
    "complete" => {"Abgeschlossen", "Complete"},
    "ready" => {"Bereit", "Ready"},
    "running" => {"Läuft", "Running"},
    "clear" => {"Unauffällig", "Clear"},
    "hold" => {"Anhalten", "Hold"},
    "failed" => {"Fehlgeschlagen", "Failed"}
  }

  def workflow_state_label(value, locale) do
    case Map.get(@workflow_state_label, value || "") do
      {de, en} -> tr(locale, de, en)
      nil -> humanize(value)
    end
  end

  @quality_status_label %{
    "pass" => {"Bestanden", "Passed"},
    "warning" => {"Hinweise", "Warnings"},
    "block" => {"Blockiert", "Blocked"}
  }

  def quality_status_label(value, locale) do
    case {value, Map.get(@quality_status_label, value || "")} do
      {_, {de, en}} -> tr(locale, de, en)
      {v, nil} when v in [nil, ""] -> tr(locale, "Nicht geprüft", "Not checked")
      {v, nil} -> humanize(v)
    end
  end

  @spam_state_label %{
    "unchecked" => {"Nicht geprüft", "Not checked"},
    "clean" => {"Unauffällig", "Clean"},
    "spam" => {"Spam", "Spam"},
    "nonsense" => {"Ohne sinnvollen Inhalt", "Nonsense"},
    "abusive" => {"Missbräuchlich", "Abusive"},
    "wrong_app" => {"Falsche App", "Wrong app"},
    "duplicate" => {"Duplikat", "Duplicate"}
  }

  def spam_state_label(value, locale) do
    value = if value in [nil, ""], do: "unchecked", else: value

    case Map.get(@spam_state_label, value || "") do
      {de, en} -> tr(locale, de, en)
      nil -> humanize(value)
    end
  end

  @feedback_status_label %{
    "new" => {"Neu", "New"},
    "triaged" => {"Eingeordnet", "Triaged"},
    "linked" => {"Verknüpft", "Linked"},
    "resolved" => {"Erledigt", "Resolved"},
    "ignored" => {"Ignoriert", "Ignored"}
  }

  def feedback_status_label(value, locale) do
    case Map.get(@feedback_status_label, value || "") do
      {de, en} -> tr(locale, de, en)
      nil -> humanize(value)
    end
  end

  @decision_label %{
    "needs_investigation" => {"Prüfung erforderlich", "Needs investigation"},
    "accepted" => {"Angenommen", "Accepted"},
    "planned" => {"Geplant", "Planned"},
    "rejected" => {"Abgelehnt", "Rejected"},
    "wont_fix" => {"Wird nicht umgesetzt", "Won't fix"}
  }

  def decision_label(value, locale) do
    case Map.get(@decision_label, value || "") do
      {de, en} -> tr(locale, de, en)
      nil -> humanize(value)
    end
  end
end
