# Inventory: Reviews (Phase 0)

## Items

| Kind | TS source | Elixir target | Notes |
|---|---|---|---|
| page | src/app/apps/page.tsx | ReviewRelayWeb.AppsLive.Index | Admin; per-app settings (Telegram target, model override, AI context, SLA, GitHub, approval); add Android-only app. |
| page | src/app/connections/page.tsx | ReviewRelayWeb.ConnectionsLive.Index | Admin CRUD App Store Connect keys (.p8 upload/paste), sync apps, enable/disable; delete only when unused. |
| page | src/app/page.tsx | ReviewRelayWeb.DashboardLive | Tiles from WorkQueue.summary, "up next" (Inbox Zero, 5), incidents/health strip, onboarding redirect, backup reminder. |
| page | src/app/reviews/[id]/handoff/page.tsx | ReviewRelayWeb.ReviewsLive.Handoff | Create support links, list handoffs/submissions. |
| page | src/app/reviews/[id]/journey/page.tsx | ReviewRelayWeb.ReviewsLive.Journey | Same pseudonymous reviewer's reviews + review_revisions. |
| page | src/app/reviews/[id]/page.tsx | ReviewRelayWeb.ReviewsLive.Show | Workspace: assign, composer (manual/AI/template), drafts + gate badges, publish, notes @mentions, audit timeline. |
| page | src/app/reviews/[id]/quality-gate/page.tsx | ReviewRelayWeb.ReviewsLive.QualityGate | ?draftId single string; issues + style scores; warning ack; block admin override reason ≥8. |
| page | src/app/reviews/[id]/similar/page.tsx | ReviewRelayWeb.ReviewsLive.Similar | similarReviews (access filter before LIMIT) + similarPublishedResponses (Intelligence data fns). |
| page | src/app/reviews/[id]/tools/page.tsx | ReviewRelayWeb.ReviewsLive.Tools | Escalation, labels + AI classify, spam state, support ticket, translate/backtranslate. |
| page | src/app/reviews/inbox-zero/page.tsx | ReviewRelayWeb.ReviewsLive.InboxZero | Focus mode queue[0], stats, done-today, keys o/c/s/n/h/j. |
| page | src/app/reviews/page.tsx | ReviewRelayWeb.ReviewsLive.Index | Work queue: scope tabs + counts, filters, sort, 50/page, bulk bar, claim, CSV/JSON export, saved views. |
| page | src/app/reviews/views/page.tsx | ReviewRelayWeb.ReviewsLive.SavedViews | User's saved views; ?query= prefill. |
| page | src/app/templates/page.tsx | ReviewRelayWeb.TemplatesLive.Index | Admin template CRUD; also hosts label CRUD (labels = Intelligence resource). |
| route | src/app/api/apps/create-android/route.ts | AppsLive.Index "create_android" | Admin; name, package (unique), Google connection. |
| route | src/app/api/apps/update/route.ts | AppsLive.Index "save_app" | email/URL, owner/repo, responseMaxChars 100–4000, SLA 1–720h; GitHub token encrypt/keep/clear; audit w/o secrets. |
| route | src/app/api/connections/create/route.ts | ConnectionsLive.Index "create" (.p8 ≤64KB) | PEM markers, team keys need issuer; insert then test; failure → last_error. |
| route | src/app/api/connections/delete/route.ts | ConnectionsLive.Index "delete" | Refused while apps reference it; audited. |
| route | src/app/api/connections/sync/route.ts | ConnectionsLive.Index "sync_apps" | Refused when disabled; errors → last_error. |
| route | src/app/api/connections/update/route.ts | ConnectionsLive.Index "update" | Blank key keeps; retest when creds changed + enabled; individual keys issuer NULL. |
| route | src/app/api/reviews/assign/route.ts | ReviewsLive.Show/Index "assign" | claim/release/assign with expected editVersion; 409/403 messages. |
| route | src/app/api/reviews/bulk/route.ts | ReviewsLive.Index "bulk" → ReviewRelay.Reviews.Bulk | "assign:<id>", "label_add:<id>", "snooze:72"; ≤500 ids; selectAll re-runs filter server-side. |
| route | src/app/api/reviews/escalate/route.ts | ReviewsLive.Tools "escalate" | kind support/development, note ≤5000; optional support mail + GitHub issue. |
| route | src/app/api/reviews/export/route.ts | ReviewRelayWeb.ReviewExportController | Streams CSV (BOM, CRLF) / JSON in 500-row chunks; audit "reviews.exported"; no-store. |
| route | src/app/api/reviews/handoff/attachment/[submissionId]/route.ts | ReviewRelayWeb.HandoffAttachmentController | Path under tenant-files/<tenant>/handoff; ≤8MB; type allowlist; nosniff; private no-store. |
| route | src/app/api/reviews/handoff/route.ts | ReviewsLive.Handoff "create_link" | One-time link shown once; TTL days; audited. |
| route | src/app/api/reviews/inbox-zero/route.ts | ReviewsLive.InboxZero "decide" | claim/no_reply/ignore/snooze/unsnooze; snoozeHours 1–720. |
| route | src/app/api/reviews/integrations/route.ts | ReviewsLive.Tools translate_review/backtranslate_draft/support_ticket/spam_set | Spam: clean/spam/nonsense/abusive/wrong_app/duplicate. |
| route | src/app/api/reviews/notes/route.ts | ReviewsLive.Show "add_note" | ≤4000; bumps edit_version; notifyMentions; audited. |
| route | src/app/api/reviews/poll/route.ts | DashboardLive/OnboardingLive "poll_now" | Admin; App Store then Google; reports failed Google apps. |
| route | src/app/api/reviews/templates/use/route.ts | ReviewsLive.Show "apply_template" | editVersion; ai_instruction → generateReviewDraft; max length; source template_web / ai_template_web. |
| route | src/app/api/reviews/views/create/route.ts | ReviewsLive.SavedViews "save" | name ≤80; query whitelist scope,q,app,version,rating,status,assignee,label,priority,route,sort; values ≤200. |
| route | src/app/api/reviews/views/delete/route.ts | ReviewsLive.SavedViews "delete" | owner only. |
| route | src/app/api/reviews/web/ai/route.ts | ReviewsLive.Show "ai_draft" (start_async) | instruction + last 20 notes; editVersion before/after; storeDraftExplanation; notifyDraftReady. |
| route | src/app/api/reviews/web/draft/delete/route.ts | ReviewsLive.Show "delete_draft" | Only status=draft AI drafts; tx: bump version, delete explanation + draft; none left → notified/new. |
| route | src/app/api/reviews/web/manual/route.ts | ReviewsLive.Show "save_manual_draft" | max responseMaxChars or 5970; draft_ready; source manual_web. |
| route | src/app/api/reviews/web/publish/route.ts | ReviewsLive.Show/QualityGate "publish" → ReviewRelay.Reviews.Publisher | gate → approval → claim → approval request or store publish. |
| route | src/app/api/templates/create/route.ts | TemplatesLive.Index "create" | kind text/ai_instruction, optional app_id. |
| route | src/app/api/templates/update/route.ts | TemplatesLive.Index "update" | also toggles enabled. |
| lib | src/lib/android-apps.ts | ReviewRelay.Reviews.AndroidApps | package ≤150, case-insensitive unique, locked tx. |
| lib | src/lib/appstore.ts | ReviewRelay.Reviews.AppStore | ES256 JWT, paginated reviews, revisions, version mapping, POST response, reconcile attempts. |
| lib | src/lib/detail-requests.ts | ReviewRelay.Reviews.DetailRequests | Heuristic follow-up question DE/EN; draft + request; draft_ready. |
| lib | src/lib/google-play.ts | ReviewRelay.Reviews.GooglePlay + token cache (ETS) | RS256 JWT-bearer OAuth; reviews, reply, release notes; fixed token endpoint; baseline import. |
| lib | src/lib/inbox-zero.ts | ReviewRelay.Reviews.InboxZero | queue (access before LIMIT), blockers, apply + inbox_actions, doneToday, stats. |
| lib | src/lib/quality-gate.ts | ReviewRelay.Reviews.QualityGate | deterministic + OpenAI JSON check (budgeted); brand rules, guardrails, scoreDraftQuality; admin override. |
| lib | src/lib/release-notes.ts | ReviewRelay.Reviews.ReleaseNotes | whatsNew per locale + Google production track; upsert (app,source,version,locale); 6h. |
| lib | src/lib/review-actions.ts | ReviewRelay.Reviews.Actions | assign/claim/release, set_label, set_priority; optimistic editVersion; triage_state rule_id NULL; audit + notifyAssignment. |
| lib | src/lib/review-bulk.ts | ReviewRelay.Reviews.Bulk | one tx, per-id access; skip reasons no_access/forbidden/not_applicable/conflict. |
| lib | src/lib/review-display.ts | ReviewRelay.Reviews.Display + ReviewRelayWeb.ReviewComponents | closed statuses, labels, tones, SLA label, excerpt. |
| lib | src/lib/review-service.ts | ReviewRelay.Reviews.Poller (poll, snoozes, pending refresh); Telegram bot part → Notifications | |
| lib | src/lib/review-work-queue.ts | ReviewRelay.Reviews.WorkQueue | filters, scopes, search aliases, unicode search, sorts, counts, id selection, export stream, summary. |
| lib | src/lib/saved-views.ts | ReviewRelay.Reviews.SavedReviewView actions | per user, sorted by name. |
| lib | src/lib/store-links.ts | ReviewRelay.Reviews.StoreLinks | store URLs, package regex. |
| lib | src/lib/templates.ts | ReviewRelay.Reviews.Templates | {{app,reviewer,rating,support_email,support_url}} case-insensitive. |
| table | app_store_connections | ReviewRelay.Reviews.AppStoreConnection | key_type team/individual; private_key_encrypted. |
| table | google_play_connections | ReviewRelay.Reviews.GooglePlayConnection | service_account_encrypted; UI /settings/google-play. |
| table | apps | ReviewRelay.Reviews.App | Android-only: connection_id/apple_id NULL; partial unique (connection_id, apple_id). |
| table | reviews | ReviewRelay.Reviews.Review | unique apple_review_id ("google:<id>"), (source, external_review_id); edit_version lock. |
| table | review_notes | ReviewRelay.Reviews.ReviewNote | user_id RESTRICT. |
| table | review_label_assignments | ReviewRelay.Reviews.ReviewLabelAssignment | unique (review_id, label_id); source manual/ai/auto. |
| table | response_templates | ReviewRelay.Reviews.ResponseTemplate | kind text/ai_instruction; app_id NULL = global. |
| table | review_deliveries | ReviewRelay.Reviews.ReviewDelivery | Telegram message ↔ review (used by Notifications). |
| table | review_drafts | ReviewRelay.Reviews.ReviewDraft | status machine, version_number, source, approval_*, telegram ids. |
| table | saved_review_views | ReviewRelay.Reviews.SavedReviewView | user_id CASCADE. |
| table | review_revisions | ReviewRelay.Reviews.ReviewRevision | reviewer edits; changed_fields JSON. |
| table | quality_gate_results | ReviewRelay.Reviews.QualityGateResult | pass/warning/block; issues_json; override fields. |
| table | release_notes | ReviewRelay.Reviews.ReleaseNote | unique (app_id, source, version, locale). |
| table | review_external_tickets | ReviewRelay.Reviews.ReviewExternalTicket | FK support_integrations. |
| table | inbox_actions | ReviewRelay.Reviews.InboxAction | append-only. |
| table | review_detail_requests | ReviewRelay.Reviews.ReviewDetailRequest | drafted/published/answered/closed. |
| table | review_publish_attempts | ReviewRelay.Reviews.ReviewPublishAttempt | marker before store call; pruned 48h. |

