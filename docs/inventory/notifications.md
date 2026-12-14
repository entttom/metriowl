# Inventory: Notifications (Phase 0)

## Items

| Kind | TS source | Elixir target | Notes |
|---|---|---|---|
| page | src/app/approvals/page.tsx | MetriOwlWeb.ApprovalsLive.Index | Admin. Drafts awaiting_approval + review + quality-gate badge; approve → Reviews publish. |
| page | src/app/notification-settings/page.tsx | MetriOwlWeb.NotificationsLive.Settings | Channels, 10×4 matrix, newReviewMaxRating, digest, quiet hours, PushControls, AccountEmailField. |
| page | src/app/notifications/page.tsx | MetriOwlWeb.NotificationsLive.Index | Inbox ≤250 rows filtered by web channel; all/unread; delivery status; retry. |
| page | src/app/settings/delivery/page.tsx | MetriOwlWeb.SettingsLive.Delivery | Admin: SMTP, test email, VAPID generate/toggle, subscription + failed-email counts. |
| page | src/app/telegram/page.tsx | MetriOwlWeb.SettingsLive.Telegram | Bots/targets CRUD; status from lastError/pollingLastOkAt; delete blocked by review_deliveries. |
| route | src/app/api/collaboration/action/route.ts | MetriOwlWeb.CollaborationController :confirm (GET) / :perform (POST) | Teams/Slack links; GET confirm form, POST acts; session required; body ≤4KB. |
| route | src/app/api/collaboration/slack/[tenant]/[channelId]/route.ts | MetriOwlWeb.CollaborationController :slack | Raw body ≤256KB, tenant slug, Slack v0 HMAC, ephemeral JSON, 403 on failure; no CSRF/session. |
| route | src/app/api/collaboration/slack/[tenant]/route.ts | CollaborationController :slack_missing_channel | Always 404 JSON "Tenant-scoped Slack callback required." |
| route | src/app/api/debug/telegram/route.ts | MetriOwlWeb.DebugLive "telegram_test" | MOVE→Server. Test message with debug:ping / debug:ai buttons. |
| route | src/app/api/notifications/preferences/route.ts | NotificationsLive.Settings "save" | Saves prefs + full matrix, re-statuses pending rows; email change needs password step-up + login directory sync (Auth). |
| route | src/app/api/notifications/read/route.ts | NotificationsLive.Index "mark_read"/"mark_all_read" | Own rows only. |
| route | src/app/api/notifications/retry-delivery/route.ts | NotificationsLive.Index "retry" (push/telegram) | Only from error, channel still enabled → pending. |
| route | src/app/api/notifications/retry-email/route.ts | NotificationsLive.Index "retry" (email) | error → pending. |
| route | src/app/api/notifications/smtp/route.ts | SettingsLive.Delivery "save_smtp" | SSRF host check; ports 25/465/587/2525 unless ALLOW_CUSTOM_SMTP_PORTS; password encrypted, blank keeps, clearPassword removes. |
| route | src/app/api/notifications/test-email/route.ts | SettingsLive.Delivery "test_email" (also DebugLive) | verify() then send; returnTo /debug or /settings/delivery. |
| route | src/app/api/notifications/test-push/route.ts | NotificationsLive.Settings "test_push" | Inserts "escalation" notification pushStatus pending, delivers inline. |
| route | src/app/api/notifications/web-push/route.ts | SettingsLive.Delivery "generate_vapid"/"toggle_push" | New keys wipe all subscriptions, pushEnabled off. |
| route | src/app/api/push/subscribe/route.ts | MetriOwlWeb.PushController :subscribe | ≤32KB; 409 if push disabled; validate endpoint/keys; upsert by endpoint; pushEnabled=true. |
| route | src/app/api/push/unsubscribe/route.ts | PushController :unsubscribe | Endpoint optional (none = all); pushEnabled=false when none left; `{ok, remaining}`. |
| route | src/app/api/reviews/escalations/resolve/route.ts | ReviewsLive.Tools "resolve_escalation" | MOVE→Reviews. canEditReviews + userCanWorkOnReview. |
| route | src/app/api/telegram/bots/create/route.ts | SettingsLive.Telegram "create_bot" | Token `^\d+:[A-Za-z0-9_-]{20,}$`, getMe check, encrypted. |
| route | src/app/api/telegram/bots/delete/route.ts | SettingsLive.Telegram "delete_bot" | Refused if targets have review_deliveries; targets cascade. |
| route | src/app/api/telegram/bots/update/route.ts | SettingsLive.Telegram "update_bot" | Blank token keeps; other bot account resets updateOffset to 0. |
| route | src/app/api/telegram/targets/create/route.ts | SettingsLive.Telegram "create_target" | chatId `^-?\d+$`, allowed IDs CSV digits, one default, unique (bot, chat). |
| route | src/app/api/telegram/targets/delete/route.ts | SettingsLive.Telegram "delete_target" | RESTRICT if review_deliveries; apps.telegram_target_id → NULL. |
| route | src/app/api/telegram/targets/update/route.ts | SettingsLive.Telegram "update_target" | Default flag in transaction; warn when no default left. |
| lib | src/lib/approval-policies.ts | MetriOwl.Notifications.ApprovalPolicies | First match by priority_order,name else app.requiresAdminApproval; used by publish, v1 API, Telegram. |
| lib | src/lib/collaboration.ts | MetriOwl.Notifications.Collaboration | Slack blocks / Teams AdaptiveCard, single-use action tokens, Slack signature. |
| lib | src/lib/draft-notifications.ts | MetriOwl.Notifications.DraftReady | Dedupe: draft_ready row created ≥ draft.created_at; last 500 ai_* drafts. |
| lib | src/lib/email.ts | MetriOwl.Notifications.Mailer | Per-tenant SMTP, IP pinned with SNI hostname, requireTLS, timeouts. |
| lib | src/lib/escalations.ts | MetriOwl.Notifications.Escalations | Escalation + optional support mail + GitHub issue (API 2026-03-10), notify other admins. |
| lib | src/lib/notifications.ts | MetriOwl.Notifications.Core (+ delivery steps) | Preferences, matrix, quiet hours, notifyUser, SLA, email, digest. |
| lib | src/lib/review-collaboration.ts | split: Reviews.Collaboration (draftStaleReason/nextDraftVersion/reviewForUser) + Telegram.Authorization | |
| lib | src/lib/telegram-approval.ts | MetriOwl.Telegram.Approval | Draft + review → awaiting_approval, notify admins, edit message, answer callback. |
| lib | src/lib/telegram-notifications.ts | MetriOwl.Notifications.TelegramDelivery | DMs to users.telegram_user_id; bot: app target's → default target's → any enabled. |
| lib | src/lib/telegram.ts | MetriOwl.Telegram.API | getUpdates timeout (t+15)s, others 20s, 4MB cap, sanitized errors. |
| lib | src/lib/trend-notifications.ts | MetriOwl.Notifications.TrendAlerts | Edge-triggered via trend_alert_state.active; detectTrends from Intelligence analytics. |
| lib | src/lib/web-push.ts | MetriOwl.Notifications.WebPush | Per-tenant VAPID; pinned; TTL 3600; 404/410 deletes subscription. |
| lib | src/lib/webhooks.ts | MetriOwl.Notifications.Webhooks | Endpoint CRUD from platform page; bridge + delivery. |
| table | telegram_bots | MetriOwl.Notifications.TelegramBot | token_encrypted; webhook_secret_encrypted legacy; update_offset, polling_last_ok_at, last_error. |
| table | telegram_targets | MetriOwl.Notifications.TelegramTarget | unique (bot_id, chat_id); cascade; allowed_user_ids CSV. |
| table | notification_preferences | MetriOwl.Notifications.NotificationPreference | unique user_id; Europe/Vienna, 8h, 22:00–07:00; per-event booleans forced true. |
| table | notification_channel_preferences | MetriOwl.Notifications.NotificationChannelPreference | unique (user, event_type, channel); missing row = enabled. |
| table | smtp_settings | MetriOwl.Notifications.SmtpSetting | singleton id=1; password_encrypted; base_url for links. |
| table | web_push_settings | MetriOwl.Notifications.WebPushSetting | singleton id=1; private_key_encrypted. |
| table | push_subscriptions | MetriOwl.Notifications.PushSubscription | endpoint unique (upsert moves to current user). `kind` `web` (browser) or `device` (MetriOwl app, at most one per `device_id`, with `platform`, `signal_endpoint`, `signal_topics`, `signal_pending`, `signal_sent_at`). |
| table | device_push_keys | MetriOwl.Notifications.DevicePushKey | sender key pair per tenant for device push (private part `Crypto.encrypt_secret/2`), independent of the VAPID pair. |
| table | notifications | MetriOwl.Notifications.Notification | per-channel status/error/sent_at. |
| table | review_escalations | MetriOwl.Notifications.ReviewEscalation | kind support/development, status open/resolved. |
| table | trend_alert_state | MetriOwl.Notifications.TrendAlertState | PK alert_key. |
| table | webhook_endpoints | MetriOwl.Notifications.WebhookEndpoint | url + secret encrypted; events_json names or "*"; failure_count. |
| table | webhook_deliveries | MetriOwl.Notifications.WebhookDelivery | pending/sent/error/dead. |
| table | approval_policies | MetriOwl.Notifications.ApprovalPolicy | CHECK enums; priority_order 1–10000. |
| table | collaboration_channels | MetriOwl.Notifications.CollaborationChannel | slack/teams; secrets encrypted; CRUD UI in intelligence/analyst. |
| table | collaboration_actions | MetriOwl.Notifications.CollaborationAction | action_token_hash unique, expires_at, used_at. |
| table | collaboration_user_links | MetriOwl.Notifications.CollaborationUserLink | unique (channel_id, external_user_id). |

