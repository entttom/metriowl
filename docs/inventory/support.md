# Inventory: Support (area `support`)

New area (not a port). Behaviour and decisions: `openspec/changes/add-in-app-support` (proposal, design, specs,
tasks). The rules of `AGENTS.md` apply. This file lists what exists; it grows with the groups of that change.

Documentation for app developers (SDK setup for iOS and Android, announcements, push, permission pre-prompt rules,
App Store and Google Play privacy declarations): [`docs/SUPPORT_SDK.md`](../SUPPORT_SDK.md); analytics part of the same SDK:
[`docs/PRODUCT_ANALYTICS_SDK.md`](../PRODUCT_ANALYTICS_SDK.md); wire protocol: [`docs/SUPPORT_PROTOCOL.md`](../SUPPORT_PROTOCOL.md).

**Status:** groups 1 to 10 of the change (foundation, interfaces of other areas, app endpoints, attachments,
diagnostics, abuse protection, `/state`, team inbox, notifications, feedback hub, known issues, announcements, push to
app users, REST API v1 and MCP tools, app protocol document with fixtures). The SDKs (`metriowl-swift`, `metriowl-kotlin`, public,
MIT) live in their own repositories and are documented in `docs/SUPPORT_SDK.md`.

## Files

| Kind | Files |
|---|---|
| Domain | `lib/metriowl/support.ex` (Ash domain, registered in `config/config.exs`) |
| Resources | `support_installation` (`support_installations`), `conversation` (`support_conversations`), `message` (`support_messages`), `attachment` (`support_attachments`), `support_setting` (`support_settings`), `conversation_read` (`support_conversation_reads`, read state of the team) |
| Policy parts | `lib/metriowl/support/preparations/exclude_hidden.ex`, `checks/hidden_requested.ex`, `checks/parent_app.ex` |
| Context modules | `privacy` (deletion with the usage data), `storage` (attachment files below `tenant_files_dir/support`: `resolve/2`, `read/2`, `write/3`, `delete_files/2`, `list_files/1`), `installations` (registration, secret check), `app_conversations` (everything the app endpoints do), `images` (JPEG/PNG check and metadata removal), `diagnostics` (snapshot, app state), `rate_limit`, `app_errors` (codes, status, Gettext texts), `retention` (maintenance), `changes/erase_files_on_app_destroy` |
| App endpoints | `lib/metriowl_web/controllers/support/{app_controller,attachment_controller,app_auth,body,respond}.ex`, routes in `routes/support.ex` (`machine_api`), `lib/metriowl/workers/support_maintenance.ex` (hourly, scheduled by `Workers.Scheduler`) |
| Team side (group 5/6) | `lib/metriowl/support/{state,inbox,team,settings,events,known_issues,reply_helpers}.ex`, `lib/metriowl/ai/support_drafts.ex` (interface of `ai`), `lib/metriowl/workers/support_known_issues.ex` (Oban, queue `processing`, every 60 s per tenant, scheduled by `Workers.Scheduler`) |
| Web | `lib/metriowl_web/routes/support.ex` (LiveViews `/support`, `/support/blocked`, `/support/:id`, `/settings/in-app-support`; session API `GET /api/support/attachments/:id`; `GET /api/v0/support/state`), `lib/metriowl_web/live/support/{inbox,show,blocked,settings}.ex`, `controllers/support/team_attachment_controller.ex`, `components/support_components.ex`, `assets/css/areas/support.css`, `assets/js/hooks/support.js` (imported by `app.js`), `priv/gettext/de/LC_MESSAGES/support.po` |
| Migrations | `priv/repo/tenant_migrations/20261208155646_add_support.exs` (the five tables), `…20261214143921_support_conversation_reads.exs` (read state), `…160254_intelligence_in_app_feedback.exs` (feedback source kind `in_app`, `known_issues.public_text`/`resolved_text`), `…160337_support_message_notification.exs` (notification type), snapshots under `priv/resource_snapshots/repo/tenants/support_*` |
| Tests | `test/metriowl/support/{schema,policies,privacy,images,retention,gettext_coverage,team,reply_helpers}_test.exs`, `test/metriowl_web/support/{app_auth,conversations,attachments,diagnostics,rate_limit,shadow_ban,state,team_live}_test.exs`, `test/metriowl/product_analytics/installation_context_test.exs`, `test/metriowl/intelligence/system_feedback_test.exs`, `test/metriowl/notifications/support_message_test.exs`, permission tests in `test/metriowl/auth/permissions_test.exs`, fixtures `test/support/fixtures/support.ex` |