## Components

| Kind | TS source | Elixir target | Notes |
|---|---|---|---|
| component | src/components/reviews/ReviewComposer.tsx | ReviewsLive.Show composer | counter, maxLength, AI instruction + notes, template select; manual save via offline queue. |
| component | src/components/reviews/ComposerLoadButton.tsx | JS.dispatch "composer:load" | load draft body into composer. |
| component | src/components/ReviewAiDrafts.tsx | streams + PubSub in ReviewsLive.Show | live drafts. |
| component | src/components/ReviewBulkSelection.tsx | Index assigns (MapSet) | page toggle, count, select all matching. |
| component | src/components/ReviewClickableRow.tsx | RowLink hook | whole row navigates; cmd/middle-click new tab. |
| component | src/components/InboxZeroKeys.tsx | InboxZeroKeys hook | single keys, clicks [data-inbox-key]. |
| component | src/components/MentionTextarea.tsx | MentionTextarea hook | @mention autocomplete. |
| component | src/components/ReviewWorkspaceHeader.tsx | ReviewComponents.workspace_header/1 | breadcrumbs, tabs. |
| component | src/components/ReviewBits.tsx | ReviewComponents helpers | stars, status pill, SLA, priority, rel time. |
| component | src/components/ConfirmSubmitButton.tsx | data-confirm | |
| lib | src/lib/review-collaboration.ts | ReviewRelay.Reviews.Collaboration | userCanWorkOnReview, nextDraftVersion, draftStaleReason, assignableUsersForApp. |