## Components

| Kind | TS source | Elixir target | Notes |
|---|---|---|---|
| component | src/components/PushControls.tsx | JS hook PushControls + PushController | secure context, register sw, compare VAPID key, re-subscribe after rotation. |
| component | src/components/NotificationMatrix.tsx | `<.notification_matrix>` | checkboxes `matrix_<type>_<channel>=1`; missing = false; per-column "disable all". |
| component | public/sw.js (push, notificationclick) | priv/static/sw.js | unchanged. |
| component | src/app/notification-settings/AccountEmailField.tsx | NotificationsLive.Settings (phx-change) | password field only when email changes. |
| component | src/components/Nav.tsx unread badge | layout assign, PubSub | unread rows with web channel enabled. |

## Porting notes

**Creating + dedupe**: notifyUser no-op for disabled user or event off; new_review also needs `rating <= newReviewMaxRating`. Channel wanted = master toggle AND matrix cell; email needs user.email, push ≥1 subscription, telegram users.telegram_user_id. No channel → no row. Insert status: email `digest_pending` (digest on) / `pending` / `skipped`; push + telegram `pending`/`skipped`. Web is not a column; inbox/badge filter by web matrix on read. Dedupe: new review via `reviews.notification_generated_at` (imported reviews: no notification, no SLA); SLA via `sla_warned_at` (1h before due) / `sla_breached_at` — recipients assignee, + admins when unassigned/breached; due = slaLowHours if rating ≤2 else slaNormalHours; draft ready: existing row ≥ draft; trend: trend_alert_state.active; collaboration: audit `review.collaboration_notified`, 7 days, every 5 min, 20/run; webhook bridge: existing delivery (endpoint, event, entity_id), 30 days. Critical types (bypass quiet hours with critical_bypass_quiet_hours): publish_error, sla_breach, escalation. Quiet hours in user TZ, wrap midnight; held rows stay pending; workers scan limit*10. Saving prefs re-statuses pending rows; delivery re-checks prefs.