Foundation/shared files touched (reviewed for all areas): `config/config.exs` (domain list), `routes.ex`,
`assets/css/app.css`, `assets/js/app.js`, `auth/permissions.ex` (area `support`, three permissions),
`docs/API.md` (permission row), `AGENTS.md` (area list), `limited_multipart.ex` (the support paths read their multipart
body themselves after authentication), `plugs/early_body_limit.ex` (10 MB for `/api/v0/support/`), `plugs/ingest_cors.ex`
(no CORS headers below `/api/v0/support/`), `workers/scheduler.ex` (hourly support maintenance), `reviews/app.ex` (explicit
destroy action with the file sweep change).

Additive interface functions of other areas (signatures stay stable):

* `MetriOwl.ProductAnalytics.Signals.installation_context/4` (and `/5` with limits), `ProductAnalytics.Privacy`
  calls `MetriOwl.Support.Privacy` from `erase_installation/3` and `erase_app/2`.
* `MetriOwl.Intelligence.FeedbackHub.ensure_system_source/3`, `add_system_feedback/3`, `delete_system_feedback/2`;
  `MetriOwl.Intelligence.ProductIntelligence.known_issue_public_text/3`, `resolved_topic/1`, `subscribe_resolved/1`
  (event `{:known_issue_resolved, %{tenant_id, known_issue_id, app_id}}`).
* `MetriOwl.Notifications.Core.notify_support_message/3` (type `support_message`, a hint: web and e-mail on by default).
  The path of the conversation travels as the last body line (`MetriOwl.Notifications.SalesLink`, path prefix
  `/support`), so the notification list, e-mail, Telegram and push open the conversation in the new inbox.
* `MetriOwl.AI.SupportDrafts` (`available/1`, `draft_reply/4`, `translate/4`; operations `support_draft` and
  `translation`), used by `MetriOwl.Support.ReplyHelpers`.

## Team side (groups 5 and 6)

* **`GET /api/v0/support/state`** (`State.fetch/2`): unread count, up to 10 conversations with unread team replies
  (preview), `expected_response` (+ text in the device language), `away_text`, SDK switches, `announcements: []`
  (group 7). ETag from one aggregate query; matching `If-None-Match` gives 304; rate-limit bucket `:state` counts 304s.
* **Inbox** (`/support`): status tabs with counts, filters app/category/platform, ratings summary, live update through
  PubSub topic `support:<tenant>:<app>` (`Events`). Only apps the user can access; hidden content never appears.
* **Conversation** (`/support/:id`): thread with images, reply (status `waiting_for_user`, optional "resolved"),
  internal notes, status, assignee, diagnostics panel with links into `/usage`, known issue link (automatic reply,
  closing message), reply helpers (templates, AI draft, translation; AI is never called without the editor role),
  block and delete for admins. Editors write, viewers read.
* **Blocked installations** (`/support/blocked`, admins): list with unblock. Blocking hides the existing content of the
  installation and removes its feedback entries; unblocking makes the conversations visible again (`Team.unblock/2` clears the hidden flags).
* **Settings** (`/settings/in-app-support`, admins, `Layouts.settings`): expected response time (`few_minutes`,
  `few_hours`, `one_day`, `few_days`), away text de/en, SDK switches, retention (workspace value), used storage.
