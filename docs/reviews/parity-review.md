# Phase 4 – independent parity review (2026-10-31)

> **Historical document.** The port is finished and parity with the Node version is no longer a goal. The Elixir app
> itself is authoritative; new features and deliberate deviations are allowed (see [`AGENTS.md`](../../AGENTS.md)).

Read-only review by a fresh agent comparing the TS app with the Elixir port. Mapping: all 51 pages and all 111 API
routes have a counterpart; public/machine interfaces match (paths, methods, status codes, JSON keys, scopes) except
P1-1. Worker cadences match except the items below. 58 of 64 spot-checked ✅ rows were fully done.

## P1
1. `Publishing.publish_draft` returns `state:` (review status) and `store_state:`; callers (`controllers/public/v1_write_controllers.ex:165-203`, `telegram/handler_drafts.ex:305-320`, `notifications/collaboration.ex:533-560`, `live/notifications/approvals.ex:97`) read `state` as store state → wrong review status / `published_response_state`, REST 201 returns `published` instead of `PUBLISHED`, duplicate update + duplicate audit (store_publish already writes them). `approval_json` reads `:policy_name/:source` but `ApprovalPolicies.decide/4` returns `{required, policy_id, reason}` → `approval.policyName` always null. Test stub (`v1_api_test.exs:26-30`) hides it.
2. StorePoll (queue polling, also runs Processing) and Processing (queue processing) are unique per worker+queue → two passes per tenant can overlap (TS: one `processingRunning` flag). Use `unique: [fields: [:args], keys: [:tenant_id]]` or an advisory lock; test.
3. No restore in production: release has only migrate/rollback; add `Release.restore_tenant/…`, `Release.restore_server/…` + overlay scripts (TS `server-recovery-restore.ts`, `tenant-backup-restore.ts`: install key file, safety copy), and a db-check equivalent (integrity + login-directory consistency).
4. Settings automation clocks: fixed in the working tree (`Settings.Processing.from_scheduler/2`) – commit + test; restore test check 6 h (TS) vs hourly.
5. Offline composer: no "restore into composer" / "discard local copy" for conflicted/failed operations (TS `OfflineReviewComposer.tsx:62-84`); a conflicted op blocks later ops for that review forever.

## P2
- Open LiveViews keep old rights after user/tenant changes (also security finding 1).
- Inbox zero lets viewers claim (`reviews/inbox_zero.ex:107`; TS 403).
- Approvals page: gate warning/block not redirected to `/reviews/:id/quality-gate`; no `edit_version` (no stale 409); wrong success key.
- Quality-gate page keeps a stale editVersion after errors → every retry 409 (TS redirects to `/reviews/:id`).
- Reviews list: "select all N matching" never appears (BulkBar hook never sets `data-page-full`).
- Scheduler advances clocks/poll_at even when the Oban insert was dropped → due steps skipped for an interval.
- Telegram: transient DB error in reconcile stops all pollers of the tenant; audit actor bare `telegram` instead of `telegram:<id>` + user id.
- Chunked bodies only capped by the global 10 MB parser limit (also security finding 14).

## P3
Tenant toggle (no OIDC domain cache invalidation, no slug in audit, `{:ok,_} =` crashes in `server_tenants_live.ex:118`, `telegram/admin.ex:376`, create form keeps password); forms not reset after success (escalate, template/label create, feedback add/source); mention regex differs between count and notify; approval audit detail shape; untranslated gate messages; composer text/reset/required details; language name map; UTC vs server-local "done today"/day buckets; label description "" vs NULL; empty-title activity link; status filter order; classify only enabled labels; telegram target messages; runtime blank interval; `ReturnTo.safe/3` accepts `/feedback/../users`; machine_api `accepts ["json"]` may 406; offline sync numeric-string expectedVersion; v1 createdAt microseconds; unparsable `before` cursor; processing step order; scheduler/pollers on every node; demo seed test prints debug output; PORTING row names nonexistent `InsightsRedirectController`.

## TS checks without ExUnit test
db-test.ts:47-116 (CHECK constraints/FKs, partial unique `apps_connection_apple_unique`, RESTRICT on app delete), db-test.ts:133-136 (password hash checks), runtime-test.ts:21-29 (generated secrets stable – extract from runtime.exs), security-test.ts:52-58 (BASE_URL wins over spoofed X-Forwarded-Host), :136-137 (service account without private_key / invalid JSON), :38-44 (chunked body limit), :199-218 (server recovery restore), :46 hex reserved addresses, :139-141 upstream detail ≤300 chars; tenancy-test.ts:122-135 (restore rolls back on login-directory failure); web-security-test.ts :33 Origin null, :37 X-Forwarded-Host same origin, :40-42 scheme mismatch behind proxy, :44 default :443, :102 ReturnTo dot segments/`/feedbackx`/`javascript:`/newlines; review-regression-test.ts :169-180 passkey options leak checks, :317-327 disabled tenant rejects sessions/tokens/MCP and re-enable restores, :438-443 incident-reopen trigger, :600-610 index-plan guards; workers: real boolean clocks pass, no poll/processing overlap.
