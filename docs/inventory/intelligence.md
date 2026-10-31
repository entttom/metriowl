# Inventory: Intelligence & AI (Phase 0)

## Items

| Kind | TS source | Elixir target | Notes |
|---|---|---|---|
| page | src/app/analytics/page.tsx | ReviewRelayWeb.IntelligenceLive.Analytics | tabs overview/reports/team; event insights_run. |
| page | src/app/insights/page.tsx | redirect → /analytics?tab=reports | permanent; keeps query. |
| page | src/app/intelligence/advanced/page.tsx | redirect (TAB_TARGETS map) | by ?tab or Referer; temporary. |
| page | src/app/intelligence/analyst/page.tsx | ReviewRelayWeb.IntelligenceLive.Analyst | analyst Q&A, facts, policy/SLA simulation, evidence shares, predictive dashboard; collab channel CRUD. |
| page | src/app/intelligence/automation/page.tsx | ReviewRelayWeb.IntelligenceLive.Automation | triage rules, follow-ups, rating uplift, watchlists/outage/guardrails, approval rules. |
| page | src/app/intelligence/incidents/[id]/page.tsx | ReviewRelayWeb.IntelligenceLive.IncidentShow | timeline, graph, decisions, evidence packs. |
| page | src/app/intelligence/page.tsx | ReviewRelayWeb.IntelligenceLive.Index | tabs incidents/releases/signals/status. |
| page | src/app/onboarding/page.tsx | ReviewRelayWeb.OnboardingLive | MOVE→Server. Setup wizard. |
| page | src/app/openai/page.tsx | ReviewRelayWeb.IntelligenceLive.AiSettings | key/model/prompt, budget, prices, privacy, brand rules, style suggestions, cost dashboard. |
| page | src/app/operations/page.tsx | redirect → /intelligence?tab=status | permanent. |
| page | src/app/platform/page.tsx | redirect → /settings | permanent. |
| page | src/app/reviews/[id]/operations/page.tsx | ReviewRelayWeb.ReviewsLive.Operations | MOVE→Reviews. telemetry, issue sync, handoff, draft explanation. |
| page | src/app/feedback/page.tsx | ReviewRelayWeb.FeedbackLive.Index | inbox / feature requests tabs. |
| route | src/app/api/debug/openai/route.ts | SettingsLive.Debug "openai_test" | AI.OpenAI.test_connection. |
| route | src/app/api/intelligence/advanced/route.ts | events in IntelligenceLive.* / FeedbackLive | 21 actions (competitor/feedback/watchlist/outage/guardrails/metadata/roadmap/decision/evidence_pack/run_now). |
| route | src/app/api/intelligence/analyst/route.ts | IntelligenceLive.Analyst events | fact_save/reject, refresh, policy_sim/sla_sim, share_*; collab_* (Notifications resources). |
| route | src/app/api/intelligence/automation/route.ts | IntelligenceLive.Automation / FeedbackLive events | triage_save/delete, followup_create, feature_update, feature_github. |
| route | src/app/api/intelligence/route.ts | IntelligenceLive.Index / IncidentShow events | incident_{monitor,promote,resolve,github}, known_issue_{create,update,github}. |
| route | src/app/api/labels/create/route.ts | TemplatesLive.Index "label_create" | admin. |
| route | src/app/api/labels/update/route.ts | TemplatesLive.Index "label_update" | admin. |
| route | src/app/api/onboarding/route.ts | OnboardingLive events | MOVE→Server. skip/resume/dismiss/restore/welcome_dismiss. |
| route | src/app/api/openai/save/route.ts | AiSettings "save_openai" (+OnboardingLive) | encrypted key; first save needs key ≥20; budget. |
| route | src/app/api/operations/route.ts | brand_* in AiSettings; backup/telemetry/status/issue → Server | step-up. |
| route | src/app/api/platform/route.ts | privacy_save/ai_price_save/style_decide in AiSettings; insights_run in Analytics; rest (Google, OIDC, tokens, webhooks, support, approvals) → Server/Auth/Notifications pages | step-up. |
| route | src/app/api/reviews/labels/classify/route.ts | ReviewsLive.Tools "classify" | MOVE→Reviews. assignee or admin. |
| route | src/app/api/reviews/labels/set/route.ts | ReviewsLive.Tools "set_label" | MOVE→Reviews. |
| route | src/app/api/reviews/operations/route.ts | ReviewsLive.Operations events | MOVE→Reviews. detail_request, issue_create. |
| route | src/app/api/feedback/route.ts | FeedbackLive.Index events | add/decision/link/status/source_*/sync. |
| lib | src/lib/advanced-intelligence.ts | ReviewRelay.Intelligence.Advanced | severity/churn/billing, phrase trends, cross-app, draft quality, guardrail/outage context. |
| lib | src/lib/ai-budget.ts | ReviewRelay.AI.Budget | monthly limit + reservations under advisory lock. |
| lib | src/lib/ai-privacy.ts | ReviewRelay.AI.Privacy | regex redaction before every call. |
| lib | src/lib/ai-usage.ts | ReviewRelay.AI.Usage | run_budgeted, usage, cost dashboard, prices. |
| lib | src/lib/analytics.ts | ReviewRelay.Intelligence.Analytics | buckets, detect_trends (7d vs 28d), similar reviews. |
| lib | src/lib/brand-rules.ts | ReviewRelay.Intelligence.BrandRules | 5 kinds; prompt context; violations for gate. |
| lib | src/lib/dashboard.ts | ReviewRelay.Reviews.Dashboard | MOVE→Reviews. |
| lib | src/lib/draft-explanations.ts | ReviewRelay.Intelligence.DraftExplanations | deterministic facts; backfill 100/min. |
| lib | src/lib/http-feedback.ts | ReviewRelayWeb.Feedback (friendly_error) | MOVE→Server (shared). |
| lib | src/lib/insight-engine.ts | ReviewRelay.Intelligence.InsightEngine | hourly reports, graph, predictive. |
| lib | src/lib/intel-i18n.ts | ReviewRelayWeb.IntelI18n | localizes stored German intel text; tested. |
| lib | src/lib/knowledge-graph.ts | ReviewRelay.Intelligence.KnowledgeGraph | nodes/edges/facts, expiry/rejection, provenance. |
| lib | src/lib/onboarding.ts | ReviewRelay.Onboarding | MOVE→Server. 8 steps. |
| lib | src/lib/openai-models.ts | ReviewRelay.AI.Models | model list, prices, default gpt-5.6-luna, price date 2026-08-26. |
| lib | src/lib/openai.ts | ReviewRelay.AI.OpenAI + ReviewRelay.AI.Drafts | Responses API: draft, classify, translate, test, transcription. |
| lib | src/lib/predictive-intelligence.ts | ReviewRelay.Intelligence.Predictive | release risk, briefs, adoption, health, executive/board packs, adaptive threshold. |
| lib | src/lib/product-analyst.ts | ReviewRelay.Intelligence.ProductAnalyst | NL query plan (AI + regex fallback), answer with evidence, simulations. |
| lib | src/lib/product-intelligence.ts | ReviewRelay.Intelligence.ProductIntelligence | known issues, incident detection, GitHub create/sync, release health. |
| lib | src/lib/response-memory.ts | ReviewRelay.AI.ResponseMemory | cosine ≥0.12 over 500 responses, top 4. |
| lib | src/lib/review-enrichment.ts | ReviewRelay.AI.Enrichment | spam/language, translation, backtranslation, Jaccard dup ≥0.92. |
| lib | src/lib/review-labels.ts | ReviewRelay.Intelligence.Classification | auto-classify queue (review_classification_state). |
| lib | src/lib/severity-triage.ts | ReviewRelay.Intelligence.SeveritySla | ≥55 escalates; idempotent. |
| lib | src/lib/style-learning.ts | ReviewRelay.Intelligence.StyleLearning | diff AI draft vs published; 4 rules. |
| lib | src/lib/text-stopwords.ts | ReviewRelay.Intelligence.Stopwords | de/en. |
| lib | src/lib/ui-labels.ts | ReviewRelayWeb.UILabels | shared de/en labels (foundation). |
| lib | src/lib/v7-governance.ts | ReviewRelay.Intelligence.Governance | adaptive incident state, pre-release risk, contradictions, brief delivery. |
| lib | src/lib/voc-context.ts | ReviewRelay.AI.VocContext | prompt context. |
| lib | src/lib/voc-management.ts | ReviewRelay.Intelligence.VocManagement | watchlists, outage, roadmap, decisions, guardrails, metadata, evidence packs. |
| lib | src/lib/feedback-automation.ts | (barrel) | |
| lib | src/lib/feedback-hub.ts | ReviewRelay.Intelligence.FeedbackHub | competitor iTunes RSS, sources (GitHub incremental), inbox. |
| lib | src/lib/feedback/feature-requests.ts | ReviewRelay.Intelligence.FeatureRequests | Jaccard ≥0.24, 500/run, GitHub sync. |
| lib | src/lib/feedback/followups.ts | ReviewRelay.Intelligence.Followups | fixed known issue; AI drafts 5/run. |
| lib | src/lib/feedback/rating-uplift.ts | ReviewRelay.Intelligence.RatingUplift | |
| lib | src/lib/feedback/triage.ts | ReviewRelay.Intelligence.Triage | first match; never downgrade auto escalation. |
| lib | src/lib/abuse-detection.ts | ReviewRelay.Intelligence.AbuseDetection | 24h vs 28d baseline (rating_spike, duplicate_text, territory); 10 min. |
| table | openai_settings | ReviewRelay.Intelligence.OpenaiSetting | singleton; encrypted key. |
| table | review_labels | ReviewRelay.Intelligence.ReviewLabel | seeds bug, crash, login, performance, pricing, feature-request, ui, support, praise, other. |
| table | known_issues | ReviewRelay.Intelligence.KnownIssue | investigating/in_progress/fixed. |
| table | incidents | ReviewRelay.Intelligence.Incident | incident_key app:label:version. |
| table | incident_reviews | ReviewRelay.Intelligence.IncidentReview | |
| table | triage_rules | ReviewRelay.Intelligence.TriageRule | |
| table | triage_rule_applications | ReviewRelay.Intelligence.TriageRuleApplication | |
| table | review_triage_state | ReviewRelay.Intelligence.ReviewTriageState | rule_id NULL = auto escalation. |
| table | feature_requests | ReviewRelay.Intelligence.FeatureRequest | |
| table | feature_request_reviews | ReviewRelay.Intelligence.FeatureRequestReview | unique review_id. |
| table | known_issue_reviews | ReviewRelay.Intelligence.KnownIssueReview | |
| table | followup_campaigns | ReviewRelay.Intelligence.FollowupCampaign | |
| table | followup_campaign_reviews | ReviewRelay.Intelligence.FollowupCampaignReview | |
| table | response_style_suggestions | ReviewRelay.Intelligence.ResponseStyleSuggestion | unique (app_id, key). |
| table | ai_privacy_settings | ReviewRelay.Intelligence.AiPrivacySetting | singleton. |
| table | ai_usage | ReviewRelay.Intelligence.AiUsage | also reservations (`__budget_reservation__:<op>`). |
| table | ai_model_prices | ReviewRelay.Intelligence.AiModelPrice | budget in row `__reviewrelay_monthly_budget__`. |
| table | insight_reports | ReviewRelay.Intelligence.InsightReport | |
| table | review_translations | ReviewRelay.Intelligence.ReviewTranslation | |
| table | review_insights | ReviewRelay.Intelligence.ReviewInsight | |
| table | incident_intelligence | ReviewRelay.Intelligence.IncidentIntelligence | |
| table | release_watchlists | ReviewRelay.Intelligence.ReleaseWatchlist | |
| table | outage_modes | ReviewRelay.Intelligence.OutageMode | one active per app. |
| table | competitor_apps | ReviewRelay.Intelligence.CompetitorApp | |
| table | competitor_reviews | ReviewRelay.Intelligence.CompetitorReview | |
| table | feature_roadmap_links | ReviewRelay.Intelligence.FeatureRoadmapLink | |
| table | evidence_packs | ReviewRelay.Intelligence.EvidencePack | |
| table | product_decisions | ReviewRelay.Intelligence.ProductDecision | |
| table | known_issue_app_links | ReviewRelay.Intelligence.KnownIssueAppLink | |
| table | phrase_trends | ReviewRelay.Intelligence.PhraseTrend | |
| table | release_evidence | ReviewRelay.Intelligence.ReleaseEvidence | |
| table | draft_quality_scores | ReviewRelay.Intelligence.DraftQualityScore | |
| table | feedback_sources | ReviewRelay.Intelligence.FeedbackSource | |
| table | feedback_items | ReviewRelay.Intelligence.FeedbackItem | |
| table | feedback_links | ReviewRelay.Intelligence.FeedbackLink | |
| table | cross_app_signals | ReviewRelay.Intelligence.CrossAppSignal | |
| table | policy_guardrails | ReviewRelay.Intelligence.PolicyGuardrail | |
| table | app_metadata_expectations | ReviewRelay.Intelligence.AppMetadataExpectation | |
| table | knowledge_nodes | ReviewRelay.Intelligence.KnowledgeNode | |
| table | knowledge_edges | ReviewRelay.Intelligence.KnowledgeEdge | |
| table | knowledge_facts | ReviewRelay.Intelligence.KnowledgeFact | rejected fact must not return. |
| table | review_v7_insights | ReviewRelay.Intelligence.ReviewV7Insight | |
| table | investigation_briefs | ReviewRelay.Intelligence.InvestigationBrief | |
| table | release_risk_scores | ReviewRelay.Intelligence.ReleaseRiskScore | NULL platform unique (coalesce index). |
| table | draft_intelligence | ReviewRelay.Intelligence.DraftIntelligence | |
| table | simulation_runs | ReviewRelay.Intelligence.SimulationRun | |
| table | executive_briefs | ReviewRelay.Intelligence.ExecutiveBrief | |
| table | board_packs | ReviewRelay.Intelligence.BoardPack | |
| table | feature_adoption_snapshots | ReviewRelay.Intelligence.FeatureAdoptionSnapshot | |
| table | app_health_scores | ReviewRelay.Intelligence.AppHealthScore | |
| table | brand_rules | ReviewRelay.Intelligence.BrandRule | |
| table | ai_draft_explanations | ReviewRelay.Intelligence.AiDraftExplanation | |
| table | onboarding_flags | ReviewRelay.Settings.OnboardingFlag | MOVE→Server. |
| table | review_classification_state | ReviewRelay.Intelligence.ReviewClassificationState | |
| table | response_audits | ReviewRelay.Intelligence.ResponseAudit | |
| table | abuse_signals | ReviewRelay.Intelligence.AbuseSignal | |

