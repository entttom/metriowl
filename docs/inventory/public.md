# Inventory: Public interfaces + worker (Phase 0)

## Items

| Kind | TS source | Elixir target | Notes |
|---|---|---|---|
| page | src/app/feedback/page.tsx | ReviewRelayWeb.IntelligenceLive.Feedback | MOVE→Intelligence. Internal feedback hub (requireUser), Inbox + Feature-request tabs. Not public. |
| page | src/app/help/[tenant]/[token]/page.tsx | ReviewRelayWeb.PublicLive.Handoff (`/help/:tenant/:token`) | Public, no session. 404 unknown tenant/token; warning when expired/closed. Multipart form → /api/public/handoff. |
| route | src/app/api/feedback/route.ts | IntelligenceLive.Feedback events | MOVE→Intelligence. Form `action=` dispatch (sync/source_*/add/status/link/decision). |
| route | src/app/api/health/route.ts | ReviewRelayWeb.HealthController | GET, no auth, control-DB check, 200/503 JSON. |
| route | src/app/api/live/route.ts | ReviewRelayWeb.LiveRevisionController | Session GET `{revision}`; PubSub replaces it internally; keep endpoint. |
| route | src/app/api/mcp/route.ts | ReviewRelayWeb.MCPController | JSON-RPC 2.0 POST; Bearer + tenant header; endpoint scope analytics:read + per-tool scopes. |
| route | src/app/api/offline/sync/route.ts | ReviewRelayWeb.OfflineSyncController | Session + same-origin; idempotent by op UUID; manual_draft (optimistic editVersion) and note. |
| route | src/app/api/public/handoff/[tenant]/[token]/route.ts | ReviewRelayWeb.Public.HandoffController :submit | Public multipart POST, attachment ≤8MB magic-byte sniffed, redirect + flash. |
| route | src/app/api/push/public-key/route.ts | ReviewRelayWeb.PushController :public_key | MOVE→Notifications. Session GET `{enabled,publicKey}`. |
| route | src/app/api/telemetry/ingest/[tenant]/[integrationId]/route.ts | ReviewRelayWeb.TelemetryIngestController | Shared-secret bearer, ≤2MB, ≤500 signals, `{accepted}`. |
| route | src/app/api/v1/analytics/route.ts | ReviewRelayWeb.API.V1.AnalyticsController | analytics:read; per-app aggregates. |
| route | src/app/api/v1/incidents/route.ts | ReviewRelayWeb.API.V1.IncidentsController | incidents:read; LIMIT 500 before app-access filter. |
| route | src/app/api/v1/reviews/[id]/notes/route.ts | ReviewRelayWeb.API.V1.NotesController | notes:write; viewers 403; 201 `{data}`. |
| route | src/app/api/v1/reviews/[id]/responses/route.ts | ReviewRelayWeb.API.V1.ResponsesController | reviews:publish + admin; quality gate 409; store failure 502. |
| route | src/app/api/v1/reviews/route.ts | ReviewRelayWeb.API.V1.ReviewsController | reviews:read; cursor `createdAt|id`, limit 1..200. |
| route | src/app/share/evidence/[tenant]/[token]/route.ts (+ [tenant]/route.ts → 404) | ReviewRelayWeb.Public.EvidenceShareController | GET page / POST password form; noindex, no-referrer. |
| lib | src/lib/evidence-sharing.ts | ReviewRelay.Public.EvidenceSharing | scrypt Node defaults (N16384,r8,p1,32B) for share passwords; rate limits per client + share. |
| lib | src/lib/feedback-automation.ts | MOVE→Intelligence | Barrel re-export. |
| lib | src/lib/feedback-hub.ts | MOVE→Intelligence ReviewRelay.Intelligence.FeedbackHub | External sources, competitors via Apple RSS, inbox. Hourly. |
| lib | src/lib/feedback/feature-requests.ts | MOVE→Intelligence | Detection (500/run), GitHub state sync. |
| lib | src/lib/feedback/followups.ts | MOVE→Intelligence | Follow-up campaigns, every 60s (batch 5). |
| lib | src/lib/feedback/rating-uplift.ts | MOVE→Intelligence | Automation page. |
| lib | src/lib/feedback/triage.ts | MOVE→Intelligence | Triage rules; applyTriageRules every 60s in a transaction. |
| lib | src/lib/offline-queue-client.ts | assets/js/hooks/offline_queue.js | Keep IndexedDB "reviewrelay-offline" v1, store "operations". |
| lib | src/lib/public-rate-limit.ts | ReviewRelay.Public.RateLimit (+ PublicRateLimit resource) | Per-tenant table public_rate_limits (rate_key PK, attempts, window_started_at, locked_until). |
| lib | src/lib/public-url.ts | ReviewRelayWeb.PublicURL | REVIEWRELAY_BASE_URL → REVIEWRELAY_BASE_URL → NEXT_PUBLIC_BASE_URL → X-Forwarded-Host/Proto. |
| lib | src/lib/support-handoff.ts | ReviewRelay.Public.SupportHandoffs | Token sha256, code RR-XXXXXXXX, TTL 14d (1..90), submission rate limits. |
| lib | src/lib/telemetry.ts | ReviewRelay.Public.Telemetry | Sentry/Crashlytics sync 15m, generic ingest, review↔signal correlation. |
| table | evidence_share_links | ReviewRelay.Public.EvidenceShareLink | token_hash unique, password salt/hash, expires/revoked, FK evidence_packs cascade. |
| table | support_handoffs | ReviewRelay.Public.SupportHandoff | token hash + display_code unique; state open/submitted/closed/expired. |
| table | support_handoff_submissions | ReviewRelay.Public.SupportHandoffSubmission | email_encrypted, details, device, app_version, attachment_*. |
| table | telemetry_integrations | ReviewRelay.Public.TelemetryIntegration | provider sentry/crashlytics/generic; auth_encrypted, ingest_secret_hash. |
| table | telemetry_signals | ReviewRelay.Public.TelemetrySignal | Upsert on (integration_id, external_id). |
| table | review_telemetry_correlations | ReviewRelay.Public.ReviewTelemetryCorrelation | UNIQUE(review_id, telemetry_signal_id), score, reason. |