* **Notification** (task 5.8): `Events.conversation_created/3` and `message_received/3` after the commit; recipients are
  the members with access to the app (`Notifications.Core`); nothing for hidden content.
* **Feedback hub** (task 6.1): built-in source `in_app` per app, one entry per new visible conversation, path in the
  metadata (link "Open conversation" in the feedback hub); removed when the conversation is deleted or the
  installation is blocked.
* **Known issues** (task 6.2): `KnownIssues.link/4`, `unlink/2`; `reconcile/1` (job `Workers.SupportKnownIssues`)
  sends the closing message for fixed issues exactly once (idempotency key `known_issue_resolved:<id>`), so a missed
  `known_issue_resolved` event is caught up by the next run. Texts come from `public_text`/`resolved_text` of the issue
  (new inputs in the known issue form of the intelligence page) or a standard text in the installation's language.

## Data model (tenant schema, prefix `support_`)

| Table | Content | Notes |
|---|---|---|
| `support_installations` | `app_id`, `installation_id`, `secret_hash` (SHA-256, only the system actor reads it), `platform`, `locale`, `blocked_at`, `blocked_by`, `announcement_push_opt_in`, `last_seen_at` | unique `(app_id, installation_id)`; actions `:block`, `:unblock` (admins) |
| `support_conversations` | `app_id`, `installation_ref` → installations, `category` (`problem`, `bug`, `idea`, `question`), `subject`, `status` (`open`, `waiting_for_user`, `resolved`), `assignee_id`, `hidden`, `last_message_at`, `last_team_message_at`, `user_read_at`, `rating` (`helpful`, `not_helpful`), `feedback_item_id`, `known_issue_id`, `close_message_on_resolve`, `idempotency_key` | unique `(installation_ref, idempotency_key)`; action `:team_update` (editors) |
| `support_messages` | `app_id`, `conversation_id`, `author_kind` (`user`, `team`, `system`), `author_user_id`, `body`, `internal`, `hidden`, `idempotency_key`, `diagnostics`, `app_state`, `created_at` | unique `(conversation_id, idempotency_key)`; action `:reply` (editors) |
| `support_attachments` | `app_id`, `message_id`, `path`, `content_type`, `bytes`, `width`, `height`, `hidden`, `created_at` | file below `tenant_files_dir/support/<app_id>/` |
| `support_conversation_reads` | `app_id`, `conversation_id`, `user_id`, `read_at` | unique `(conversation_id, user_id)`; cascades with conversation, app and user; action `:mark` (upsert, the user comes from the actor) |
| `support_settings` | `app_id` (NULL = workspace row), `expected_response`, `away_text` (map locale → text), `retention_days` (workspace row, 7–3650, default 365), `shake_enabled`, `screenshot_enabled`, `crash_prompt_enabled` | unique per app and one workspace row |