## Components

| Kind | TS source | Elixir target | Notes |
|---|---|---|---|
| component | src/components/intelligence/IncidentsTab.tsx | IntelligenceComponents.incidents_tab/1 | |
| component | src/components/intelligence/ReleasesTab.tsx | IntelligenceComponents.releases_tab/1 | |
| component | src/components/intelligence/SignalsTab.tsx | IntelligenceComponents.signals_tab/1 | |
| component | src/components/intelligence/StatusTab.tsx | IntelligenceComponents.status_tab/1 | |
| component | src/components/intelligence/shared.tsx | IntelligenceComponents.decision_form/1 | |
| component | src/components/insights/AnalyticsOverview.tsx | AnalyticsComponents.overview/1 | |
| component | src/components/insights/AnalyticsReports.tsx | AnalyticsComponents.reports/1 | |
| component | src/components/insights/Charts.tsx | ReviewRelayWeb.ChartComponents | SVG charts. |
| component | src/components/insights/event-labels.ts | ReviewRelayWeb.AuditLabels | shared (foundation/Auth). |
| component | src/components/insights/LegacyHashRedirect.tsx | hook | |
| component | src/components/automation/DetectionSections.tsx | AutomationComponents.detection/1 | |
| component | src/components/automation/ApprovalRules.tsx | AutomationComponents.approval_rules/1 | approval policies (Notifications resource). |
| component | src/components/feedback/FeatureRequests.tsx | FeedbackComponents.feature_requests/1 | |
| component | src/components/feedback/FeedbackInbox.tsx | FeedbackComponents.inbox/1 | |