## Worker (src/worker.ts)

| Kind | TS source | Elixir target | Notes |
|---|---|---|---|
| worker | reconcileTenants | ReviewRelay.Workers.TenantReconciler (GenServer) | 30s + boot; REVIEWRELAY_TENANT_ID limits to one tenant. |
| worker | tenantStillEnabled guard | check in every job perform/1 | Disabled/deleted tenant → discard job, stop bots. |
| worker | runDelivery | ReviewRelay.Workers.Delivery (per tenant, 15s) | queue delivery, limit 4, unique per tenant. |
| worker | delivery: new review / SLA / draft-ready notifications | Delivery step 1 | Notifications area. |
| worker | delivery: processWebhookEventBridge | Delivery step 2 | |
| worker | delivery: emails, push, telegram notifications | Delivery step 3 | in that order. |
| worker | delivery: processDailyDigests | Delivery step 4 | digest code decides due-ness. |
| worker | delivery: processWebhookDeliveries(25) | Delivery step 5 (last) | |
| worker | runProcessing | ReviewRelay.Workers.Processing (per tenant, 60s) | queue processing, limit 3; forced run at tenant start. |
| worker | pollAllReviews + pollAllGooglePlayReviews + mapReviewVersions | ReviewRelay.Workers.StorePoll | when runtime pollIntervalSeconds elapsed. |
| worker | syncAllReleaseNotes | ReviewRelay.Workers.ReleaseNotesSync | every 6h, right after a store poll. |
| worker | processReviewEnrichment(8), processAutomaticReviewClassifications | Processing steps | 60s. |
| worker | applyTriageRules, detectProductIncidents, detectFeatureRequests, processTrendAlerts | Processing steps | 60s. |
| worker | syncGithubIssueStates, syncFeatureRequestGithubStates | Processing steps | 60s. |
| worker | processFollowupCampaigns(5), processDraftBacktranslations(5) | Processing steps | 60s. |
| worker | syncSupportTickets(20) → runExtensionAutomation | SupportTicketSync + ExtensionAutomation | tickets 60s (each ≤ every 15m); draft explanations 60s, telemetry 15m, abuse 10m, issue links 15m, release gates 10m, service status 10m, external backup 1h, restore check 6h. |
| worker | processStyleLearning(40) | StyleLearning | 10m. |
| worker | runAdvancedIntelligence + applySeveritySla | AdvancedIntelligence | 10m; SLA after advanced. |
| worker | runScheduledInsights + runV7Governance | InsightRun | 1h. |
| worker | pollAllCompetitors + pollAllFeedbackSources | ExternalFeedbackPoll | 1h. |
| worker | processCollaborationNotifications(20) | CollaborationNotify | 5m. |
| worker | runScheduledRestoreDrill | RestoreCheck | 1h. |
| worker | ensureTelegramLoops | ReviewRelay.Telegram.BotSupervisor | 10s discovery per tenant. |
| worker | runTelegramLoop | ReviewRelay.Telegram.Poller | getUpdates timeout 30s, retry 5s, offset committed before handling; deleteWebhook + setMyCommands on token change; debug:ping, debug:ai. |

