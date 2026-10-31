# Inventory: Auth & Security (Phase 0)

## Items

| Kind | TS source | Elixir target | Notes |
|---|---|---|---|
| page | src/app/activity/page.tsx | ReviewRelayWeb.ActivityLive.Index | Admin; audit_logs feed, ?category=, actor/entity labels. |
| page | src/app/login/page.tsx | ReviewRelayWeb.AuthLive.Login | email+password → SessionController.create (trigger-action); passkey hook; SSO GET → OidcController.start. |
| page | src/app/login/verify/page.tsx | ReviewRelayWeb.AuthLive.LoginVerify | TOTP/recovery code → SessionController.verify_mfa; pending cookie. |
| page | src/app/security/page.tsx | ReviewRelayWeb.SecurityLive.Index | password change, sign out others/all, TOTP, passkeys. |
| page | src/app/server/login/page.tsx | ReviewRelayWeb.ServerAuthLive.Login | → SessionController.create_server + ServerPasskeyLogin hook. |
| page | src/app/server/login/verify/page.tsx | ReviewRelayWeb.ServerAuthLive.LoginVerify | → SessionController.verify_server_mfa. |
| page | src/app/server/security/page.tsx | ReviewRelayWeb.ServerLive.Security | server-admin security; recovery-kit export form (Server area). |
| page | src/app/settings/api/page.tsx | ReviewRelayWeb.SettingsLive.Api | tokens list/create (step-up)/revoke; webhooks + collab channels sections (Notifications). |
| page | src/app/settings/sso/page.tsx | ReviewRelayWeb.SettingsLive.Sso | OIDC settings (step-up); redirect URI `${base}/api/auth/oidc/callback`. |
| page | src/app/users/page.tsx | ReviewRelayWeb.UsersLive.Index | create, update, telegram_link; step-up inline; roles + app access. |
| route | src/app/api/auth/login/route.ts | ReviewRelayWeb.SessionController.create | login directory, constant-time reject, throttles, rehash; TOTP → pending cookie. |
| route | src/app/api/auth/login/verify/route.ts | SessionController.verify_mfa | pending ver; throttle `tenant:<tid>`+userId; IP bucket mfa. |
| route | src/app/api/auth/logout/route.ts | SessionController.delete | revoke jti, clear cookies, → /login or /server/login. |
| route | src/app/api/auth/oidc/callback/route.ts | ReviewRelayWeb.OidcController.callback | keep path `/api/auth/oidc/callback?tenant=`; state vs cookie constant-time; provider error never echoed. |
| route | src/app/api/auth/oidc/start/route.ts | OidcController.start | 200 HTML meta-refresh hand-off; identical failures; IP bucket oidc-start. |
| route | src/app/api/auth/passkey/options/route.ts | ReviewRelayWeb.PasskeyController.login_options | decoy options for unknown/throttled; signed handle as challengeId. |
| route | src/app/api/auth/passkey/verify/route.ts | PasskeyController.login_verify | sets session; tenant/user only from signed handle; 64KB. |
| route | src/app/api/auth/server-passkey/options/route.ts | ReviewRelayWeb.ServerPasskeyController.login_options | decoy seed `server:<email>`. |
| route | src/app/api/auth/server-passkey/verify/route.ts | ServerPasskeyController.login_verify | server session; control audit. |
| route | src/app/api/auth/server/login/route.ts | SessionController.create_server | throttle `server`+adminId; constant-time reject. |
| route | src/app/api/auth/server/login/verify/route.ts | SessionController.verify_server_mfa | pending scope=server. |
| route | src/app/api/security/passkeys/delete/route.ts | SecurityLive.Index "delete_passkey" | step-up password or code. |
| route | src/app/api/security/passkeys/register/options/route.ts | PasskeyController.register_options | JSON with step-up in body. |
| route | src/app/api/security/passkeys/register/verify/route.ts | PasskeyController.register_verify | deviceName ≤120; audit user.passkey_registered. |
| route | src/app/api/security/password/route.ts | SecurityLive.Index "change_password" | revokes other sessions (ver changes). |
| route | src/app/api/security/sessions/route.ts | SecurityLive.Index "revoke_sessions" | others/all; all → /login; disconnect live sockets. |
| route | src/app/api/security/totp/route.ts | SecurityLive.Index totp_start/confirm/disable | start/disable need password; confirm/disable bump mfa_updated_at. |
| route | src/app/api/server/security/passkeys/delete/route.ts | ServerLive.Security "delete_passkey" | server step-up. |
| route | src/app/api/server/security/passkeys/register/options/route.ts | ServerPasskeyController.register_options | step-up. |
| route | src/app/api/server/security/passkeys/register/verify/route.ts | ServerPasskeyController.register_verify | 64KB. |
| route | src/app/api/users/create/route.ts | UsersLive.Index "create" | password ≥10; email unique server-wide (login_directory); admin needs step-up; rollback directory on failure. |
| route | src/app/api/users/telegram-link/route.ts | UsersLive.Index "telegram_link" | digits, unique; admin. |
| route | src/app/api/users/update/route.ts | UsersLive.Index "update" | last-admin guard; step-up for role/email/password/re-enable admin; app access replaced. |
| lib | src/lib/abuse-detection.ts | ReviewRelay.Intelligence.AbuseDetection | MOVE→Intelligence (review anomalies). |
| lib | src/lib/access.ts | ReviewRelay.Auth.Access + policy checks | roles admin/editor/viewer; userCanAccessApp, accessibleAppIds, filterGraphForUser. |
| lib | src/lib/api-tokens.ts | ReviewRelay.Auth.ApiTokens + ReviewRelayWeb.Plugs.ApiAuth | `rr_` tokens sha256. |
| lib | src/lib/audit.ts | ReviewRelay.Audit | Telegram actor resolution. |
| lib | src/lib/auth.ts | ReviewRelay.Auth.Session + ReviewRelayWeb.UserAuth | signed tokens, ver digest, cookies, require_user/admin/server_admin. |
| lib | src/lib/client-ip.ts | ReviewRelay.Auth.ClientIP | trusted hops, IPv6 /64. |
| lib | src/lib/ip-throttle-http.ts | ReviewRelayWeb.ThrottleResponses | 429 JSON or flash, Retry-After, no-store. |
| lib | src/lib/login-throttle.ts | ReviewRelay.Auth.LoginThrottle + IpThrottle | account 10/15min; IP buckets. |
| lib | src/lib/oidc.ts | ReviewRelay.Auth.OIDC | discovery, PKCE, JOSE verify, linking, provisioning, domain index. |
| lib | src/lib/passkeys.ts | ReviewRelay.Auth.Passkeys (wax_) | challenges, decoys. |
| lib | src/lib/password-change.ts | ReviewRelay.Auth.PasswordChange | min 10 tenant / 12 server, max 1024. |
| lib | src/lib/passwords.ts | ReviewRelay.Auth.Passwords | scrypt2/scrypt verify (NIF), Argon2id new. |
| lib | src/lib/request-limits.ts | ReviewRelayWeb.Plugs.BodyLimit | streamed cap incl. chunked; 413. |
| lib | src/lib/request-origin.ts | ReviewRelayWeb.Plugs.RequestOrigin | origin check for state-changing /api. |
| lib | src/lib/return-to.ts | ReviewRelayWeb.ReturnTo | open-redirect guard. |
| lib | src/lib/scrypt-params.ts | ReviewRelay.Auth.Scrypt | ≤2 parallel derivations. |
| lib | src/lib/security-step-up.ts | ReviewRelay.Auth.StepUp | 10-min window per jti. |
| lib | src/lib/server-passkeys.ts | ReviewRelay.Auth.ServerPasskeys | |
| lib | src/lib/session-revocation.ts | ReviewRelay.Auth.SessionRevocation | jti blocklist + account epoch. |
| lib | src/lib/telegram-access.ts | ReviewRelay.Telegram.Access | MOVE→Notifications. |
| lib | src/lib/totp.ts | ReviewRelay.Auth.TOTP (NimbleTOTP) | replay guard, recovery codes. |
| lib | src/lib/user-error.ts | ReviewRelay.UserError | bilingual exception. |
| table | users | ReviewRelay.Accounts.User | TOTP cols, mfa_updated_at; username + telegram_user_id unique. |
| table | user_app_access | ReviewRelay.Accounts.UserAppAccess | unique (user_id, app_id). |
| table | audit_logs | ReviewRelay.Accounts.AuditLog | append-only; user_id SET NULL. |
| table | oidc_settings | ReviewRelay.Accounts.OidcSetting | singleton; encrypted secret. |
| table | oidc_states | ReviewRelay.Accounts.OidcState | id = state; 10 min. |
| table | api_tokens | ReviewRelay.Accounts.ApiToken | token_hash unique. |
| table | response_audits | ReviewRelay.Intelligence.ResponseAudit | MOVE→Intelligence. |
| table | abuse_signals | ReviewRelay.Intelligence.AbuseSignal | MOVE→Intelligence. |
| table | webauthn_credentials | ReviewRelay.Accounts.WebauthnCredential | |
| table | webauthn_challenges | ReviewRelay.Accounts.WebauthnChallenge | purpose register/authenticate. |
| table | oidc_identities | ReviewRelay.Accounts.OidcIdentity | unique (issuer, subject), (user_id, issuer). |
| table | server_admins | ReviewRelay.Control.ServerAdmin | citext username/email. |
| table | login_directory | ReviewRelay.Control.LoginDirectory | email_digest HMAC. |
| table | control_audit_log | ReviewRelay.Control.ControlAuditLog | |
| table | login_throttles | ReviewRelay.Control.LoginThrottle | pruned 24h. |
| table | server_webauthn_credentials | ReviewRelay.Control.ServerWebauthnCredential | |
| table | server_webauthn_challenges | ReviewRelay.Control.ServerWebauthnChallenge | |
| table | mfa_totp_replay_guard | ReviewRelay.Control.MfaTotpReplayGuard | account_key, last_step. |
| table (lazy) | revoked_sessions | ReviewRelay.Control.RevokedSession | jti_hash, expires_at. |
| table (lazy) | account_session_epoch | ReviewRelay.Control.AccountSessionEpoch | account_key, not_before. |
| table (lazy) | ip_throttles | ReviewRelay.Control.IpThrottle | key_hash, hits, window_started_at. |
| table (lazy) | security_step_up_windows | ReviewRelay.Control.StepUpWindow | jti_hash, account, elevated_until. |

