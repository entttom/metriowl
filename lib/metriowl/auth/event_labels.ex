defmodule MetriOwl.Auth.EventLabels do
  @moduledoc "German/English labels and categories of audit-log events (`src/components/insights/event-labels.ts`)."

  @events %{
    "user.bootstrap_created" => {"Erster Administrator angelegt", "First administrator created"},
    "user.login" => {"Anmeldung", "Sign in"},
    "user.passkey_login" => {"Anmeldung mit Passkey", "Signed in with passkey"},
    "user.oidc_login" => {"Anmeldung über SSO", "Signed in via SSO"},
    "user.oidc_provisioned" => {"Benutzer über SSO angelegt", "User provisioned via SSO"},
    "user.oidc_identity_linked" => {"SSO-Identität verknüpft", "SSO identity linked"},
    "user.created" => {"Benutzer angelegt", "User created"},
    "user.updated" => {"Benutzer geändert", "User updated"},
    "user.access_reset_by_server" =>
      {"Zugang vom Server-Admin wiederhergestellt", "Access restored by the server admin"},
    "user.telegram_link_updated" => {"Telegram-Verknüpfung geändert", "Telegram link updated"},
    "user.mfa_setup_started" => {"Zwei-Faktor-Einrichtung gestartet", "Two-factor setup started"},
    "user.mfa_enabled" => {"Zwei-Faktor-Anmeldung aktiviert", "Two-factor sign-in enabled"},
    "user.mfa_disabled" => {"Zwei-Faktor-Anmeldung deaktiviert", "Two-factor sign-in disabled"},
    "user.passkey_registered" => {"Passkey registriert", "Passkey registered"},
    "user.passkey_deleted" => {"Passkey entfernt", "Passkey removed"},
    "api_token.created" => {"API-Token erstellt", "API token created"},
    "reviews.poll_requested" => {"Store-Abruf über die API angestoßen", "Store poll requested via the API"},
    "api_permissions.updated" => {"API-Berechtigungsmatrix geändert", "API permission matrix changed"},
    "security.step_up_credential" =>
      {"Kritische Aktion mit bestätigtem API-Zugang", "Critical action with a confirmed API credential"},
    "api_token.revoked" => {"API-Token widerrufen", "API token revoked"},
    "oauth_app.connected" => {"KI-App verbunden", "AI app connected"},
    "oauth_app.denied" => {"Verbinden einer KI-App abgelehnt", "AI app connection declined"},
    "oauth_app.disconnected" => {"KI-App getrennt", "AI app disconnected"},
    "oauth_app.revoked" => {"KI-App automatisch getrennt", "AI app disconnected automatically"},
    "oauth_app.refresh_reuse" => {"KI-App getrennt: Token erneut verwendet", "AI app disconnected: token reused"},
    "oauth_settings.updated" => {"KI-Apps (MCP) ein- oder ausgeschaltet", "AI apps (MCP) switched on or off"},
    "oidc.settings_updated" => {"SSO-Einstellungen geändert", "SSO settings updated"},
    "tenant.created" => {"Arbeitsbereich angelegt", "Workspace created"},
    "tenant.enabled" => {"Arbeitsbereich aktiviert", "Workspace enabled"},
    "tenant.disabled" => {"Arbeitsbereich deaktiviert", "Workspace disabled"},
    "review.created" => {"Review importiert", "Review imported"},
    "review.google_play_imported" => {"Google-Play-Review importiert", "Google Play review imported"},
    "review.updated_by_reviewer" => {"Review vom Kunden geändert", "Review edited by customer"},
    "review.rating_changed" => {"Bewertung geändert", "Rating changed"},
    "review.ai_enriched" => {"Review mit KI angereichert", "Review enriched with AI"},
    "review.ai_enrichment_failed" => {"KI-Anreicherung fehlgeschlagen", "AI enrichment failed"},
    "review.triaged" => {"Review automatisch eingeordnet", "Review triaged automatically"},
    "review.severity_escalated" => {"Dringlichkeit erhöht", "Severity escalated"},
    "review.spam_state_changed" => {"Spam-Status geändert", "Spam status changed"},
    "review.web_ai_draft_created" => {"KI-Entwurf im Web erstellt", "AI draft created on web"},
    "review.web_ai_draft_deleted" => {"KI-Entwurf gelöscht", "AI draft deleted"},
    "review.web_manual_draft_created" => {"Manueller Entwurf im Web erstellt", "Manual draft created on web"},
    "review.offline_manual_draft_synced" => {"Offline-Entwurf synchronisiert", "Offline draft synchronized"},
    "review.offline_note_synced" => {"Offline-Notiz synchronisiert", "Offline note synchronized"},
    "review.template_draft_created" => {"Entwurf aus Antwortvorlage erstellt", "Draft created from response template"},
    "review.detail_request_drafted" => {"Rückfrage-Entwurf erstellt", "Follow-up question drafted"},
    "review.collaboration_ai_draft" =>
      {"KI-Entwurf aus Slack/Teams angefordert", "AI draft requested from Slack/Teams"},
    "review.collaboration_notified" => {"Review an Slack/Teams gesendet", "Review sent to Slack/Teams"},
    "review.collaboration_published" =>
      {"Antwort aus Slack/Teams veröffentlicht", "Response published from Slack/Teams"},
    "review.quality_gate_checked" => {"Qualitätsprüfung durchgeführt", "Quality check run"},
    "review.quality_gate_overridden" => {"Qualitätsprüfung übersteuert", "Quality check overridden"},
    "review.web_published" => {"Antwort im Web an den Store gesendet", "Response sent to the store from web"},
    "review.api_published" => {"Antwort über die API veröffentlicht", "Response published via API"},
    "review.api_publish_failed" => {"Veröffentlichung über die API fehlgeschlagen", "Publishing via API failed"},
    "review.publish_reconciled" => {"Veröffentlichungsstatus abgeglichen", "Publishing status reconciled"},
    "review.approval_requested" => {"Admin-Freigabe angefordert", "Admin approval requested"},
    "review.publish_failed" => {"Veröffentlichung fehlgeschlagen", "Publishing failed"},
    "review.draft_created" => {"KI-Entwurf über Telegram erstellt", "AI draft created via Telegram"},
    "review.manual_draft_created" => {"Manueller Entwurf über Telegram erstellt", "Manual draft created via Telegram"},
    "review.submitted" => {"Antwort über Telegram an den Store gesendet", "Response sent to the store via Telegram"},
    "review.notified" => {"Review an Telegram gesendet", "Review sent to Telegram"},
    "review.snoozed" => {"Review zurückgestellt", "Review snoozed"},
    "review.snooze_expired" => {"Zurückstellung abgelaufen", "Snooze expired"},
    "review.assigned" => {"Review zugewiesen", "Review assigned"},
    "review.unassigned" => {"Review-Zuweisung aufgehoben", "Review assignment removed"},
    "review.note_added" => {"Interne Notiz hinzugefügt", "Internal note added"},
    "review.reopened" => {"Review wieder geöffnet", "Review reopened"},
    "review.label_added" => {"Label hinzugefügt", "Label added"},
    "review.label_removed" => {"Label entfernt", "Label removed"},
    "review.labels_ai_classified" => {"Review mit KI klassifiziert", "Review classified with AI"},
    "review.labels_auto_classified" => {"Review automatisch klassifiziert", "Review automatically classified"},
    "review.labels_auto_classification_failed" =>
      {"Automatische Klassifizierung fehlgeschlagen", "Automatic classification failed"},
    "review.sla_warning" => {"SLA-Warnung ausgelöst", "SLA warning triggered"},
    "review.sla_breached" => {"SLA-Frist überschritten", "SLA breached"},
    "review.escalated" => {"Review an Support/Entwicklung eskaliert", "Review escalated to support/development"},
    "review.escalation_resolved" => {"Review-Eskalation erledigt", "Review escalation resolved"},
    "review.external_issue_created" => {"Entwicklungs-Ticket erstellt", "Development issue created"},
    "review.support_handoff_created" => {"Support-Übergabe erstellt", "Support handoff created"},
    "review.support_ticket_created" => {"Support-Ticket erstellt", "Support ticket created"},
    "support_integration.created" => {"Support-Integration angelegt", "Support integration created"},
    "support_integration.updated" => {"Support-Integration geändert", "Support integration updated"},
    "support_integration.deleted" => {"Support-Integration gelöscht", "Support integration deleted"},
    "review.issue_created" => {"Issue angelegt", "Issue created"},
    "review.inbox_zero_action" => {"Aktion im Fokusmodus", "Focus mode action"},
    "review.priority_set" => {"Priorität gesetzt", "Priority set"},
    "review.style_learning_processed" => {"Antwortstil gelernt", "Response style learned"},
    "reviews.exported" => {"Reviews exportiert", "Reviews exported"},
    "review_view.created" => {"Gespeicherte Ansicht angelegt", "Saved view created"},
    "review_view.deleted" => {"Gespeicherte Ansicht gelöscht", "Saved view deleted"},
    "style_suggestion.decided" => {"Stilvorschlag entschieden", "Style suggestion decided"},
    "template.created" => {"Antwortvorlage angelegt", "Response template created"},
    "template.updated" => {"Antwortvorlage geändert", "Response template updated"},
    "label.created" => {"Review-Label angelegt", "Review label created"},
    "label.updated" => {"Review-Label geändert", "Review label updated"},
    "app.settings_updated" => {"App-Einstellungen geändert", "App settings updated"},
    "app.google_play_updated" => {"Google-Play-Einstellungen geändert", "Google Play settings updated"},
    "app.android_created" => {"Android-App angelegt", "Android app added"},
    "app.app_store_linked" => {"App-Store-Eintrag verknüpft", "App Store listing linked"},
    "app.metadata_expectations_updated" => {"Store-Erwartungen geändert", "Store expectations updated"},
    "app.merged" => {"Apps zusammengeführt", "Apps merged"},
    "app.repository_added" => {"GitHub-Repository hinzugefügt", "GitHub repository added"},
    "app.repository_updated" => {"GitHub-Repository geändert", "GitHub repository updated"},
    "app.repository_removed" => {"GitHub-Repository entfernt", "GitHub repository removed"},
    "appstore.connection_created" => {"App-Store-Konto angelegt", "App Store account created"},
    "appstore.connection_updated" => {"App-Store-Konto geändert", "App Store account updated"},
    "appstore.connection_deleted" => {"App-Store-Konto gelöscht", "App Store account deleted"},
    "google_play.connection_created" => {"Google-Play-Konto angelegt", "Google Play account created"},
    "google_play.connection_updated" => {"Google-Play-Konto geändert", "Google Play account updated"},
    "google_play.connection_deleted" => {"Google-Play-Konto gelöscht", "Google Play account deleted"},
    "onboarding.step_skipped" => {"Einrichtungsschritt übersprungen", "Setup step skipped"},
    "onboarding.step_resumed" => {"Einrichtungsschritt wieder aufgenommen", "Setup step resumed"},
    "onboarding.dismissed" => {"Einrichtung ausgeblendet", "Setup dismissed"},
    "onboarding.restored" => {"Einrichtung wieder eingeblendet", "Setup restored"},
    "appstore.apps_synced" => {"Apps synchronisiert", "Apps synchronized"},
    "appstore.review_versions_mapped" => {"App-Versionen zu Reviews zugeordnet", "Mapped app versions to reviews"},
    "approval_policy.created" => {"Freigaberegel angelegt", "Approval policy created"},
    "approval_policy.updated" => {"Freigaberegel geändert", "Approval policy updated"},
    "approval_policy.deleted" => {"Freigaberegel gelöscht", "Approval policy deleted"},
    "webhook.created" => {"Webhook angelegt", "Webhook created"},
    "webhook.updated" => {"Webhook geändert", "Webhook updated"},
    "webhook.deleted" => {"Webhook gelöscht", "Webhook deleted"},
    "github_app.disconnected" => {"GitHub App getrennt", "GitHub App disconnected"},
    "github_app.connected" => {"GitHub App verbunden", "GitHub App connected"},
    "settings.github_webhook_configured" => {"GitHub-Webhook eingerichtet", "GitHub webhook set up"},
    "settings.github_client_secret_saved" =>
      {"Client-Secret der GitHub App gespeichert", "GitHub App client secret saved"},
    "settings.github_account_connected" => {"Eigenes GitHub-Konto verbunden", "Own GitHub account connected"},
    "settings.github_account_disconnected" => {"Eigenes GitHub-Konto getrennt", "Own GitHub account disconnected"},
    "collaboration.channel_saved" => {"Slack-/Teams-Kanal gespeichert", "Slack/Teams channel saved"},
    # Security review finding 8 (not in the TS app).
    "collaboration.channel_deleted" => {"Slack-/Teams-Kanal gelöscht", "Slack/Teams channel deleted"},
    "collaboration.user_linked" => {"Slack-/Teams-Benutzer verknüpft", "Slack/Teams user linked"},
    "user.login_failed" => {"Anmeldung fehlgeschlagen", "Sign-in failed"},
    "user.mfa_failed" => {"2FA-Code falsch", "Wrong 2FA code"},
    "user.logout" => {"Abmeldung", "Sign out"},
    "user.step_up_succeeded" => {"Erneute Bestätigung erfolgreich", "Re-confirmation succeeded"},
    "user.step_up_failed" => {"Erneute Bestätigung fehlgeschlagen", "Re-confirmation failed"},
    "user.step_up_blocked" => {"Erneute Bestätigung gesperrt", "Re-confirmation locked"},
    "telegram.bot_created" => {"Telegram-Bot angelegt", "Telegram bot created"},
    "telegram.bot_updated" => {"Telegram-Bot geändert", "Telegram bot updated"},
    "telegram.bot_deleted" => {"Telegram-Bot gelöscht", "Telegram bot deleted"},
    "telegram.target_created" => {"Telegram-Ziel angelegt", "Telegram target created"},
    "telegram.target_updated" => {"Telegram-Ziel geändert", "Telegram target updated"},
    "telegram.target_deleted" => {"Telegram-Ziel gelöscht", "Telegram target deleted"},
    "telegram.target_test_sent" => {"Telegram-Testnachricht gesendet", "Telegram test message sent"},
    "telegram.authorization_denied" =>
      {"Telegram-Aktion wegen Berechtigung abgelehnt", "Telegram action denied by permissions"},
    "openai.settings_updated" => {"OpenAI-Einstellungen geändert", "OpenAI settings updated"},
    "ai.privacy_settings_updated" => {"KI-Datenschutzeinstellungen geändert", "AI privacy settings updated"},
    "ai.model_price_saved" => {"KI-Modellpreis gespeichert", "AI model price saved"},
    "notifications.preferences_updated" =>
      {"Benachrichtigungseinstellungen geändert", "Notification preferences updated"},
    "notifications.preset_applied" => {"Benachrichtigungs-Voreinstellung übernommen", "Notification preset applied"},
    "notifications.smtp_updated" => {"SMTP-Einstellungen geändert", "SMTP settings updated"},
    "notifications.smtp_test_sent" => {"SMTP-Testmail gesendet", "SMTP test email sent"},
    "notifications.digest_sent" => {"Tages-Digest gesendet", "Daily digest sent"},
    "push.keys_generated" => {"Browser-Push neu eingerichtet", "Browser push reconfigured"},
    "push.settings_updated" => {"Browser-Push-Einstellungen geändert", "Browser push settings updated"},
    "push.subscription_created" => {"Browser oder Gerät für Push registriert", "Browser or device registered for push"},
    "push.subscription_removed" => {"Push für Browser oder Gerät deaktiviert", "Push disabled for browser or device"},
    "device.signed_in" => {"Gerät mit der MetriOwl-App angemeldet", "Device signed in with the MetriOwl app"},
    "device.signed_out" => {"Gerät abgemeldet", "Device signed out"},
    "device.removed" => {"Gerät entfernt", "Device removed"},
    "mobile_apps.updated" => {"Mobile Apps ein- oder ausgeschaltet", "Mobile apps turned on or off"},
    "backup.database_downloaded" => {"Sicherung heruntergeladen", "Backup downloaded"},
    "backup.restore_drill_passed" => {"Wiederherstellungstest erfolgreich", "Restore test passed"},
    "backup.restore_drill_failed" => {"Wiederherstellungstest fehlgeschlagen", "Restore test failed"},
    "backup.external_settings_saved" => {"Externe Sicherung eingerichtet", "External backup settings saved"},
    "debug.push_test" => {"Browser-Push getestet", "Browser push tested"},
    "debug.appstore_test_completed" => {"App-Store-Verbindung getestet", "App Store connection tested"},
    "debug.openai_test_completed" => {"OpenAI-Verbindung getestet", "OpenAI connection tested"},
    "debug.review_poll_completed" => {"Review-Abruf manuell ausgeführt", "Review poll run manually"},
    "debug.review_poll_queued" => {"Review-Abruf angestoßen", "Review poll requested"},
    "debug.release_notes_synced" => {"Release Notes manuell synchronisiert", "Release notes synced manually"},
    "debug.processing_run" => {"Verarbeitung manuell ausgeführt", "Processing run manually"},
    "debug.telegram_callback_received" => {"Telegram-Callback empfangen", "Telegram callback received"},
    "debug.telegram_openai_test_completed" => {"Telegram-KI-Test ausgeführt", "Telegram AI test run"},
    "debug.telegram_test_sent" => {"Telegram-Testnachricht gesendet", "Telegram test message sent"},
    "debug.transcription_test_completed" => {"Transkription getestet", "Transcription tested"},
    "analytics.trend_alert" => {"Trendwarnung ausgelöst", "Trend alert triggered"},
    "incident.created" => {"Incident angelegt", "Incident created"},
    "incident.detected" => {"Incident erkannt", "Incident detected"},
    "incident.status_changed" => {"Incident-Status geändert", "Incident status changed"},
    "incident.promoted_to_known_issue" =>
      {"Incident als bekanntes Problem übernommen", "Incident promoted to known issue"},
    "incident.regression_detected" => {"Regression erkannt", "Regression detected"},
    "incident.adaptive_threshold_state" => {"Erkennungsschwelle angepasst", "Detection threshold adjusted"},
    "incident.github_issue_created" => {"GitHub-Issue zum Incident erstellt", "GitHub issue created for incident"},
    "incident.github_state_changed" => {"GitHub-Status des Incidents geändert", "Incident GitHub state changed"},
    "known_issue.created" => {"Bekanntes Problem angelegt", "Known issue created"},
    "known_issue.updated" => {"Bekanntes Problem geändert", "Known issue updated"},
    "known_issue.fixed" => {"Bekanntes Problem behoben", "Known issue fixed"},
    "known_issue.fix_regression_detected" => {"Problem trotz Fix erneut gemeldet", "Issue reported again after fix"},
    "known_issue.app_linked" => {"Bekanntes Problem mit App verknüpft", "Known issue linked to app"},
    "known_issue.app_unlinked" => {"App-Verknüpfung entfernt", "App link removed"},
    "known_issue.github_issue_created" =>
      {"GitHub-Issue zum bekannten Problem erstellt", "GitHub issue created for known issue"},
    "known_issue.github_state_changed" =>
      {"GitHub-Status des bekannten Problems geändert", "Known issue GitHub state changed"},
    "feature_request.detected" => {"Feature-Anfrage erkannt", "Feature request detected"},
    "feature_request.updated" => {"Feature-Anfrage geändert", "Feature request updated"},
    "feature_request.threshold_reached" =>
      {"Feature-Anfrage hat Schwelle erreicht", "Feature request reached threshold"},
    "feature_request.roadmap_updated" => {"Roadmap-Zuordnung geändert", "Roadmap link updated"},
    "feature_request.github_issue_created" =>
      {"GitHub-Issue zur Feature-Anfrage erstellt", "GitHub issue created for feature request"},
    "feature_request.github_state_changed" =>
      {"GitHub-Status der Feature-Anfrage geändert", "Feature request GitHub state changed"},
    "followup_campaign.created" => {"Follow-up-Kampagne vorbereitet", "Follow-up campaign prepared"},
    "triage_rule.created" => {"Triage-Regel angelegt", "Triage rule created"},
    "triage_rule.updated" => {"Triage-Regel geändert", "Triage rule updated"},
    "triage_rule.deleted" => {"Triage-Regel gelöscht", "Triage rule deleted"},
    "product_decision.recorded" => {"Produktentscheidung festgehalten", "Product decision recorded"},
    "evidence_pack.generated" => {"Evidenzpaket erstellt", "Evidence pack generated"},
    "release_watchlist.created" => {"Release-Watchlist angelegt", "Release watchlist created"},
    "release_watchlist.updated" => {"Release-Watchlist geändert", "Release watchlist updated"},
    "release_watchlist.deleted" => {"Release-Watchlist gelöscht", "Release watchlist deleted"},
    "release_gate.acknowledged" => {"Release-Gate bestätigt", "Release gate acknowledged"},
    "outage_mode.started" => {"Störungsmodus aktiviert", "Outage mode enabled"},
    "outage_mode.ended" => {"Störungsmodus beendet", "Outage mode ended"},
    "policy_guardrails.updated" => {"Inhaltliche Schutzregeln geändert", "Content guardrails updated"},
    "competitor.created" => {"Wettbewerber hinzugefügt", "Competitor added"},
    "competitor.updated" => {"Wettbewerber geändert", "Competitor updated"},
    "competitor.deleted" => {"Wettbewerber gelöscht", "Competitor deleted"},
    "knowledge.fact_saved" => {"Fakt in Wissensbasis gespeichert", "Knowledge fact saved"},
    "intelligence.anomaly_acknowledged" => {"Anomalie zur Kenntnis genommen", "Anomaly acknowledged"},
    "intelligence.analyst_refresh" => {"Produktanalyse aktualisiert", "Product analysis refreshed"},
    "executive_brief.delivered" => {"Management-Kurzbericht versendet", "Executive brief delivered"},
    "board_pack.delivered" => {"Board-Bericht versendet", "Board pack delivered"},
    "feedback_source.created" => {"Feedback-Quelle angelegt", "Feedback source created"},
    "feedback_source.updated" => {"Feedback-Quelle geändert", "Feedback source updated"},
    "feedback_source.deleted" => {"Feedback-Quelle gelöscht", "Feedback source deleted"},
    "feedback_item.created" => {"Feedback erfasst", "Feedback recorded"},
    "feedback_item.status_changed" => {"Feedback-Status geändert", "Feedback status changed"},
    "feedback_item.linked" => {"Feedback verknüpft", "Feedback linked"},
    "operations.brand_rule_saved" => {"Markenregel gespeichert", "Brand rule saved"},
    "operations.brand_rule_deleted" => {"Markenregel gelöscht", "Brand rule deleted"},
    "operations.issue_integration_saved" => {"Ticket-Integration gespeichert", "Issue integration saved"},
    "operations.service_status_saved" => {"Statusquelle gespeichert", "Status source saved"},
    "operations.telemetry_saved" => {"Telemetrie-Integration gespeichert", "Telemetry integration saved"},
    "sales.financial_access_granted" => {"Zugriff auf Finanzdaten erteilt", "Access to financial data granted"},
    "sales.financial_access_revoked" => {"Zugriff auf Finanzdaten entzogen", "Access to financial data revoked"},
    "sales.alert_rule_saved" => {"Umsatz-Alarmregel gespeichert", "Sales alert rule saved"},
    "sales.alert_notified" => {"Umsatz-Hinweis gesendet", "Sales alert sent"},
    "sales.alert_summarized" => {"Umsatz-Hinweis zusammengefasst", "Sales alert summarized"},
    "sales.alert_unaddressed" => {"Umsatz-Hinweis ohne Empfänger", "Sales alert without recipients"},
    "sales.report_delivered" => {"Verkaufsbericht zugestellt", "Sales report announced"},
    "sales.source_connected" => {"Verkaufsdatenquelle verbunden", "Sales data source connected"},
    "sales.source_updated" => {"Verkaufsdatenquelle geändert", "Sales data source updated"},
    "sales.source_disconnected" => {"Verkaufsdatenquelle getrennt", "Sales data source disconnected"},
    "sales.source_purged" => {"Verkaufsdatenquelle samt Daten gelöscht", "Sales data source and its data deleted"},
    "sales.source_access_checked" => {"Zugriff der Verkaufsdatenquelle geprüft", "Sales data source access checked"},
    "sales.source_resync_requested" => {"Neuabruf der Verkaufsdaten angefordert", "Sales data re-import requested"},
    "sales.sync_requested" => {"Abruf der Verkaufsdaten angefordert", "Sales data import requested"},
    "sales.source_analytics_requested" => {"Analytics-Berichte angefordert", "Analytics reports requested"},
    "sales.analytics_requested" => {"Analytics-Berichte angefordert", "Analytics reports requested"},
    "sales.access_checked" => {"Zugriff der Verkaufsdatenquelle geprüft", "Sales data source access checked"},
    "sales.resync_requested" => {"Neuabruf der Verkaufsdaten angefordert", "Sales data re-import requested"},
    "sales.ai_summary_created" => {"KI-Erklärung zu Verkaufsdaten erstellt", "AI explanation of sales data created"},
    "aso.analysis_run" => {"ASO-Analyse ausgeführt", "ASO analysis run"},
    "aso.keyword_status_set" => {"Status einer Keyword-Idee geändert", "Keyword idea status changed"},
    "aso.keywords_generated" => {"Keyword-Ideen erzeugt", "Keyword ideas generated"},
    "aso.listings_synced" => {"Store-Einträge abgerufen", "Store listings fetched"},
    "aso.localization_suggested" => {"Lokalisierung vorgeschlagen", "Localization suggested"},
    "aso.suggestions_generated" => {"ASO-Vorschläge erzeugt", "ASO suggestions generated"},
    "sales.insight_acknowledged" => {"Umsatz-Insight bestätigt", "Sales insight acknowledged"},
    "sales.insight_resolved" => {"Umsatz-Insight erledigt", "Sales insight resolved"},
    "sales.exported" => {"Verkaufsdaten exportiert", "Sales data exported"},
    "sales.dashboard_template_published" => {"Dashboard-Vorlage veröffentlicht", "Dashboard template published"},
    "sales.dashboard_template_deleted" => {"Dashboard-Vorlage gelöscht", "Dashboard template deleted"},
    "sales.home_template_published" => {"Übersicht-Vorlage veröffentlicht", "Overview template published"},
    "sales.home_template_deleted" => {"Übersicht-Vorlage gelöscht", "Overview template deleted"},
    "sales.home_template_default" =>
      {"Standard-Übersicht für neue Mitglieder geändert", "Default overview for new members changed"},
    "sales.goal_updated" => {"Umsatzziel geändert", "Earnings goal changed"},
    "sales.target_currency_updated" => {"Zielwährung geändert", "Target currency changed"},
    "aso.listing_saved" => {"Store-Eintrag gespeichert", "Store listing saved"},
    "aso.suggestion_decided" => {"ASO-Vorschlag entschieden", "ASO suggestion decided"},
    "operations.issue_integration_deleted" => {"Ticket-Integration gelöscht", "Issue integration deleted"},
    "operations.service_status_deleted" => {"Statusquelle gelöscht", "Status source deleted"},
    "operations.telemetry_deleted" => {"Telemetrie-Integration gelöscht", "Telemetry integration deleted"},
    "support.reply_sent" => {"In-App-Antwort gesendet", "In-app reply sent"},
    "support.note_added" => {"Interne Notiz zu einer In-App-Konversation", "Internal note on an in-app conversation"},
    "support.status_changed" => {"Status einer In-App-Konversation geändert", "In-app conversation status changed"},
    "support.assigned" => {"In-App-Konversation zugewiesen", "In-app conversation assigned"},
    "support.installation_blocked" => {"In-App-Installation gesperrt", "In-app installation blocked"},
    "support.installation_unblocked" => {"In-App-Installation entsperrt", "In-app installation unblocked"},
    "support.installation_erased" =>
      {"Support-Daten einer In-App-Installation gelöscht", "Support data of an in-app installation erased"},
    "support.conversation_deleted" => {"In-App-Konversation gelöscht", "In-app conversation deleted"},
    "support.settings_changed" => {"In-App-Support-Einstellungen geändert", "In-app support settings changed"},
    "support.announcement_created" => {"Ankündigung angelegt", "Announcement created"},
    "support.announcement_updated" => {"Ankündigung geändert", "Announcement updated"},
    "support.announcement_published" => {"Ankündigung veröffentlicht", "Announcement published"},
    "support.announcement_paused" => {"Ankündigung pausiert", "Announcement paused"},
    "support.announcement_ended" => {"Ankündigung beendet", "Announcement ended"},
    "support.announcement_deleted" => {"Ankündigung gelöscht", "Announcement deleted"},
    "support.push_credentials_updated" => {"Push-Zugangsdaten der App gespeichert", "App push credentials saved"},
    "support.push_credentials_removed" => {"Push-Zugangsdaten der App entfernt", "App push credentials removed"},
    "support.push_tested" => {"Push-Zugangsdaten getestet", "App push credentials tested"},
    "support.known_issue_linked" =>
      {"In-App-Konversation mit bekanntem Problem verknüpft", "In-app conversation linked to a known issue"},
    "support.known_issue_unlinked" => {"Verknüpfung mit bekanntem Problem entfernt", "Link to a known issue removed"},
    "support.github_repo_enabled" =>
      {"GitHub-Issues eines Repositorys in den Posteingang geschaltet", "GitHub issues of a repository switched on"},
    "support.github_repo_disabled" =>
      {"GitHub-Issues eines Repositorys ausgeschaltet", "GitHub issues of a repository switched off"},
    "support.github_conversations_purged" =>
      {"GitHub-Gespräche für einen Rollback gelöscht", "GitHub conversations deleted for a rollback"},
    "product_analytics.key_created" => {"Analytics-App-Schlüssel erstellt", "Analytics app key created"},
    "product_analytics.key_updated" => {"Analytics-App-Schlüssel geändert", "Analytics app key updated"},
    "product_analytics.key_disabled" => {"Analytics-App-Schlüssel pausiert", "Analytics app key paused"},
    "product_analytics.key_enabled" => {"Analytics-App-Schlüssel fortgesetzt", "Analytics app key resumed"},
    "product_analytics.key_rotated" => {"Analytics-App-Schlüssel rotiert", "Analytics app key rotated"},
    "product_analytics.key_revoked" => {"Analytics-App-Schlüssel widerrufen", "Analytics app key revoked"},
    "product_analytics.key_expired" => {"Analytics-App-Schlüssel abgelaufen", "Analytics app key expired"},
    "product_analytics.feature_created" => {"Analytics-Funktion angelegt", "Analytics feature created"},
    "product_analytics.feature_updated" => {"Analytics-Funktion geändert", "Analytics feature updated"},
    "product_analytics.feature_deleted" => {"Analytics-Funktion gelöscht", "Analytics feature deleted"},
    "product_analytics.settings_updated" => {"Analytics-Einstellungen geändert", "Analytics settings updated"},
    "product_analytics.exported" => {"Nutzungsdaten exportiert", "Usage data exported"},
    "product_analytics.installation_erased" => {"Daten einer Installation gelöscht", "Data of an installation erased"},
    "product_analytics.flag_created" => {"Feature-Flag angelegt", "Feature flag created"},
    "product_analytics.flag_updated" => {"Feature-Flag geändert", "Feature flag updated"},
    "product_analytics.flag_deleted" => {"Feature-Flag gelöscht", "Feature flag deleted"},
    "product_analytics.raw_exported" => {"Rohdaten der Nutzungsanalyse exportiert", "Raw usage events exported"},
    "product_analytics.app_data_erased" => {"Analytics-Daten einer App gelöscht", "Analytics data of an app erased"}
  }

  @entities %{
    "user" => {"Benutzer", "User"},
    "sales_dashboard" => {"Verkaufs-Dashboard", "Sales dashboard"},
    "product_analytics_key" => {"Analytics-App-Schlüssel", "Analytics app key"},
    "product_analytics_feature" => {"Analytics-Funktion", "Analytics feature"},
    "product_analytics_settings" => {"Analytics-Einstellungen", "Analytics settings"},
    "product_analytics_export" => {"Nutzungsdaten-Export", "Usage data export"},
    "product_analytics_flag" => {"Feature-Flag", "Feature flag"},
    "review" => {"Review", "Review"},
    "reviews" => {"Reviews", "Reviews"},
    "incident" => {"Incident", "Incident"},
    "known_issue" => {"Bekanntes Problem", "Known issue"},
    "feature_request" => {"Feature-Anfrage", "Feature request"},
    "feedback_item" => {"Feedback", "Feedback"},
    "feedback_source" => {"Feedback-Quelle", "Feedback source"},
    "template" => {"Vorlage", "Template"},
    "label" => {"Label", "Label"},
    "app" => {"App", "App"},
    "appstore" => {"App Store", "App Store"},
    "telegram" => {"Telegram", "Telegram"},
    "notifications" => {"Benachrichtigungen", "Notifications"},
    "push" => {"Push", "Push"},
    "backup" => {"Sicherung", "Backup"},
    "debug" => {"Diagnose", "Diagnostics"},
    "operations" => {"Operations", "Operations"},
    "webhook" => {"Webhook", "Webhook"},
    "competitor" => {"Wettbewerber", "Competitor"},
    "triage_rule" => {"Triage-Regel", "Triage rule"},
    "release_watchlist" => {"Watchlist", "Watchlist"},
    "outage_mode" => {"Störungsmodus", "Outage mode"},
    "evidence_pack" => {"Evidenzpaket", "Evidence pack"},
    "approval_policy" => {"Freigaberegel", "Approval policy"},
    "api_token" => {"API-Token", "API token"},
    "oauth_grant" => {"Verbundene App", "Connected app"},
    "oauth_request" => {"Verbindungsanfrage", "Connection request"},
    "tenant" => {"Arbeitsbereich", "Workspace"},
    "issue_integration" => {"Ticket-Integration", "Issue integration"},
    "telemetry_integration" => {"Telemetrie-Quelle", "Telemetry source"},
    "service_status_integration" => {"Statusquelle", "Status source"},
    "support_integration" => {"Support-Integration", "Support integration"},
    "intelligence" => {"Analyse", "Analysis"},
    "knowledge" => {"Wissensbasis", "Knowledge base"},
    "telegram_bot" => {"Telegram-Bot", "Telegram bot"},
    "competitor_app" => {"Wettbewerber", "Competitor"},
    "cross_app_signal" => {"App-übergreifendes Muster", "Cross-app pattern"},
    "release" => {"Release", "Release"},
    "sales" => {"Verkäufe", "Sales"},
    "sales_alert_rule" => {"Umsatz-Alarmregel", "Sales alert rule"},
    "sales_insight" => {"Umsatz-Insight", "Sales insight"},
    "sales_report" => {"Verkaufsbericht", "Sales report"},
    "sales_source" => {"Verkaufsdatenquelle", "Sales data source"},
    "aso" => {"ASO", "ASO"},
    "aso_listing" => {"Store-Eintrag", "Store listing"},
    "aso_suggestion" => {"ASO-Vorschlag", "ASO suggestion"}
  }

  @reviews ~w(review reviews review_view template style_suggestion)
  @intelligence ~w(incident known_issue feature_request followup_campaign triage_rule product_decision evidence_pack release_watchlist outage_mode policy_guardrails competitor knowledge intelligence executive_brief board_pack feedback_source feedback_item analytics sales aso)
  @account ~w(user api_token oauth_app oauth_settings oidc tenant)
  @system ~w(debug backup push)

  @doc "Whether an audit event has its own label."
  def known?(event), do: Map.has_key?(@events, event)

  @doc "Label for an audit event; unknown events fall back to \"Entity · humanized action\"."
  def event_label(event, locale) do
    case Map.get(@events, event) do
      {de, en} ->
        pick(de, en, locale)

      nil ->
        case String.split(event, ".", parts: 2) do
          [entity, action] -> "#{entity_part(entity, locale)} · #{humanize(action)}"
          _ -> humanize(event)
        end
    end
  end

  defp entity_part(entity, locale) do
    case Map.get(@entities, entity) do
      {de, en} -> pick(de, en, locale)
      nil -> humanize(entity)
    end
  end

  @doc "Label for an audit entity type."
  def entity_label(nil, _locale), do: "—"
  def entity_label("", _locale), do: "—"
  def entity_label(type, locale), do: entity_part(type, locale)

  @doc "Coarse category used to filter the activity log."
  def category(event) do
    entity = event |> String.split(".") |> hd()

    cond do
      entity in @reviews -> "reviews"
      entity in @intelligence -> "intelligence"
      entity in @account -> "account"
      entity in @system -> "system"
      true -> "settings"
    end
  end

  @doc "Categories of `category/1`."
  def categories, do: ~w(reviews intelligence account settings system)

  @doc """
  Which event prefixes (the entity before the first dot) belong to a category, for filtering in the database:
  `{:in, prefixes}`, or `{:not_in, prefixes}` for `settings` (everything that is in no other category).
  """
  def category_prefixes("reviews"), do: {:in, @reviews}
  def category_prefixes("intelligence"), do: {:in, @intelligence}
  def category_prefixes("account"), do: {:in, @account}
  def category_prefixes("system"), do: {:in, @system}
  def category_prefixes("settings"), do: {:not_in, @reviews ++ @intelligence ++ @account ++ @system}

  def humanize(value) do
    text = value |> to_string() |> String.replace(~r/[_-]+/, " ") |> String.trim()

    case String.split_at(text, 1) do
      {"", _} -> "—"
      {first, rest} -> String.upcase(first) <> rest
    end
  end

  defp pick(_de, en, "en"), do: en
  defp pick(de, _en, _), do: de
end