## Components

| Kind | TS source | Elixir target | Notes |
|---|---|---|---|
| component | public/sw.js | priv/static/sw.js | cache "reviewrelay-static-v5"; push `{title,body,url,tag}`; same-origin click URLs. |
| component | public/offline.js + offline.html | priv/static | language from reviewrelay_locale cookie. |
| component | public/manifest.webmanifest + icons | priv/static | |
| component | PwaRegister.tsx | assets/js/app.js | register /sw.js when isSecureContext. |
| component | OfflineReviewComposer.tsx + offline queue | hook OfflineComposer | per-review blocking; sync on online/mount; expectedVersion = base + queued count. |
| component | LiveActions.tsx | PubSub + hook | /api/live polling replaced by PubSub. |
| component | NetworkStatus.tsx | component + hook | offline banner, "Back online" 4s. |

## Porting notes

**Shared /api/v1 + MCP auth**: `Authorization: Bearer rr_<43 base64url>` + `X-ReviewRelay-Tenant: <slug>` (also `X-ReviewRelay-Tenant`, lowercased). sha256 hex of full token in `api_tokens.token_hash`; enabled, user enabled, not revoked/expired, scope in `scopes_json`; updates `last_used_at`; `token_prefix` = first 12 chars. Any failure: 401 `{"error":"unauthorized","detail":"A valid bearer token with scope <scope> and X-ReviewRelay-Tenant header is required."}` + `WWW-Authenticate: Bearer`, `Cache-Control: no-store`. Scopes: reviews:read, analytics:read, incidents:read, usage:read (product analytics, `/api/v1/usage/*` and the MCP `usage_*` tools – see `docs/PRODUCT_ANALYTICS.md`), notes:write, reviews:publish (admin only). No rate limits. CSRF-exempt: `^/api/(v1/|mcp|telemetry/ingest/|collaboration/slack/|health)`. App access via accessibleAppIds (nil = all).

**GET /api/v1/reviews**: `limit` (50, 1..200), `before` (`"<createdAt>|<id>"` or bare timestamp), `appId`, `source`. Order COALESCE(apple_created_at, created_at) DESC, id DESC. `{data:[{id,appId,source,externalReviewId,rating,title,body,reviewer,territory,appVersion,platform,status,spamState,detectedLanguage,createdAt,publishedResponse}], nextBefore}` (nextBefore only when page full). Inaccessible app → `{data:[],nextBefore:null}`.

**GET /api/v1/analytics**: `{data:[{appId,appName,reviewCount,averageRating,lowRatingCount,respondedCount,responseRate,lowRatingShare}]}` by app name; low = rating ≤2; responded = published_response_body not null.

**GET /api/v1/incidents**: `{data:[{id,appId,title,summary,status,severity,appVersion,reviewCount,knownIssueId,githubIssueUrl,createdAt,updatedAt}]}`; open, monitoring, rest; updated_at DESC; LIMIT 500.

**POST /api/v1/reviews/:id/notes**: JSON `{body}` ≤10000. 404 not_found; 403 forbidden (viewer detail "Viewer accounts cannot add notes."); 415 content_type_required; 413 payload_too_large (>20000); 400 invalid_json/body_required/body_too_long. 201 `{data:{id,reviewId,body,createdAt}}`; audit `review.note_added`, actor `api:<tokenId>`.

**POST /api/v1/reviews/:id/responses**: non-admin 403 "Publish tokens must belong to an admin user."; body `{body, acknowledgeWarning?, overrideBlock?, overrideReason?(≥8)}`; content-length 32000; body ≤ `app.responseMaxChars || 5970` else 400 `{error:"body_too_long",maxChars}`. Quality gate first: 409 `quality_gate_warning` (`qualityGate`, `detail`) / `quality_gate_blocked`. Inserts review_drafts (source "api", humanInstruction "public-api"), publishReviewResponse. 201 `{data:{reviewId,draftId,versionNumber,responseId,state,qualityGate:{id,status},approval}}`; 502 `{error:"publish_failed",detail,draftId,versionNumber}`. no-store.

**MCP POST /api/mcp**: 1) Content-Type JSON else -32600; 2) >128000 bytes -32002; 3) parse error -32700 id null; 4) auth last (REST 401 shape). Errors HTTP 200. No batch/GET/SSE. `initialize` → `{protocolVersion:"2025-06-18",capabilities:{tools:{}},serverInfo:{name:"ReviewRelay",version}}`; `notifications/initialized` → 204; `tools/list` filtered by scopes; `tools/call {name,arguments}`; else -32601. Unknown tool -32602; missing scope -32001 `"<a> and <b> scope required"` data `{requiredScopes,missingScopes}`; tool error -32000. Success `{content:[{type:"text",text:JSON}],structuredContent:v}`.