**Matrix**: 10 types × 4 channels; save writes all 40 rows; missing row = enabled.

**Email**: host = SSRF-validated IP, servername/tls.servername = hostname, verify peer, `secure` as configured, requireTLS when not secure; timeouts connect 10s, greeting 10s, socket 20s; auth only with username. From `{fromName or "MetriOwl", fromEmail}`; subject ≤500, prefix `[MetriOwl] `; text + HTML, link `${base_url}/reviews/:id`. Swoosh SMTP: `ssl: secure`, `tls: :always` otherwise, `tls_options: [verify: :verify_peer, server_name_indication: host]`, relay = pinned IP, config per send. Errors ≤1000 chars; batch 20.

**Digest**: every delivery tick; per user with email + digest, local hour ≥ digest_hour, last_digest_at local date ≠ today; ≤100 items + "N more"; rows → sent and last_digest_at in one transaction.

**Web Push**: payload `{title, body, url: "/reviews/<id>"|"/notifications", tag: "metriowl-<notifId>"}`; TTL 3600, socket 15s, deadline 30s, response 64KB, pinned IPs; VAPID per send, subject `mailto:`/`https://`; 404/410/invalid keys delete subscription; one success marks sent; 401/403/429/5xx store German message; batch 30.

**Telegram**: getMe, deleteWebhook `{drop_pending_updates:false}`, setMyCommands ×3 (default, de, en), setChatMenuButton `{type:"commands"}`, getUpdates `{offset, timeout:30, allowed_updates:["message","callback_query"]}`, sendMessage / editMessageText (`parse_mode:"HTML"`, `disable_web_page_preview:true`, reply_markup), answerCallbackQuery. Commands /menu /pending /apps /status /chatid /help /start (strip `@bot`). Callback data: `draft|manual|snooze|more|translate|details|ignore|backreview:<reviewId>`, `sn1h|sn4h|sn1d|sn3d:<reviewId>`, `publish|shorter|friendly|regen|edit|discard:<draftId>`, `app|appnext:<appId>`, `menu:help|status|pending|apps`, `next:review|draft`, `pending:apple|snoozed`, `poll:now`, `debug:ping|ai`. Text reply to a bot message (review_deliveries/review_drafts by chat/message id) → AI instruction, or manual text for `manual_input` draft.