Deviations from `design.md` section 2 (additive): `idempotency_key` on conversations, `app_id` on messages and
attachments and `hidden` on attachments (policies filter by the row's own `app_id` and `hidden`), `known_issue_id` and
`assignee_id` are foreign keys that are set to NULL on delete, `feedback_item_id` is no foreign key (the entry belongs
to `intelligence`). Deleting an installation, a conversation or an app cascades to everything below it in the database.

## App endpoints (`/api/v0/support/*`)

Machine pipeline, no session, no CSRF, no CORS. Headers: `App-Key` (public analytics key, resolved with
`ProductAnalytics.Keys.resolve/1`; unknown, disabled and revoked keys are all 401 `invalid_app_key`), for everything but
`register` also `X-Installation-Id` and `X-Installation-Secret` (SHA-256 hash compared in constant time; an unknown
installation and a wrong secret are the same 401 `invalid_installation`). Optional `Idempotency-Key` (create conversation,
send message), `Accept-Language` (`de…` German, else English `detail` texts). Bodies: JSON (at most 64 KB) or
`multipart/form-data` (at most 10 MB in total; images as file parts, field name `images[]`), read only after
authentication. Errors: `{"error": code, "detail": text}`, `Cache-Control: no-store`.

| Route | Answer |
|---|---|
| `POST /register` (`installation_id`, `platform`, `locale`) | 201 `{installation_id, secret}`, the secret exists only here; a repeated registration replaces it (201 as well, the block state is untouched) |
| `GET /conversations` | 200 `{conversations: [{id, category, subject, status, rating, created_at, last_message_at, unread, preview}]}` (own, newest first, at most 50) |
| `POST /conversations` (`category` of `problem|bug|idea|question`, `subject` ≤ 200, `body` ≤ 8000, images ≤ 5 of ≤ 8 MB, `diagnostics_consent`, `session_id`, `app_state`, `app_version`) | 201 conversation with `messages`; 200 with the same id for a repeated `Idempotency-Key` |
| `GET /conversations/:id` | 200 with `messages` (no internal notes), 404 for foreign conversations and foreign apps |
| `POST /conversations/:id/messages` | 201 message (`conversation_id`, `conversation_status`); `waiting_for_user` and `resolved` become `open` |
| `POST /conversations/:id/read`, `POST /conversations/:id/rating` (`helpful` / `not_helpful`) | 200; rating: 409 `rating_not_allowed` unless resolved, 409 `already_rated`, 422 `invalid_rating` |
| `GET /attachments/:id` | the cleaned image, `nosniff`, CSP `default-src 'none'; img-src 'self'; style-src 'none'; sandbox`; 404 for foreign, internal or unsafe-path attachments |
| `DELETE /installation` | 204, `Support.Privacy.erase_installation/3` |

Limits (`MetriOwl.Support.RateLimit`, in-memory per node, 429 with `Retry-After`; a refused call counts nothing; blocked
installations pass the same limits): new conversations 5 per day, messages 30 per hour, images 20 per day (5 per
message, 8 MB each) per installation; registrations 600 per minute per app key; `/state` 120 per hour per installation
(bucket `:state` is ready, the endpoint comes with group 5.1). Override: `config :metriowl, MetriOwl.Support.RateLimit,
messages: {limit, window_ms}`. The generic per-IP and per-key limits of `Plugs.MachineRateLimit` apply as well.

Images: format by magic bytes only (JPEG or PNG; the claimed type is ignored), metadata removed without native libraries
(JPEG: APP1 to APP15, COM and bytes after EOI; PNG: only whitelisted chunks, CRCs checked), at most 12 000 px per side
and 100 megapixels. Stored as `support/<app_id>/<uuid>.<ext>` (file name generated by the server). The diagnostic
snapshot (`Support.Diagnostics`): without consent only `platform` and `app_version`; with consent
`ProductAnalytics.Signals.installation_context/5` plus the PII-masked `app_state` (at most 16 KB, depth 6, 50 keys; over
the limit it is dropped and `app_state_discarded: true` is noted). Shadow-ban: a blocked installation gets the same
answers (201, same shape, no hint), but conversation, message and attachments are stored `hidden`; `AppConversations.visible?/1`
is the one place the team notification (5.8) and the feedback hub entry (6.1) must check.

Retention (`Support.Retention`, `Workers.SupportMaintenance`, hourly): conversations whose last message is older than the
workspace `retention_days` (default 365, any status) go with messages, attachments (rows and files) and feedback entries;
unused registrations (not blocked, no conversation) too; files below `support/` without an attachment row and older than
one day are swept (covers apps deleted by cascade). `Ash.destroy` of an app removes its attachment files at once.

## Policies

| Resource | Read | Write |
|---|---|---|
| `SupportInstallation` | members with access to the app (`secret_hash` only the system actor) | `:block`, `:unblock`: tenant admins with access to the app; everything else system only |
| `Conversation` | members with access to the app, without `hidden` rows | `:team_update`: editors and admins with access to the app; delete: admins; create/update: system only |
| `Message` | like `Conversation` | `:reply`: editors and admins, only below a conversation of the same, accessible app (`Checks.ParentApp`); delete: admins; `:create`: system only; never updated |
| `Attachment` | like `Conversation` | `:create`: editors and admins below an accessible message of the same app; delete: admins |
| `SupportSetting` | members (app row: access to the app, workspace row: every member) | tenant admins |
| `ConversationRead` | only the own rows of a member, for apps the member can access | `:mark`: members below a conversation of the same, accessible app (`Checks.ParentApp`); nothing else (system only) |

`hidden` rows (content of blocked installations) are removed by `Preparations.ExcludeHidden` from every default read,
for every actor including the system actor. `Ash.Query.for_read(Resource, :read, %{include_hidden: true}, opts)` asks for
them; that is allowed for tenant admins (for apps they can access) and the system actor, everybody else gets an empty
result or an error. The app endpoints run as the system actor and ask for hidden rows so that a blocked user still sees
their own history.

## Announcements and push (groups 7 and 8)

| Kind | Files |
|---|---|
| Resources | `lib/metriowl/support/announcement.ex`, `announcement_receipt.ex`, `push_credential.ex`, `push_token.ex`; migration `priv/repo/tenant_migrations/20261208232448_support_announcements_and_push.exs` |
| Context | `Support.Announcements` (team: `list/create/update/publish/pause/finish/delete`; app: `next_due/receipt/image/state_json`), `Support.Targeting` (audience rules), `Support.Push` (tokens, enqueue, delivery), `Support.PushCredentials` (save/test/remove, `runtime/3` for the worker only), `Support.Push.APNs`, `Support.Push.FCM` (build the notification and map the result; the transport is `MetriOwl.PushGateway`), `Support.Push.TokenCache` (names of the gateway's token cache) |
| Job | `MetriOwl.Workers.SupportPush` (queue `delivery`, 5 attempts, backoff 30 s doubling; kinds `reply`, `announcement` fan-out, `announcement_to`) |
| Web | `MetriOwlWeb.SupportLive.Announcements` at `/support/announcements` (fields for English and German, further languages as blocks from `SupportLive.AnnouncementLanguages`; codes the API stored stay when the form saves); push section in `/settings/in-app-support` |
| Foundation | `MetriOwl.PushGateway` (`APNs.deliver/4`, `FCM.deliver/3`, `FCM.validate/3`; JWT and OAuth token cache `PushGateway.TokenCache`, keys `{:apns, tenant_id, app_id}` / `{:fcm, tenant_id, app_id}`), shared with the push relay; it sends with `ExternalHTTP.vendor_request(…, http2: true)`, only for the hosts `api.push.apple.com`, `api.sandbox.push.apple.com`, `fcm.googleapis.com`, `oauth2.googleapis.com` |

App endpoints: `POST /api/v0/support/announcements/:id/receipt` (`shown`, `dismissed`, `clicked`; each kind counts once
per installation), `GET /api/v0/support/announcements/:id/image`, `PUT|DELETE /api/v0/support/push-token`.
Team image: `GET /api/support/announcements/:id/image`. `/state` carries at most one announcement: the oldest published
one inside its time window that matches the audience and that the installation has not seen (blocked installations
included). Audience: platforms, version range (numeric; the upper bound includes sub-versions), device languages,
countries, feature flag (true in the last `feature_state` event). Unknown facts do not match a restriction.

Policies: `Announcement`: members with access to the app read, tenant admins write; `AnnouncementReceipt`: members read,
system writes; `PushCredential`: tenant admins only (`secret_encrypted` readable by the system actor only);
`PushToken`: system only. Secrets use `Crypto.encrypt_secret/2` and never appear in responses, logs, audit details or
errors. Hidden (blocked) installations get no reply push, but announcements and their push.

Audit events: `support.announcement_created|updated|published|paused|ended|deleted`,
`support.push_credentials_updated|removed`, `support.push_tested`.

## Deletion

`MetriOwl.Support.Privacy.erase_installation/3` and `erase_app/2` (called by the usage-data erasure of
`product_analytics`, after its admin check) delete the installation rows (cascade to conversations, messages,
attachments, push tokens and announcement receipts), the attachment files (`Storage.delete_files/2`, only paths below
the support directory) and the feedback hub entries of the conversations. The support settings of an app stay.

Resources with a `hidden` flag also have an internal read action `:read_any` (system actor only) that updates and
deletes use to look the record up (`atomic_upgrade_with`), so admins can still change and delete hidden rows.

## API, MCP and protocol (groups 9 and 10)

| Kind | Files |
|---|---|
| Operations | `lib/metriowl/support/api_operations.ex` (conversations, replies, notes, status, assignment, known issue link, blocked installations, block/unblock/erase, delete), `lib/metriowl/support/announcement_api_operations.ex` (announcements, support settings, push settings and credentials), `lib/metriowl/support/api_shapes.ex` (JSON shapes: no secrets, no paths). Registered in `MetriOwl.Public.Operations`; REST, MCP and OpenAPI follow from them. |
| Permissions | `support:read` (lists, gets, blocked list, announcements, settings, push status), `support:write` (reply, note, status, assign, known issue link), `support:manage` (block/unblock/erase, delete, announcements, settings, push credentials; needs a token with `expires_at`). |
| Downloads | `support_attachment_download` is a file download over REST (`GET /api/v1/support/attachments/:id`) and an image block over MCP (`mcp_image?: true`, JPEG/PNG up to 3.75 MB, same policies). `MetriOwl.Public.MCP` lists no tool for any other `response: :file` operation. |
| Known issue texts | `publicText` / `resolvedText` in `intelligence_known_issue_create/update`. |
| Protocol | `docs/SUPPORT_PROTOCOL.md`, fixtures `test/support/fixtures/support_protocol/*.json`, check `test/metriowl_web/support/protocol_test.exs` (re-record with `RECORD_SUPPORT_PROTOCOL=1`). |
| Tests | `test/metriowl_web/support/api_test.exs`, `protocol_test.exs` |

Announcement images are web only. Images of replies: see "Mobile apps" below.

## Mobile apps (change `add-mobile-app-foundation`, group 9)

| Kind | Files |
|---|---|
| Read state | `lib/metriowl/support/conversation_read.ex`; `Conversation` aggregates `last_user_message_at`, `my_read_at` (filtered by `^actor(:user_id)`) and calculation `unread`; `Inbox.mark_read/3` |
| Uploads | `lib/metriowl/support/uploads.ex` (`store/3`, `fetch/3`, `delete/2`, `sweep/2`), files below `support/_uploads/<user_id>/` (no table) |
| Inbox | `Inbox.list/3` filters `"q"`, `"assigned"`, `"unread"`; `Inbox.counts/2` with `unread`; `Inbox.search_term/1`; `Inbox.home_summary/2` (support block of `GET /v1/home/summary`, called through `MetriOwl.Public.Contracts.support_summary/0`) |
| Signals | `Events` calls `touch(tenant_id, "support", app_id: …)` of the module in `config :metriowl, :signals_module` (default `MetriOwl.Notifications.Signals`) |
| Web | `SupportLive.Inbox` (tab "Unread" with count, `unread=true`, highlighted rows `.spUnread`), `SupportLive.Show` (marks read on open, on updates while open and on reply) |
| Tests | `test/metriowl/support/{read_state,signals}_test.exs`, `test/metriowl_web/support/{api_mobile,read_state_live}_test.exs` |

Shared files touched: `controllers/public/v1_operation_controller.ex` (raw body of `body: :binary` operations as
`input["body"]` and `input["contentType"]`, 413 above `max_body`), `plugs/early_body_limit.ex` (8.1 MB for
`/api/v1/support/attachments`).

* **Read state per member.** Unread when the newest user message (not internal) is newer than `read_at`. Without a
  row (the state of conversations from before the update; no data migration) resolved conversations are read, the
  others unread when the user wrote last (`last_user_message_at > last_team_message_at`). Opening a conversation in
  the web, an update while it is open, a reply or a note of the member (`Team.reply/4`) and
  `PUT /v1/support/conversations/:id/read` set `read_at`. A new user message makes it unread for every member again;
  a team reply makes nobody else unread. The web and the API read the same calculation.
* **Search and filters** (`Inbox.list/3`, `support_conversations_list`, `support_counts_get`): `q` (at least 2
  characters after trimming; the API answers 422 `validation_failed` below that, the web ignores it) with `ILIKE`
  over subject, messages and internal notes (`exists(messages, …)` under the read policies of `Message`, hidden
  messages excluded) – no index, like the review work queue; `assigned=me`; `unread=true`. All combine with app,
  status, category and platform. A fixed number of queries (test with 5000 messages).
* **Uploads.** `POST /v1/support/attachments` (REST only, `body: :binary`, at most 8 MB, `image/png` or
  `image/jpeg`, cleaned by `Images.sanitize/1`; 413 above the limit, 422 `validation_failed` for other formats, 429
  `too_many_uploads` above 20 unused uploads per person). Valid for one hour; `support_reply_send` takes up to five ids
  in `attachmentIds` and runs them through `Team.reply/4` like web uploads, then deletes them. Ids of another person,
  another workspace, unknown or expired ids: 422 `validation_failed`, nothing is sent. `Retention.run/2` sweeps unused
  uploads older than one hour (count `uploads`).
* **Reply helpers.** `support_templates_list` (`ReplyHelpers.templates/2`, 404 for apps without access),
  `support_draft_create` and `support_translate` (`ReplyHelpers.draft/3`, `translate/4`; editors; 409 `ai_unavailable`
  with `reason` `not_configured` or `budget_exhausted`; 404 for conversations of other apps).
* **Signals** (task 8.3, support part): one `touch` per new visible user message (a new conversation included) and
  per status change by the team or the system (`Events.status_changed/3`, also the known issue messages); none for
  unchanged status, notes, assignments, read state or hidden content.

| Operation | Method and path | Permission |
|---|---|---|
| `support_counts_get` | `GET /v1/support/counts` | `support:read` |
| `support_conversation_read` | `PUT /v1/support/conversations/:id/read` | `support:read` |
| `support_templates_list` | `GET /v1/support/templates?app_id=` | `support:read` |
| `support_draft_create` | `POST /v1/support/conversations/:id/draft` | `support:write` (editor) |
| `support_translate` | `POST /v1/support/conversations/:id/translate` | `support:write` (editor) |
| `support_attachment_upload` | `POST /v1/support/attachments` (REST only) | `support:write` (editor) |

## GitHub issues as conversations (change `add-github-issues-inbox`)

Behaviour and decisions: `openspec/changes/add-github-issues-inbox`. Issues of switched-on repositories are
conversations with `channel = "github"` (no installation); comments are messages (`external_id` `issue:<id>` /
`comment:<id>`, `external_author` = GitHub login). Replies and status changes go to GitHub under the member's own
GitHub account; closing and reopening follow in both directions.

| Part | Files |
|---|---|
| Domain | `lib/metriowl/support/github_issues.ex` (interface: `enqueue_event/4`, `apply_event/2`, `sync_tenant/1`, `repos/2`, `set_repo/4`, `writable/2`, `purge_tenant/1`), `github_channel.ex` (normalising, upsert of issues and comments, `post_comment/4`, `set_state/4`), `github_repo.ex` (resource `support_github_repos`), GitHub branches in `team.ex` (`reply`, `set_status`) and `known_issues.ex` (automatic messages as the GitHub App) |
| Settings area | `lib/metriowl/settings/github_user_auth.ex` and `github_user_connection.ex` (own GitHub account per member, encrypted tokens, renewal under a row lock), `github_webhook_setup.ex` (webhook URL, secret, checklist), controllers `settings/github_user_oauth_controller.ex` (`/api/github-app/oauth/start`, `/callback`) and `settings/github_webhook_controller.ex` (`POST /api/github-app/webhook/:tenant_id`, HMAC `X-Hub-Signature-256`, 1 MB), `live/settings/github_account_component.ex` (on `/security`), checklist on `/github` |
| Jobs | `workers/support_github_event.ex` (queue `processing`, unique per delivery), `workers/support_github_sync.ex` (queue `polling`, takeover of open issues and hourly safety net, scheduled by `Workers.Scheduler`, not in demo mode) |
| Web | GitHub mark and filter in `/support`; head with issue link and labels, composer "Public on GitHub" without images, lock with reason, no diagnostics or blocking in `/support/:id`; section "GitHub issues" in `/settings/in-app-support` |
| API | `channel`, `github` and `externalAuthor` in the shapes; `support_github_repos_list`/`_update`, `me_github_connection_get`/`_delete`; capability `support-github` (API level 3, not in demo mode) |
| Migration | `priv/repo/tenant_migrations/20261219175943_github_issues_inbox.exs` (additive) |
| Tests | `test/metriowl/support/github_{schema,scope,channel,sync,team,purge}_test.exs`, `test/metriowl/settings/github_hooks_test.exs`, `test/metriowl_web/support/github_{live,api}_test.exs`, `test/metriowl_web/settings/github_{hooks_live,webhook}_test.exs` |

Rules: unread = never opened or a user comment after the member's last read (reopening clears the read states);
team comments do not notify; comments taken over before a member connected the GitHub account become team messages on
connecting and in the hourly sync (`adopt_member_messages/2`); comments of the tenant's own GitHub App (automatic
messages) are skipped on the webhook echo; a switched-off repository keeps its conversations readable and locks replies and status. New issues land in the
feedback hub once: linked to an existing feedback item of the same issue, else in the built-in source `support_github`.

Audit events: `support.github_repo_enabled`, `support.github_repo_disabled`, `support.github_conversations_purged`,
`settings.github_webhook_configured`, `settings.github_client_secret_saved`, `settings.github_account_connected`,
`settings.github_account_disconnected`.

**Before a code rollback** below this change, delete the GitHub conversations of every tenant (the old code expects an
installation in every conversation). In the container (Coolify → Terminal, `bash`), per tenant id:

```
/app/bin/metriowl eval 'Application.load(:metriowl); {:ok, _} = Application.ensure_all_started([:crypto, :ssl, :postgrex, :ecto_sql, :ash_postgres]); Ecto.Migrator.with_repo(MetriOwl.Repo, fn _ -> IO.inspect(MetriOwl.Support.GitHubIssues.purge_tenant("<tenant-id>")) end)'
```

It answers `{:ok, %{conversations: n, repos: n, feedback_sources: n}}` and needs only the repo.

## Audit events

Names follow `support.<action>`: `support.reply_sent`, `support.note_added`, `support.status_changed`,
`support.assigned`, `support.installation_blocked`, `support.installation_unblocked`, `support.conversation_deleted`,
`support.settings_changed`, `support.installation_erased`, `support.known_issue_linked`, `support.known_issue_unlinked`. The usage-data
deletion audit entries (`product_analytics.installation_erased`, `product_analytics.app_data_erased`) carry the support
counts. Message texts and attachments never go into audit details.

## Known gaps (follow with later groups)

* The SDKs are finished in their own repositories (groups 11 and 12); the end-to-end check with the example apps is task 13.2.
* Push tokens and announcement receipts reference `support_installations` with `on_delete: :delete`; the erasure above
  covers them and reports `push_tokens` and `announcement_receipts` counts. Announcements are team content and stay
  when usage data is erased; destroying an app removes them and their images (`Changes.EraseFilesOnAppDestroy`).
* Task 5.7: navigation entries and rendering in both themes/languages are covered by LiveView tests; the visual check
  in the browser pane is still to be done by hand.