| Tool | Extra scopes | Inputs | Output |
|---|---|---|---|
| reviews_search | reviews:read | query (req, ≤2000), limit 1..100 (50) | searchReviewsNaturalLanguage |
| product_analyst | reviews:read + incidents:read | question (req, ≤4000) | askProductAnalyst |
| apps_health | – | {} | `{app_id,name,score,components_json,updated_at}` |
| incidents_list | incidents:read | {} | `{id,app_id,app_name,title,summary,status,severity,review_count,confidence_score,root_cause_hypothesis}` not resolved, limit 500 |
| knowledge_graph | per root | type ≤80, id ≤200, depth 1..3 (2) | review root needs reviews:read, incident root incidents:read; strip invisible nodes; app filter |
| executive_briefs | – | {} | `b.*` + app_name, limit 50 |
| review_add_note | notes:write | reviewId, body ≤10000 | `{ok:true,id,createdAt}`; viewers error; actor `mcp:<tokenId>` |

**Telemetry ingest**: secret via `Authorization: Bearer`, `X-ReviewRelay-Secret` or `X-ReviewRelay-Secret`; 32 random bytes base64url, stored sha256 hex, timing-safe. Payload array, `{signals:[…]}` or single object; fields id|externalId, kind ("issue"), title (req), fingerprint, appVersion|version, severity, eventCount|count, affectedUsers, firstSeenAt, lastSeenAt, url (http(s) only). `{accepted:n}`, then correlation (14 days, score ≥0.25). Plain-text errors: 413 "Payload too large" (>2MB) / "Too many signals" (>500); 415 "Unsupported media type" (empty CT ok); 404 "Not found"; 401 "Unauthorized" (missing, >512 chars, wrong); 400 "Bad request".

**Support handoff**: token 32B base64url (sha256), code `RR-` + 8 hex upper; TTL 14d (1..90); URL `{base}/help/{slug}/{token}`; lazy `expired`. Form: details (req ≤10000), email (≤254, regex, encrypted), device ≤300, appVersion ≤100, attachment PNG/JPEG/WEBP/PDF by magic ≤8MB → `<dataDir>/tenant-files/<tenantId>/handoff/<uuid>.bin` 0600. Request cap 9MB (413). Rate: 25 total, 5/15min, ≥15s apart. Unknown tenant 404; expired/closed 410 "Link expired"; else redirect back with flash, `Referrer-Policy: no-referrer`.

**Evidence share**: token `rrshare_` + 24B base64url (sha256); optional password ≤256 scrypt + 16B hex salt; expiry; revoked per pack. URL `{BASE_URL}/share/evidence/{slug}/{token}`. GET page, POST password (≤4096 bytes). 404 invalid/expired/revoked, 403 wrong password, 429 + Retry-After. 8 failures/15min per share+IP → 30min lock; backstop 200/60min per share → 60min lock.

**Others**: `GET /api/health` → `{ok,service:"reviewrelay",controlDb:"ok"|"error",setupRequired,tenantIsolation:"physical",time}` 200/503 (exception: no setupRequired/tenantIsolation). `GET /api/live` (session) → `{revision}` (JSON string of 4 `{updated,count}` for reviews.updated_at, apps.updated_at, notifications.updated_at, review_label_assignments.created_at); 401 `{error:"Unauthorized"}`. `GET /api/push/public-key` → `{enabled,publicKey|null}`. `POST /api/offline/sync`: `{id (UUIDv4 = draft/note id), type manual_draft|note, reviewId, body, expectedVersion}` → `{ok:true,type,draftId,versionNumber,editVersion}` / `{ok:true,type,noteId,mentions,editVersion}`, replay adds `duplicate:true`; errors `{ok:false,error}` 400/401/403/404/409 (`conflict:true,currentEditVersion`)/413/415; 32000 bytes, body ≤10000, draft ≤ responseMaxChars, note ≤4000.

**Tests**: review-regression-test.ts (v1 cursor + app filter, viewer note 403, MCP initialize/tools filtering/scope denial/knowledge-graph leak, evidence-share rate limit, worker guards); web-security-test.ts (CSRF exemptions for /api/v1, /api/mcp, /api/telemetry/ingest, /api/health, /sw.js); tenancy-test.ts (per-tenant tables, worker schedules per tenant). No e2e test for telemetry ingest or handoff POST.