**Bot loop**: discovery 10s, one sequential loop per enabled bot; token change → deleteWebhook + command setup; offset saved before handling (at-most-once), polling_last_ok_at updated; authorizeTelegramUpdate (target enabled for bot+chat, allowed_user_ids, linked user's role + app access); rejection answers "Nicht berechtigt", chat message, audit. Error → last_error, sleep 5s; loop ends when bot/tenant disabled. Elixir: Poller GenServer per {tenant, bot_id} under DynamicSupervisor + Registry; Req long poll receive_timeout 45s; no parallel handlers per bot.

**Approval**: enabled policies for app or global ordered priority_order, name; match app, min/max rating, author_role, triage route, label_slug, quality_status of latest gate; first match wins else app.requiresAdminApproval. Telegram publish: stale check → quality gate → approvalDecision (linked non-admins only) → submit for approval / error / publish with skipQualityGate.

**Webhooks**: body `{"event","occurredAt","data"}` POST; headers Content-Type JSON, `User-Agent: MetriOwl-Webhooks/1`, `X-MetriOwl-Event`, `X-MetriOwl-Signature: sha256=<hex HMAC-SHA256(secret, raw body)>`, `X-MetriOwl-Delivery: <id>` (port also sends `X-MetriOwl-*` duplicates, see PORTING.md Abweichungen). Non-2xx fails; error text ≤8KB read, ≤500 stored. attempts += 1; ≥5 → dead, next_attempt_at null; else next = now + min(6h, 2^attempts min). failure_count += 1 / reset on success. Batch 25, last in tick. Bridge events: review.created, review.rating_changed, incident.created, known_issue.fixed (key `id:resolved_at`), quality_gate.blocked, feature_request.threshold_reached (demand_score ≥ 70, key `id:70`).

**Slack/Teams**: Slack ts `^\d{9,13}$` within 300s; `v0=` + 64 hex; expected `v0=HMAC256(secret, "v0:"+ts+":"+rawBody)` timing-safe; form field `payload` JSON; `user.id` linked in collaboration_user_links; `actions[0].action_id`; value `reviewId|token`. Teams: no signature, Action.OpenUrl with token, session user confirms by POST. Tokens `moca_` + 24B base64url, stored sha256 of `token|action`, 7 days; authorize, then claim atomically; release on failure if nothing committed. Actions: ai_draft, assign, escalate_support, approve (admin; latest open draft; stale check; publish).

**Device push (MetriOwl apps, `add-mobile-app-foundation`)**: `MetriOwl.Notifications.DevicePush`. The app registers a target at the push relay (`PUT /v1/devices/self/push`, address must lie under `METRIOWL_PUSH_RELAY_URL`; an address held by another person's live device session is refused with 409 `conflict`); the first target turns personal push on. `WebPush.process_pending/2` delivers to browser and device subscriptions by the same matrix, quiet hours and hourly budget. Payload (RFC 8291, ≤ 2800 bytes, body then title shortened with "…"): `{v, id, type, class, title, body, url, tag, appId, reviewId, draftId, conversationId, sentAt}`; sales amounts only for admins or financial access. Headers: `Urgency` (action high, report low, else normal), `TTL` (action 86400, else 3600), `Topic` = HMAC of the tag (opaque to the relay), VAPID with the tenant's device key. 404/410 delete the target; 429/5xx/transport retry up to 3 attempts (`notifications.push_attempts`, wait 1 then 2 minutes), then `error` with the relay message. Every end of a device session removes its target. Rotating the VAPID keys keeps device targets.

**Refresh signals**: `MetriOwl.Notifications.Signals.touch/3` (topics `sales`, `reviews`, `approvals`, `support`, `rating`) marks device targets of users with access to the app (`sales` only with financial access) as `signal_pending`; the delivery step `signals` (`DevicePush.process_signals/2`) sends one empty request to `signal_endpoint` at most every 15 minutes per device. Signals create no inbox entry and ignore main switch, matrix, quiet hours and budget. Callers: `Sales.Sync` (pass with imported or corrected reports), `Reviews.Poller` (new/changed reviews per app: `reviews`, new ones also `rating`), `Reviews.SignalNotifier` (status changes, drafts entering or leaving approval), `Support.Events` (user messages, status changes). None in demo mode or without relay.

**Schedule**: delivery every 15s per tenant: new reviews, SLA, draft-ready, webhook bridge, email(20), push(30), telegram(30), digest, webhooks(25). Trend alerts in 60s processing.

**Tests**: security-test.ts (SMTP pinning + requireTLS, SMTP host/port guards, push endpoint SSRF + pinned agent, webhook URL validation); review-regression-test.ts (collaboration token claim/release/replay l.277–300, draftStaleReason l.429, bulk assign notification l.402, notification index guards l.602–607, onboarding notifications step l.702, severity SLA l.358); db-test.ts (CHECK enum channel prefs, collaboration_user_links FK l.49–100); web-security-test.ts (Slack callback exempt from CSRF/origin/session).