## Porting notes

- **OpenAI**: only `POST /v1/responses` `{model, instructions, input, max_output_tokens}`; join `output[].content[].text` where type output_text. JSON by prompt; lenient parse (strip fences, first `[...]`/`{...}`). Ops/max tokens: connection_test 500, draft/draft_revision 1200, classification 300 (array of enabled slugs ≤5), translation 1400, review_enrichment 300 (`{language, state, score, reason}`), review_translation 1400, draft_backtranslation 1400, review_query_plan 400 (regex fallback), product_analyst 1400 (`{answer, evidence[], caveats[]}`, evidence only if type:id supplied; payload ≤100k chars), quality_gate 700. Model `app.model_override || settings.model`; planner/analyst settings.model. Timeout 120s, 1 retry. Transcription `POST /v1/audio/transcriptions` multipart model `gpt-transcribe` ≤25MB, refused when budget enabled. Draft prompt order: store, app, bundle, version, rating, territory, redacted reviewer/title/body, app knowledge, brand rules, known issues, release notes, VoC context, style rules, response memory, human instruction, previous draft; longer than response_max_chars rejected.
- **Budget**: limit + warning % in ai_model_prices row `__reviewrelay_monthly_budget__` (input = limit, output = warning%, default 80); limit $0.01–$1M; warning 1–100. Estimate: input tokens = UTF-8 bytes + 512, output = max_output_tokens. Unknown/zero price with active limit → block. Reservation in serialized tx: delete reservations >15 min; spent (UTC month, excl. reservations) + reserved; throw if spent ≥ limit or spent+reserved+estimate > limit; insert ai_usage `__budget_reservation__:<op>`; release in finally. Usage: real tokens × price. Status warning ≥ warning%, exceeded ≥ limit. Prices seeded from model suggestions.
- **Privacy** (when enabled, default on): email → `[EMAIL]`, phone `(?<!\w)(?:\+?\d[\d\s().\/-]{6,}\d)(?!\w)` → `[PHONE]`, order → `[ORDER_ID]`, account → `[ACCOUNT_ID]`, ≤30 custom regex lines → `[REDACTED]` (invalid ignored). Applied to nickname, title, body, instruction, previous draft, analyst question, matching reviews.
- **Processing order (60s)**: enrichment(8) → auto classification(10) → triage rules → incidents → feature requests → trend alerts → GitHub issue sync → feature request GitHub sync → follow-ups(5) → backtranslations(5) → support tickets(20) + extension automation (draft explanations backfill 100/min, telemetry, abuse, gates, status); every 10 min style learning(40), advanced intelligence + severity SLA; every 60 min insights (+ knowledge graph + predictive) + governance, competitors + feedback sources; every 5 min collaboration notifications.
- **Heuristics**: incidents — rating ≤3 last 7 days, label not praise/other, group app:label:version ≥3 (excl. reviews of resolved incident same key); critical if ≥5 or avg ≤1.8 else warning. Severity: base 1★ 38, 2★ 28, 3★ 12; + round(churn×0.35), billing +18, expectation +8, incident +18, outage +20; capped 20 if spam not clean/unchecked; 0–100. Churn 72 if words + 18 (1★) / 8 (2★). SLA ≥55 escalates; ≥80 urgent 1h else high 4h; route support if billing or churn ≥70; keep development; never downgrade. Adaptive threshold max(3, min(20, ceil(e7 + 2·√(e7+1)))). Trends: drop ≥0.75 (critical ≥1.25) with ≥3 per window; label spike ≥3 and ≥2× (critical ≥5, ≥3×). Feature requests Jaccard ≥0.24; duplicates ≥0.92; memory cosine ≥0.12. Style: concise when <72% length; apology removed; support invitation removed; fewer "!". Phrases 7d vs prior 7d top 40 count ≥2. Cross-app: label in ≥2 apps each ≥2 negatives in 7d; confidence 35 + 15·apps + 4·reviews.
- **Tests** (review-regression-test.ts): ~L36 feedback source poll; L336 severity SLA idempotence, backtranslation queue; L462 phrase-trend rerun, NULL-platform risk uniqueness, team reports, resolved incidents/rejected facts not resurrected; L502 adaptive vs manual incident status, triage not downgrading, intel-i18n; L524 stopwords + localized intel; L591 index queries, GitHub feedback cursor/comment budget, advancedInsightCandidates; L668 onboarding.