## Porting notes

- **Statuses**: imported, new, notified, draft_ready, awaiting_approval, approved, pending_publish, published, snoozed, ignored, no_reply, failed, error, publish_failed. CLOSED = published, pending_publish, ignored, no_reply, imported (no SLA, not open). notified shows as new; ignored as no_reply.
- **Transitions**: first poll (no last_polled_at) inserts as imported, sends nothing. new → notified (Telegram) or error. draft → draft_ready; approval needed → awaiting_approval. publish → pending_publish/published (Google always PUBLISHED). Last open draft deleted → notified if review_deliveries row else new. Reviewer edit reopens unless ignored: status new, SLA reset, edit_version+1, review_revisions row, new_review notification.
- **Snooze**: Telegram sets status=snoozed + snoozed_until; processDueSnoozes claims atomically and re-notifies. Inbox Zero/bulk set only snoozed_until; open scopes exclude snoozed_until > now.
- **Drafts**: draft, awaiting_approval, approved, rejected, submitted, discarded, manual_input, consumed. Only draft/awaiting_approval publishable; only status=draft AI drafts deletable. Sources ai_web, manual_web, template_web, ai_template_web, telegram, api.
- **Optimistic lock**: `UPDATE reviews SET edit_version=v+1 WHERE id=? AND edit_version=v`; 0 rows → 409. Notes bump too. Telegram/Slack use draftStaleReason. TS triggers (src/lib/db/triggers.ts): reviews_auto_edit_version, review_drafts_auto_version, review_drafts_auto_source — port as DB triggers in the tenant migration or Ash changes.
- **userCanWorkOnReview**: admins always; nobody but admins while awaiting_approval; editors only when assigned to them (inbox decisions also on unassigned). claim refused if held by another (unless admin); release own only (unless admin); assign-to-other admin only, assignee enabled non-viewer with app access.
- **Publish**: gate → approvalDecision → non-admin needing approval: awaiting_approval + notifyApprovalRequired → warning without ack / block without override → /quality-gate (override admin + reason) → claim editVersion → store with skipQualityGate. Draft → submitted; review published_response_*; audit `review.web_published`.
- **Publish safety**: review_publish_attempts row before store call, delete on error; reconcile attempts >2 min (limit 20, prune 48h) — store body == draft body (trim) → draft submitted in one tx.
- **Polling** (per tenant, pollIntervalSeconds default 300, min 60): processDueSnoozes → reconcile → refresh pending_publish → App Store → Google → mapReviewVersions → release notes every 6h. Disabled connections skipped. No overlap.
- **App Store Connect**: `https://api.appstoreconnect.apple.com`; JWT ES256 kid=keyId aud "appstoreconnect-v1" exp 10 min; team iss=issuerId, individual sub="user". Pagination same origin only; no redirects; 30s; 16MB. Endpoints: /v1/apps; /v1/apps/{id}/customerReviews?sort=-createdDate&limit=100 (≤20 pages, stop when oldest on page known); /v1/apps/{id}/appStoreVersions; /v1/appStoreVersions/{id}/relationships/customerReviews; /v1/appStoreVersions/{id}/appStoreVersionLocalizations; GET /v1/customerReviews/{id}/response; POST /v1/customerReviewResponses. Inserts ON CONFLICT DO NOTHING; UTC normalize. syncApps links Android-only app with matching package.
- **Google Play**: JWT-bearer RS256 scope androidpublisher, aud fixed token URL (uploaded token_uri only validated, never requested). Token cache key tenant+connection+sha256(encrypted credential); drop 2 min before expiry and on 401. /androidpublisher/v3/applications/{pkg}/reviews (tokenPagination), …/reviews/{id}:reply {replyText}, …/tracks/production/releases. Errors → apps.google_last_error.
- **Bulk**: ≤500, one tx, unknown ids = no_access. **Export**: Repo.stream in tx + chunked; CSV BOM, quoted, 19 columns; `reviewrelay-reviews-<stamp>.csv|.json`.
- **Policies**: viewer read-only for accessible apps (user_app_access or access_all_apps); editor canEditReviews; canPublishReviews; admin-only apps, connections, templates, poll.
- **Tests**: review-regression-test.ts — Inbox Zero/bulk on review assigned to other editor (~l.258); unicode queue search, export, UTC, inbox-zero access (~l.336); bulk per-id access/roles/closed guard/audit/done-today (~l.377); stale draft guard + publish reconciliation (~l.426); Android-only apps (~l.540); perf index guards (~l.591). security-test.ts Google token_uri (~l.126). db-test.ts Android-only unique index (~l.106). web-security-test.ts CSRF on /api/reviews/assign.