## Components

| Kind | TS source | Elixir target | Notes |
|---|---|---|---|
| component | src/components/PasskeyLogin.tsx | hook PasskeyLogin | options → verify → location.assign. |
| component | src/components/ServerPasskeyLogin.tsx | same hook, data-endpoint | |
| component | src/components/PasskeyRegister.tsx | hook PasskeyRegister | step-up fields → options → create → verify → reload. |
| component | src/components/StepUpFields.tsx | SecurityComponents.step_up_fields/1 | stepUpPassword/stepUpCode; hidden while window active. |

## Porting notes

- **Session**: TS used signed cookie `b64url(JSON).b64url(HMAC)`; payload tenant `{scope:"tenant",userId,tenantId,ver,exp,jti,iat}`, server `{scope:"server",serverAdminId,...}`; jti 18 random bytes; `ver` = HMAC over `["tenant",id,password_hash,role,totp_enabled,mfa_updated_at]` joined \x1f (server without role), re-checked every request. Fixed 7 days. Cookie `__Host-reviewrelay_session` over HTTPS (HttpOnly, Secure, Path=/, SameSite=Lax), else `reviewrelay_session`. Pending MFA `reviewrelay_login_pending` 10 min. OIDC state cookie `reviewrelay_oidc_state` 10 min. Port: Phoenix session cookie (sessions not compatible), keep jti/ver/iat semantics; live_socket_id = jti.
- **Revocation**: logout → revoked_sessions sha256("reviewrelay-session-jti:"+jti) until exp. Sign out everywhere → account_session_epoch.not_before = now (`tenant:<tid>:<uid>` / `server:<id>`); iat < not_before rejected; "others" re-issues current. Fail closed. Broadcast disconnect.
- **Step-up**: 10-min window keyed by hashed jti. Window actions: api_token_create, oidc_save, backup_save, create admin user, user update changing role/email/password or re-enabling admin. Per-action: passkey register options + delete (password or code), TOTP start/disable (password), password change (current), server passkeys, recovery export. Shares account throttle + IP "step-up" bucket under locks (advisory lock).
- **Login throttle**: key sha256 hex `"reviewrelay-login:<scope>:<lowercased account>"`; 10 failures in 15 min → block 15 min; success clears; prune 24h. Scopes: `tenant-directory`+email, `tenant:<tid>`+userId, `server`+adminId. IP: sha256 `"reviewrelay-ip:<bucket>:<ip>"`, fixed 10-min window; failure-counted login 30, mfa 30, passkey 30, step-up 20; request-counted passkey-options 60, oidc-start 60; nil IP never limited. Blocked accounts get decoy passkey options.
- **TOTP**: SHA1, 6 digits, 30s, ±1 step; secret 20 bytes base32 unpadded; issuer "ReviewRelay". Replay: step must be > last_step for account key, in tx. 10 recovery codes XXXX-XXXX-XXXX; pending encrypted until confirm, then sha256 hex of normalized code; single-use. Code field ≤128. Secret encrypted v2t/v2c. Begin doesn't touch mfa_updated_at; confirm/disable do.
- **Passkeys**: origin = WEBAUTHN_ORIGIN or `${X-Forwarded-Proto|proto}://${X-Forwarded-Host|Host}`; rpID = WEBAUTHN_RP_ID or hostname; stored with challenge. UV required, residentKey preferred, attestation none, alg -7/-257. userID = sha256("reviewrelay-user:"+id) / "reviewrelay-server-admin:"+id. Challenges 5 min, ≤5 active per user+purpose. Login handle signed `{purpose:"passkey_login",decoy,tenantId,userId,challengeId,exp:+5min}` ≤2048. Decoy credential id = HMAC(secret, "reviewrelay-passkey-decoy:"+email). Limits options 16KB, verify 64KB, JSON only.
- **OIDC**: tenant routing via login-directory candidates with OIDC enabled, else domain index of auto-provisioning tenants (5-min TTL); exactly one. Begin: state 24B, nonce 24B, PKCE verifier 48B S256; oidc_states; redirect_uri `${base}/api/auth/oidc/callback?tenant=<slug>`; state cookie. Callback via SSRF-safe client (1MB JSON, JWKS ≤100 keys, id_token ≤20000); issuer match; iss + aud; nonce; identity by (iss, sub); first link needs email_verified===true + allowed domain; provisioning default_role + random password; login directory upsert.
- **API tokens**: `rr_` + b64url(32B); sha256 hex; prefix first 12; scopes reviews:read, analytics:read, incidents:read, notes:write, reviews:publish (admin only); optional expires_at; revoke = enabled 0 + revoked_at.
- **Audit**: `{id, event, entity_type, entity_id, detail JSON string, actor, user_id, created_at}`; actors `web:<email|username>`, `passkey:<u>`, `oidc:<email>`, `telegram:<id>`, `api:<tokenId>`, `mcp:<tokenId>`. Control: `controlAudit(action,{serverAdminId,tenantId,detail})`.
- **Origin check**: every non-GET/HEAD/OPTIONS /api/* except /api/v1, /api/mcp, /api/telemetry/ingest/, /api/collaboration/slack/, /api/health. Reject if Sec-Fetch-Site present and not same-origin/none, or Origin ≠ scheme+host (X-Forwarded-Proto/Host first value, else Host). Neither header → pass. 403 JSON de/en by reviewrelay_locale. Plus Phoenix CSRF tokens + LiveView check_origin.
- **Body limits**: login/MFA/password 16KB; sessions 4KB; passkey options 16KB, verify 64KB; content-length then streamed cap; 413.
- **Client IP**: REVIEWRELAY_TRUSTED_PROXY_HOPS (1, 0–10) → Nth XFF from right; REVIEWRELAY_CLIENT_IP_HEADER overrides; strip port/brackets/zone; unwrap ::ffff:; IPv6 → `a:b:c:d::/64`.
- **CSP**: per-request nonce (18B base64): `default-src 'self'; script-src 'self' 'nonce-N' 'strict-dynamic'` (+'unsafe-eval' dev); `style-src 'self' 'unsafe-inline'; img-src 'self' data: blob:; font-src 'self'; connect-src 'self' (+ws/wss for LiveView); worker-src 'self'; manifest-src 'self'; frame-src 'none'; object-src 'none'; base-uri 'self'; form-action 'self'; frame-ancestors 'none'`. REVIEWRELAY_CSP=off disables page CSP; baseline `base-uri 'self'; object-src 'none'; frame-ancestors 'none'; form-action 'self'` everywhere. Headers: nosniff, X-Frame-Options DENY, Referrer-Policy strict-origin-when-cross-origin, Permissions-Policy `camera=(), microphone=(), geolocation=(), payment=(), usb=()`, COOP same-origin-allow-popups.
- **Passwords**: `scrypt2$131072$8$1$<salt16hex>$<key64hex>`; legacy `scrypt$<saltHexString>$<hex>` (N=16384, hex string itself is salt). Rehash on login; dummy check for unknown accounts.
- **Tests**: security-test.ts (throttle 9/10/clear; client IP cases; per-IP limits; server step-up IP bucket; chunked body limit; control tables; UserError bilingual). web-security-test.ts (CSRF cases + exemptions; page CSP nonce; API no page CSP; __Host- cookies, legacy expired, pending cleared, plain HTTP, OIDC state path; flash not URL; safeReturnPath; OIDC error not echoed; OIDC start indistinguishable). tenancy-test.ts (login directory unique tenant; duplicate email rejected; no raw emails; restore rebuilds directory; passkeys isolated; only v2t/v2c; webauthn tables per tenant). review-regression-test.ts (parallel step-up throttle, jti/epoch revocation, sudo window).
